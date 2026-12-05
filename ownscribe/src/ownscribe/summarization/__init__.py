from __future__ import annotations

from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from ownscribe.config import Config
    from ownscribe.summarization.base import Summarizer


_INSTALL_HINTS = {
    "openai": "uv add 'ownscribe[openai]'",
    "ollama": "uv add 'ownscribe[ollama]'",
}


def model_is_cached(model: str) -> bool:
    """Whether a local model ("hf:owner/repo/file.gguf") is already downloaded.
    Paths and built-in names count as available; so does anything that can't be checked."""
    if not model.startswith("hf:"):
        return True
    try:
        from huggingface_hub import try_to_load_from_cache

        repo, filename = model[3:].rsplit("/", 1)
        return isinstance(try_to_load_from_cache(repo, filename), str)
    except Exception:
        return True


def vocabulary_terms(config: Config) -> list[str]:
    """The "Spell these correctly" words (Whisper's prompt and hotwords), one list for
    transcription, summaries, drafts and dictation."""
    import re

    raw = f"{config.transcription.initial_prompt},{config.transcription.hotwords}"
    terms: list[str] = []
    for part in re.split(r"[,;\n]", raw):
        term = part.strip().strip(".")
        if term and len(term) <= 60 and term.lower() not in {t.lower() for t in terms}:
            terms.append(term)
    return terms


def create_summarizer(config: Config) -> Summarizer:
    """Create the appropriate summarizer based on config."""
    summarizer = _create(config)
    summarizer.vocabulary = vocabulary_terms(config)
    return summarizer


def _create(config: Config) -> Summarizer:
    backend = config.summarization.backend
    if backend == "local":
        from ownscribe.summarization.llama_cpp_summarizer import LlamaCppSummarizer

        return LlamaCppSummarizer(config.summarization, config.templates)
    try:
        if backend == "openai":
            from ownscribe.summarization.openai_summarizer import OpenAISummarizer

            return OpenAISummarizer(config.summarization, config.templates)
        else:
            from ownscribe.summarization.ollama_summarizer import OllamaSummarizer

            return OllamaSummarizer(config.summarization, config.templates)
    except ImportError as exc:
        hint = _INSTALL_HINTS.get(backend, f"uv add 'ownscribe[{backend}]'")
        raise ImportError(
            f"The '{backend}' summarization backend requires additional dependencies.\n"
            f"Install with: {hint}"
        ) from exc
