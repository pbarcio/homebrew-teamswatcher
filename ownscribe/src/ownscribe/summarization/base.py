"""Abstract base class for summarizers."""

from __future__ import annotations

import abc
import logging
from typing import TYPE_CHECKING

from ownscribe.summarization.chunking import (
    MIN_CHUNK_TOKENS,
    TokenCounter,
    chunk_text,
    truncate_to_tokens,
)
from ownscribe.summarization.prompts import (
    REDUCE_SUMMARY_PROMPT,
    REDUCE_SUMMARY_SYSTEM,
    format_partials,
    resolve_template,
)

if TYPE_CHECKING:
    from ownscribe.config import SummarizationConfig, TemplateConfig

logger = logging.getLogger(__name__)

#: Context window assumed when neither the config nor the backend reports one.
DEFAULT_CONTEXT_SIZE = 8192

# Prompt and completion share the context window, so a share of it has to stay
# free or the model runs out of room mid-sentence.
_COMPLETION_RESERVE = 1024
_MIN_COMPLETION_RESERVE = 256
_LARGE_COMPLETION_RESERVE = 3072


def estimate_tokens(text: str) -> int:
    """Rough token count for backends without a real tokenizer (~4 chars/token)."""
    return len(text) // 4


def _group_by_budget(items: list[str], budget: int, count_tokens: TokenCounter) -> list[list[str]]:
    """Greedily group *items* so each group stays within *budget* tokens."""
    groups: list[list[str]] = []
    current: list[str] = []
    current_tokens = 0

    for item in items:
        item_tokens = count_tokens(item)
        if current and current_tokens + item_tokens > budget:
            groups.append(current)
            current = []
            current_tokens = 0
        current.append(item)
        current_tokens += item_tokens

    if current:
        groups.append(current)
    return groups


