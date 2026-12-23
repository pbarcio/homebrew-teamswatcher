"""Local summarization via llama-cpp-python."""

from __future__ import annotations

import contextlib
import logging
import os
import time
from collections.abc import Callable
from contextlib import redirect_stderr, redirect_stdout
from pathlib import Path
from typing import TYPE_CHECKING

from ownscribe.progress import DownloadProgressEvent, DownloadProgressWriter
from ownscribe.summarization.base import Summarizer
from ownscribe.summarization.prompts import clean_response

if TYPE_CHECKING:
    from llama_cpp import Llama

    from ownscribe.config import SummarizationConfig, TemplateConfig

logger = logging.getLogger(__name__)

# Short name → (HuggingFace repo, GGUF filename)
_MODEL_REGISTRY: dict[str, tuple[str, str]] = {
    "phi-4-mini": (
        "unsloth/Phi-4-mini-instruct-GGUF",
        "Phi-4-mini-instruct-Q4_K_M.gguf",
    ),
}


def _ensure_model(
    model_name: str,
    on_progress: Callable[[DownloadProgressEvent], None] | None = None,
) -> Path:
    """Download the GGUF model if not already cached. Returns the local path."""
    from huggingface_hub import hf_hub_download

    if model_name.startswith("hf:"):
        # Format: "hf:owner/repo/filename.gguf"
        parts = model_name[3:]  # strip "hf:"
        slash_idx = parts.rfind("/")
        if slash_idx == -1:
            raise ValueError(
                f"Invalid HuggingFace model spec '{model_name}'. Expected format: hf:owner/repo/filename.gguf"
            )
        repo_id = parts[:slash_idx]
        filename = parts[slash_idx + 1 :]
    elif model_name in _MODEL_REGISTRY:
        repo_id, filename = _MODEL_REGISTRY[model_name]
    else:
        # Treat as a direct path to a GGUF file
        path = Path(model_name).expanduser()
        if path.exists():
            return path
        raise FileNotFoundError(
            f"Unknown model '{model_name}'. "
            f"Available: {', '.join(_MODEL_REGISTRY)}, "
            "a path to a GGUF file, or hf:owner/repo/filename.gguf"
        )

    try:
        from huggingface_hub import try_to_load_from_cache

        # Downloaded already: used as it is, without asking the internet about it first.
        if isinstance(cached := try_to_load_from_cache(repo_id, filename), str) and Path(cached).exists():
            return Path(cached)
        from ownscribe import downloads

        def on_bytes(done: int, total: int) -> None:
            if on_progress is not None:
                on_progress(DownloadProgressEvent(filename=filename, bytes_done=done, bytes_total=total))

        downloads.fetch(repo_id, filename, on_bytes)
        if on_progress is not None:
            writer = DownloadProgressWriter(on_progress)
            with redirect_stdout(writer), redirect_stderr(writer):
                path = Path(hf_hub_download(repo_id=repo_id, filename=filename))
            writer.flush()
            return path
        return Path(hf_hub_download(repo_id=repo_id, filename=filename))
    except Exception as exc:
        raise RuntimeError(
            f"Failed to download model '{model_name}' from {repo_id}: {exc}\n"
            "Check your internet connection and try again."
        ) from exc


@contextlib.contextmanager
def _suppress_stderr():
    """Redirect fd 2 to /dev/null to silence C-level stderr (e.g. ggml_metal_init).

    Falls back to a no-op if fd manipulation is unavailable.
    """
    try:
        devnull_fd = os.open(os.devnull, os.O_WRONLY)
        old_fd = os.dup(2)
    except OSError:
        yield
        return
    os.dup2(devnull_fd, 2)
    try:
        yield
    finally:
        os.dup2(old_fd, 2)
        os.close(devnull_fd)
        os.close(old_fd)


def _disable_thinking(llm) -> None:
    """Ask models with a thinking mode (Qwen 3.x and others) to answer directly.

    Their chat templates read an `enable_thinking` variable; templates without one ignore
    it. Without this, a model can spend its whole answer budget on hidden reasoning and
    return an empty summary. llama-cpp-python's create_chat_completion has no way to pass
    template variables, but the chat handler it uses forwards extra keywords to the
    template, so wrap that handler.
    """
    if getattr(llm, "chat_handler", None) is not None:
        return
    handler = getattr(llm, "_chat_handlers", {}).get(getattr(llm, "chat_format", None))
    if handler is None:
        return

    def no_thinking(**kwargs):
        kwargs.setdefault("enable_thinking", False)
        return handler(**kwargs)

    llm.chat_handler = no_thinking


