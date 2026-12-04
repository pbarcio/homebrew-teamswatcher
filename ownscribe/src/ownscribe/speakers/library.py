"""Remembered voices: a voiceprint per person, kept only on this Mac.

Off unless ``[speakers] remember_voices = true``. The library is one JSON file
(``~/.local/share/ownscribe/voices.json``) holding, for each name, up to a few
voiceprints from different calls; a voice in a new call is matched against them.
Voiceprints are biometric data, so nothing here is ever sent anywhere, and
``ownscribe voices forget`` removes a person.
"""

from __future__ import annotations

import json
import os
import tempfile
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path

import numpy as np

#: Cosine similarity at which a voice counts as a remembered person. Same-person scores
#: for whole-call voiceprints sit well above this; different people well below.
DEFAULT_MATCH_THRESHOLD = 0.5
#: The best match must also beat the runner-up by this much, or it's only a suggestion.
_MATCH_MARGIN = 0.08
#: Below the threshold but above this, the name is offered as a suggestion.
SUGGEST_THRESHOLD = 0.38
_MAX_PRINTS_PER_PERSON = 8


def library_path() -> Path:
    base = os.environ.get("XDG_DATA_HOME") or str(Path.home() / ".local" / "share")
    return Path(base) / "ownscribe" / "voices.json"


@dataclass
class Match:
    name: str
    score: float
    confident: bool  # strong enough to label the transcript with the name


class VoiceLibrary:
    def __init__(self, path: Path | None = None) -> None:
        self.path = path or library_path()
        self._people: dict[str, dict] = {}
        if self.path.exists():
            try:
                data = json.loads(self.path.read_text())
                self._people = {p["name"]: p for p in data.get("people", []) if p.get("name")}
            except (OSError, ValueError, KeyError, TypeError):
                self._people = {}

    @property
    def names(self) -> list[str]:
        return sorted(self._people, key=str.lower)

    def prints(self, name: str) -> list[np.ndarray]:
        person = self._people.get(name)
        if not person:
            return []
        return [np.asarray(p, dtype=np.float32) for p in person.get("prints", [])]

    def match(self, embedding: np.ndarray | None, threshold: float = DEFAULT_MATCH_THRESHOLD) -> Match | None:
        """The remembered person *embedding* sounds like, if any."""
        if embedding is None or not self._people:
            return None
        scores = []
        for name in self._people:
            prints = self.prints(name)
            if prints:
                best = max(float(np.dot(embedding, p)) for p in prints)
                scores.append((best, name))
        if not scores:
            return None
        scores.sort(reverse=True)
        best, name = scores[0]
        runner_up = scores[1][0] if len(scores) > 1 else -1.0
        if best >= threshold and best - runner_up >= _MATCH_MARGIN:
            return Match(name, best, confident=True)
        if best >= SUGGEST_THRESHOLD:
            return Match(name, best, confident=False)
        return None

    def add(self, name: str, embedding: np.ndarray) -> None:
        """Remember *embedding* as *name* (keeping the most recent few prints per person)."""
        name = name.strip()
        if not name:
            return
        person = self._people.setdefault(name, {"name": name, "prints": []})
        person["prints"] = [*person.get("prints", []), [round(float(x), 6) for x in embedding]][
            -_MAX_PRINTS_PER_PERSON:
        ]
        person["updated"] = datetime.now().isoformat(timespec="seconds")

    def forget(self, name: str) -> bool:
        return self._people.pop(name, None) is not None

    def forget_all(self) -> None:
        self._people = {}

    def save(self) -> None:
        self.path.parent.mkdir(parents=True, exist_ok=True)
        data = {"version": 1, "people": [self._people[n] for n in self.names]}
        fd, tmp = tempfile.mkstemp(dir=self.path.parent, prefix=".voices-")
        try:
            with os.fdopen(fd, "w") as f:
                json.dump(data, f)
            os.chmod(tmp, 0o600)
            os.replace(tmp, self.path)
        finally:
            Path(tmp).unlink(missing_ok=True)
