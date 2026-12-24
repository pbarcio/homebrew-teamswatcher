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
import shutil
import tempfile
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path

import numpy as np

#: Cosine similarity at which a voice counts as a remembered person. Call audio (compressed,
#: different headsets) keeps same-person scores lower than studio tests suggest; `ownscribe
#: voices check` measures yours.
DEFAULT_MATCH_THRESHOLD = 0.5
#: The best match must also beat the runner-up by this much, or it's only a suggestion...
_MATCH_MARGIN = 0.05
#: ...unless it's this far over the threshold: then it's clear whoever comes second.
_CLEAR_LEAD = 0.12
#: Below the threshold but above this, the name is offered as a suggestion.
SUGGEST_THRESHOLD = 0.38
#: People invited to the meeting need this much less: there are only a few to tell apart.
INVITED_BONUS = 0.08
_MAX_PRINTS_PER_PERSON = 12
#: A voice heard for less than this isn't remembered: a few seconds make a poor print.
MIN_SECONDS_TO_REMEMBER = 15.0
#: Two prints this alike are the same one, saved twice.
_SAME_PRINT = 0.9995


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
        self._damaged = self._unopened = False
        try:
            data = json.loads(self.path.read_text())
            self._people = {p["name"]: p for p in data.get("people", []) if p.get("name")}
        except FileNotFoundError:
            pass
        except OSError:
            self._unopened = True
        except (ValueError, KeyError, TypeError, AttributeError):
            self._damaged = True

    @property
    def names(self) -> list[str]:
        return sorted(self._people, key=str.lower)

    def prints(self, name: str) -> list[np.ndarray]:
        person = self._people.get(name)
        if not person:
            return []
        return [np.asarray(p, dtype=np.float32) for p in person.get("prints", [])]

    def score(self, embedding: np.ndarray, name: str) -> float | None:
        """How much *embedding* sounds like *name*: the best of their prints and of their average."""
        prints = self.prints(name)
        if not prints:
            return None
        best = max(float(np.dot(embedding, p)) for p in prints)
        if len(prints) > 1:
            mean = np.mean(prints, axis=0)
            norm = float(np.linalg.norm(mean))
            if norm > 0:
                best = max(best, float(np.dot(embedding, mean / norm)))
        return best

    def match(
        self,
        embedding: np.ndarray | None,
        threshold: float = DEFAULT_MATCH_THRESHOLD,
        invited: set[str] | None = None,
    ) -> Match | None:
        """The remembered person *embedding* sounds like, if any. People in *invited* (names as
        remembered) need a little less, since a call only has a few people to tell apart."""
        if embedding is None or not self._people:
            return None
        invited = invited or set()
        scores = []
        for name in self._people:
            score = self.score(embedding, name)
            if score is not None:
                bonus = INVITED_BONUS if name in invited else 0.0
                scores.append((score + bonus, score, name))
        if not scores:
            return None
        scores.sort(reverse=True)
        adjusted, best, name = scores[0]
        # "Sam" and "Sam Fox" may be one person remembered twice: they don't cast doubt on each other.
        rivals = [s for s, _, other in scores[1:] if not _same_person(_name_key(name), _name_key(other))]
        runner_up = rivals[0] if rivals else -1.0
        clear = adjusted - runner_up >= _MATCH_MARGIN or adjusted >= threshold + _CLEAR_LEAD
        if adjusted >= threshold and clear:
            return Match(name, best, confident=True)
        if adjusted >= SUGGEST_THRESHOLD:
            return Match(name, best, confident=False)
        return None

    def invited(self, attendees: list[str]) -> set[str]:
        """The remembered names among a meeting's invitees ("Hale, Robin", "robin.hale@…")."""
        found: set[str] = set()
        keys = {_name_key(a) for a in attendees if a}
        for name in self._people:
            key = _name_key(name)
            if key in keys or any(_same_person(key, k) for k in keys):
                found.add(name)
        return found

    def add(self, name: str, embedding: np.ndarray) -> None:
        """Remember *embedding* as *name* (keeping the most recent few prints per person). A print is
        one person's: naming a voice again takes it from whoever had it before."""
        name = name.strip()
        if not name:
            return
        self._take_out(embedding)
        person = self._people.setdefault(name, {"name": name, "prints": []})
        person["prints"] = [*person.get("prints", []), [round(float(x), 6) for x in embedding]][
            -_MAX_PRINTS_PER_PERSON:
        ]
        person["updated"] = datetime.now().isoformat(timespec="seconds")

    def _take_out(self, embedding: np.ndarray) -> None:
        for other in list(self._people):
            prints = self.prints(other)
            kept = [i for i, p in enumerate(prints) if float(np.dot(p, embedding)) < _SAME_PRINT]
            if len(kept) == len(prints):
                continue
            if kept:
                person = self._people[other]
                person["prints"] = [person["prints"][i] for i in kept]
            else:
                del self._people[other]

    def follow_names(self, folders: list[Path]) -> int:
        """Puts right prints left under a name you've since corrected, or saved more than once: each
        belongs to whoever its recording says is speaking. Returns how many were moved or dropped."""
        from ownscribe.speakers.assign import read_record

        now: list[tuple[np.ndarray, str]] = []
        for folder in folders:
            record = read_record(folder) or {}
            for s in record.get("speakers", []):
                label = (s.get("label") or "").strip()
                if s.get("embedding") and s.get("named") and not s.get("recognized") and label != record.get("them"):
                    now.append((np.asarray(s["embedding"], dtype=np.float32), label))
        known = np.stack([v for v, _ in now]) if now else None
        before = {n: len(self.prints(n)) for n in self._people}
        fixed: dict[str, list] = {}
        for name in self._people:
            for vector, raw in zip(self.prints(name), self._people[name]["prints"], strict=True):
                owner = name
                if known is not None and known.shape[1] == len(vector):
                    alike = known @ vector
                    if (best := int(np.argmax(alike))) >= 0 and alike[best] >= _SAME_PRINT:
                        owner = now[best][1]
                mine = fixed.setdefault(owner, [])
                if not any(float(np.dot(vector, p)) >= _SAME_PRINT for p, _ in mine):
                    mine.append((vector, raw))
        moved = 0
        for name in set(before) | set(fixed):
            old = {json.dumps(p) for p in self._people.get(name, {}).get("prints", [])}
            moved += len({json.dumps(raw) for _, raw in fixed.get(name, [])} - old)
        dropped = sum(before.values()) - sum(len(p) for p in fixed.values())
        if not moved and not dropped:
            return 0
        self._people = {
            name: {**self._people.get(name, {"updated": datetime.now().isoformat(timespec="seconds")}),
                   "name": name, "prints": [raw for _, raw in prints][-_MAX_PRINTS_PER_PERSON:]}
            for name, prints in fixed.items()
        }
        return moved + dropped

    def report(self) -> dict:
        """How well remembered voices are told apart: for each print, its score against the
        person's other prints (same) and the best score against anyone else (other)."""
        same: list[float] = []
        other: list[float] = []
        people: list[dict] = []
        names = [n for n in self._people if self.prints(n)]
        for name in names:
            prints = self.prints(name)
            mine: list[float] = []
            for i, p in enumerate(prints):
                rest = prints[:i] + prints[i + 1:]
                if rest:
                    mine.append(max(float(np.dot(p, q)) for q in rest))
                others = [float(np.dot(p, q)) for n in names if n != name for q in self.prints(n)]
                if others:
                    other.append(max(others))
            same += mine
            people.append({"name": name, "prints": len(prints),
                           "same": round(float(np.median(mine)), 3) if mine else None})
        out: dict = {"people": people, "same": _spread(same), "other": _spread(other)}
        if same and other:
            low_same = float(np.percentile(same, 20))
            high_other = float(np.percentile(other, 95))
            out["suggested_threshold"] = round(min(0.6, max(0.3, (low_same + high_other) / 2)), 2)
        return out

    def forget(self, name: str) -> bool:
        return self._people.pop(name, None) is not None

    def forget_all(self) -> None:
        self._people = {}
        self._damaged = self._unopened = False
        for copy in self.path.parent.glob("voices.damaged-*.json"):
            copy.unlink(missing_ok=True)

    def save(self) -> None:
        if self._unopened:  # saving now would replace everyone remembered with just the new ones
            raise OSError(f"{self.path} couldn't be opened, so the voices in it weren't changed.")
        self.path.parent.mkdir(parents=True, exist_ok=True)
        if self._damaged:
            shutil.copy2(self.path, self.path.with_name(f"voices.damaged-{datetime.now():%Y%m%d-%H%M%S}.json"))
            self._damaged = False
        data = {"version": 1, "people": [self._people[n] for n in self.names]}
        fd, tmp = tempfile.mkstemp(dir=self.path.parent, prefix=".voices-")
        try:
            with os.fdopen(fd, "w") as f:
                json.dump(data, f)
            os.chmod(tmp, 0o600)
            os.replace(tmp, self.path)
        finally:
            Path(tmp).unlink(missing_ok=True)