class Summarizer(abc.ABC):
    """Base class for summarization backends.

    Subclasses provide the transport (`_complete`, `chat`, `is_available`);
    everything about fitting a transcript into the context window lives here, so
    a long meeting is summarized correctly whatever backend runs it.
    """

    def __init__(
        self,
        config: SummarizationConfig,
        templates: dict[str, TemplateConfig] | None = None,
    ) -> None:
        self._config = config
        self._templates = templates or {}
        #: Names and terms to spell exactly so (Settings, "Spell these correctly").
        self.vocabulary: list[str] = []

    def _with_vocabulary(self, system: str) -> str:
        terms = getattr(self, "vocabulary", None)
        if not terms:
            return system
        return (f"{system}\n\nThe transcript comes from speech recognition, which may misspell these. "
                f"Spell them exactly like this: {', '.join(terms[:80])}.")

    # -- context budgeting ---------------------------------------------------

    @property
    def context_size(self) -> int:
        """Usable context window in tokens, covering prompt and completion together."""
        if self._config.context_size > 0:
            return self._config.context_size
        return DEFAULT_CONTEXT_SIZE

    def count_tokens(self, text: str) -> int:
        """Count the tokens in *text*. Backends with a real tokenizer override this."""
        return estimate_tokens(text)

    def completion_reserve(self) -> int:
        """Tokens kept free for the model's own output. Large windows get more room, so a
        detailed summary of a long meeting isn't cut short."""
        small = min(_COMPLETION_RESERVE, max(_MIN_COMPLETION_RESERVE, self.context_size // 4))
        return max(small, min(_LARGE_COMPLETION_RESERVE, self.context_size // 16))

    def _input_budget(self, system_prompt: str, prompt_template: str) -> int:
        """Tokens left for transcript text once scaffolding and headroom are paid for."""
        scaffold = system_prompt + prompt_template.replace("{transcript}", "").replace("{partials}", "")
        budget = self.context_size - self.completion_reserve() - self.count_tokens(scaffold)
        return max(budget, MIN_CHUNK_TOKENS)

    # -- summarization -------------------------------------------------------

    def summarize(self, transcript_text: str, template: str | None = None) -> str:
        """Summarize a transcript, splitting it up when it does not fit the window.

        *template* overrides the configured template (e.g. one picked from the title).
        """
        from ownscribe.summarization.tidy import tidy_summary

        return tidy_summary(self._summarize(transcript_text, template))

    def _summarize(self, transcript_text: str, template: str | None) -> str:
        system, prompt = resolve_template(template or self._config.template, self._templates)
        system = self._with_vocabulary(system)
        text = transcript_text.strip()
        budget = self._input_budget(system, prompt)

        if self.count_tokens(text) <= budget:
            return self._complete(system, prompt.format(transcript=text))

        chunks = chunk_text(text, budget, self.count_tokens)
        if not chunks:
            return ""
        if len(chunks) == 1:
            return self._complete(system, prompt.format(transcript=chunks[0]))

        logger.info("Transcript exceeds the context window; summarizing in %d chunks", len(chunks))
        partials = [self._complete(system, prompt.format(transcript=chunk)) for chunk in chunks]
        return self._reduce(system, [p for p in partials if p.strip()])

    def _reduce(self, template_system: str, partials: list[str]) -> str:
        """Consolidate per-chunk summaries into one, under the same template.

        Reduces repeatedly when the partials do not fit a single pass, so the
        result is independent of how many chunks the transcript needed.
        """
        if not partials:
            return ""

        # Keep the template's own system prompt so a custom persona and section
        # layout survive the reduce step.
        system = f"{template_system}\n\n{REDUCE_SUMMARY_SYSTEM}"
        budget = self._input_budget(system, REDUCE_SUMMARY_PROMPT)

        while len(partials) > 1:
            groups = _group_by_budget(partials, budget, self.count_tokens)
            if len(groups) >= len(partials):
                # No two partials fit together: halve the list by force, trimming
                # each one so a pair is guaranteed to fit and the loop terminates.
                half = max(budget // 2, MIN_CHUNK_TOKENS)
                trimmed = [truncate_to_tokens(p, half, self.count_tokens) for p in partials]
                groups = [trimmed[i : i + 2] for i in range(0, len(trimmed), 2)]
            partials = [self._reduce_group(system, group) for group in groups]

        return partials[0]

    def _reduce_group(self, system: str, group: list[str]) -> str:
        """Merge one group of partial summaries; a lone partial passes through."""
        if len(group) == 1:
            return group[0]
        return self._complete(system, REDUCE_SUMMARY_PROMPT.format(partials=format_partials(group)))

    # -- backend hooks -------------------------------------------------------

    @abc.abstractmethod
    def _complete(self, system_prompt: str, user_prompt: str) -> str:
        """Run one chat completion. Errors propagate so the caller can report them."""

    @abc.abstractmethod
    def generate_title(self, summary_text: str) -> str:
        """Generate a short meeting title from a summary."""

    def suggest_speaker_names(self, transcript_text: str, labels: list[str]) -> dict[str, str]:
        """Names the conversation reveals for unnamed speakers, e.g. {"Speaker 1": "Sarah"}.

        Only names the model is fairly sure of; the person confirms them afterwards.
        """
        import json

        from ownscribe.summarization.prompts import SPEAKER_NAMES_PROMPT, SPEAKER_NAMES_SYSTEM

        if not labels:
            return {}
        template = SPEAKER_NAMES_PROMPT.replace("{labels}", ", ".join(labels))
        budget = self._input_budget(SPEAKER_NAMES_SYSTEM, template)
        text = truncate_to_tokens(transcript_text.strip(), budget, self.count_tokens)
        if not text:
            return {}
        schema = {
            "type": "object",
            "properties": {label: {"type": ["string", "null"]} for label in labels},
            "required": labels,
        }
        reply = self.chat(SPEAKER_NAMES_SYSTEM, template.format(transcript=text), json_mode=True, json_schema=schema)
        start, end = reply.find("{"), reply.rfind("}")
        if start < 0 or end <= start:
            return {}
        try:
            data = json.loads(reply[start : end + 1])
        except ValueError:
            return {}
        names = {}
        for label in labels:
            value = data.get(label) if isinstance(data, dict) else None
            if isinstance(value, str):
                name = value.strip().strip(".")
                if name and name.lower() not in ("null", "none", "unknown") and len(name) <= 40 and name not in labels:
                    names[label] = name
        return names

    def translate_lines(self, lines: list[str], target: str = "English", batch: int = 25) -> list[str | None]:
        """Each line translated into *target*, or None where the model's reply didn't fit."""
        import json

        from ownscribe.summarization.prompts import TRANSLATE_PROMPT, TRANSLATE_SYSTEM

        system = TRANSLATE_SYSTEM.format(target=target)
        out: list[str | None] = []
        for i in range(0, len(lines), batch):
            chunk = lines[i : i + batch]
            numbered = "\n".join(f"{n}. {line}" for n, line in enumerate(chunk, 1))
            prompt = TRANSLATE_PROMPT.format(count=len(chunk), target=target, lines=numbered)
            schema = {
                "type": "object",
                "properties": {
                    "translations": {
                        "type": "array", "items": {"type": "string"},
                        "minItems": len(chunk), "maxItems": len(chunk),
                    }
                },
                "required": ["translations"],
            }
            got: list[str | None] = [None] * len(chunk)
            try:
                reply = self.chat(system, prompt, json_mode=True, json_schema=schema)
                start, end = reply.find("{"), reply.rfind("}")
                items = json.loads(reply[start : end + 1]).get("translations", []) if end > start >= 0 else []
                if isinstance(items, list) and len(items) == len(chunk):
                    got = [t.strip() if isinstance(t, str) and t.strip() else None for t in items]
            except (ValueError, AttributeError):
                pass
            out.extend(got)
        return out

    def generate_title_from_transcript(self, transcript_text: str, max_tokens: int = 6000) -> str:
        """A short meeting title from the start of a transcript (when there is no summary).

        The opening of a call usually says what it is about, so only the first
        *max_tokens* (within the context window) are used: it keeps this quick.
        """
        from ownscribe.summarization.prompts import TITLE_SYSTEM, TRANSCRIPT_TITLE_PROMPT

        budget = min(max_tokens, self._input_budget(TITLE_SYSTEM, TRANSCRIPT_TITLE_PROMPT))
        text = truncate_to_tokens(transcript_text.strip(), budget, self.count_tokens)
        if not text:
            return ""
        return self._complete(TITLE_SYSTEM, TRANSCRIPT_TITLE_PROMPT.format(transcript=text)).strip()

    @abc.abstractmethod
    def chat(
        self, system_prompt: str, user_prompt: str,
        json_mode: bool = False, json_schema: dict | None = None,
    ) -> str:
        """Send a chat completion request and return the response text."""

    @abc.abstractmethod
    def is_available(self) -> bool:
        """Check if the summarization backend is reachable."""

    def close(self) -> None:  # noqa: B027 — intentional optional hook, not abstract
        """Release any native resources. No-op by default; must be idempotent."""

    def __enter__(self) -> Summarizer:
        return self

    def __exit__(self, *exc_info: object) -> None:
        self.close()