class LlamaCppSummarizer(Summarizer):
    """Summarizes transcripts using a local GGUF model via llama-cpp-python."""

    def __init__(
        self,
        config: SummarizationConfig,
        templates: dict[str, TemplateConfig] | None = None,
    ) -> None:
        super().__init__(config, templates)
        self._llm: Llama | None = None

    def close(self) -> None:
        """Free the loaded model deterministically. Idempotent."""
        llm = self._llm
        self._llm = None
        if llm is not None:
            # Plain try/except, not contextlib.suppress: this runs from __del__ at
            # interpreter shutdown when the `contextlib` global is already None.
            try:  # noqa: SIM105
                llm.close()
            except Exception:
                pass

    def __del__(self) -> None:
        try:  # noqa: SIM105
            self.close()
        except Exception:
            pass

    def _get_llm(self) -> Llama:
        """Lazy-load the model on first use."""
        if self._llm is not None:
            return self._llm

        from llama_cpp import Llama

        model_path = _ensure_model(self._config.model)
        logger.info("Loading model from %s", model_path)
        with _suppress_stderr():
            self._llm = Llama(
                model_path=str(model_path),
                n_ctx=self.context_size,
                n_gpu_layers=-1,  # auto: offloads to Metal/CUDA when available, falls back to CPU
                verbose=False,
            )
        _disable_thinking(self._llm)
        return self._llm

    # On Apple Silicon a decode step sometimes fails (llama_decode returned -3, a Metal
    # command buffer error, e.g. under GPU memory pressure). It usually works on retry.
    _RETRIES = 3

    def _completion(self, **kwargs):
        """llm.create_chat_completion, retrying transient decode failures."""
        llm = self._get_llm()
        for attempt in range(self._RETRIES):
            try:
                from ownscribe.summarization.model_lock import model_turn

                with model_turn():
                    return llm.create_chat_completion(**kwargs)
            except RuntimeError as exc:
                if "llama_decode" not in str(exc) or attempt == self._RETRIES - 1:
                    raise
                logger.warning("Local model step failed (%s); retrying", exc)
                with contextlib.suppress(Exception):
                    llm.reset()
                time.sleep(1 + 2 * attempt)
        raise RuntimeError("unreachable")

    def count_tokens(self, text: str) -> int:
        """Count tokens with the model's own tokenizer, not a character estimate."""
        if not text:
            return 0
        try:
            llm = self._get_llm()
            return len(llm.tokenize(text.encode("utf-8"), add_bos=False, special=False))
        except Exception:
            logger.debug("Falling back to estimated token count", exc_info=True)
            return super().count_tokens(text)

    def chat(
        self,
        system_prompt: str,
        user_prompt: str,
        json_mode: bool = False,
        json_schema: dict | None = None,
    ) -> str:
        messages = [
            {"role": "system", "content": system_prompt},
            {"role": "user", "content": user_prompt},
        ]
        if json_mode:
            if json_schema is not None:
                formats_to_try: list[dict | None] = [
                    {"type": "json_object", "schema": json_schema},
                    {"type": "json_object"},
                    None,
                ]
            else:
                formats_to_try = [{"type": "json_object"}, None]
        else:
            formats_to_try = [None]

        for fmt in formats_to_try:
            try:
                kwargs: dict = {}
                if fmt is not None:
                    kwargs["response_format"] = fmt
                response = self._completion(messages=messages, **kwargs)
                return clean_response(response["choices"][0]["message"]["content"] or "")
            except Exception:
                continue
        return ""

    def is_available(self) -> bool:
        try:
            import llama_cpp  # noqa: F401

            return True
        except ImportError:
            return False

    def _complete(self, system_prompt: str, user_prompt: str) -> str:
        response = self._completion(
            messages=[
                {"role": "system", "content": system_prompt},
                {"role": "user", "content": user_prompt},
            ],
            # Prompt and completion share n_ctx: cap the answer so the model
            # cannot be cut off mid-sentence by its own prompt.
            max_tokens=self.completion_reserve(),
        )
        return clean_response(response["choices"][0]["message"]["content"] or "")

    def generate_title(self, summary_text: str) -> str:
        from ownscribe.summarization.prompts import TITLE_PROMPT, TITLE_SYSTEM

        response = self._completion(
            messages=[
                {"role": "system", "content": TITLE_SYSTEM},
                {"role": "user", "content": TITLE_PROMPT.format(summary=summary_text)},
            ],
        )
        return clean_response(response["choices"][0]["message"]["content"] or "").strip()