def _name_key(value: str) -> str:
    """"Hale, Robin" / "robin.hale@x.com" / "Robin Hale" -> "robin hale"."""
    import re

    text = value.strip().lower()
    if "@" in text:
        text = text.split("@")[0].replace(".", " ").replace("_", " ")
    if "," in text:
        last, _, first = text.partition(",")
        text = f"{first} {last}"
    text = re.sub(r"\(.*?\)", " ", text)
    return " ".join(re.sub(r"[^\w\s'-]", " ", text).split())


def same_person(a: str, b: str) -> bool:
    """Whether two remembered names may be one person ("Robin" and "Robin Hale")."""
    a, b = _name_key(a), _name_key(b)
    return a == b or _same_person(a, b)


def _same_person(a: str, b: str) -> bool:
    """"robin" and "robin hale": one name is the other's first and only word."""
    if not a or not b:
        return False
    wa, wb = a.split(), b.split()
    short, long = (wa, wb) if len(wa) <= len(wb) else (wb, wa)
    return len(short) == 1 and short[0] == long[0]


def _spread(values: list[float]) -> dict | None:
    if not values:
        return None
    return {"n": len(values), "low": round(float(np.percentile(values, 10)), 3),
            "median": round(float(np.median(values)), 3), "high": round(float(np.percentile(values, 90)), 3)}
