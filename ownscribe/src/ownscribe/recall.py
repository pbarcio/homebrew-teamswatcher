"""Live recall: what earlier meetings said about what's being discussed now.

TeamsWatcher's live call page runs `ownscribe recall --text-file F --json` every minute or
so with the last few minutes of captions. The words that are rare across your meetings
(names, systems, projects: "cutover", "Northwind", "aging report") pick out the passages of
earlier meetings that talked about the same thing. No model runs: it takes a moment and
works offline.
"""

from __future__ import annotations

import math
import re
from collections import Counter
from datetime import datetime, timedelta
from pathlib import Path

from ownscribe import passage_cache
from ownscribe.meeting_qa import MeetingDoc, Passage, build_passages, discover_meetings, tokenize

# Words common in talk that say nothing about the topic.
_FILLER = set(tokenize(
    "yeah yes okay ok right sure thing things think thought going gonna want wanted know mean "
    "really just like kind sort actually probably maybe good great thanks thank time today "
    "tomorrow week call meeting people guys everyone something anything look looks looking "
    "make made need needs said say says get got let lets come back still also well much lot "
    "one two three first next last bit able point talk talking",
    keep_stop_words=True,
))
_STAMP_RE = re.compile(r"^\[\d+:\d{2}(?::\d{2})?\]\s*[^:]{0,40}:\s*", re.MULTILINE)


def live_words(text: str, max_chars: int = 1500) -> Counter:
    """Topic words in the end of a live transcript ("[m:ss] Them: words" lines)."""
    tail = _STAMP_RE.sub("", text[-max_chars:])
    tail = re.sub(r"\(→[^)]*\)", " ", tail)  # translations repeat the line
    return Counter(t for t in tokenize(tail) if t not in _FILLER and len(t) > 2)


def recall(
    output_dir: Path,
    text: str,
    *,
    exclude: Path | None = None,
    limit: int = 3,
    days: int = 180,
    now: datetime | None = None,
    meetings: list[MeetingDoc] | None = None,
) -> list[dict]:
    """Up to *limit* passages of earlier meetings (one per meeting) about what *text* is about."""
    words = live_words(text)
    if len(words) < 3:
        return []
    now = now or datetime.now()
    docs = meetings if meetings is not None else discover_meetings(Path(output_dir))
    cutoff = now - timedelta(days=days)
    docs = [d for d in docs if d.started >= cutoff and (exclude is None or d.folder.resolve() != exclude.resolve())]
    found = passage_cache.candidates(docs[:400], words, build_passages, tokenize)
    if found is not None:
        passages, n, _ = found
    else:  # no cache: read the files
        passages = []
        for doc in docs[:400]:
            try:
                passages.extend(build_passages(doc))
            except OSError:
                continue
        for p in passages:
            p.tokens = tokenize(p.text) + tokenize(p.meeting.title) * 2
        n = len(passages)
    if not passages:
        return []
    df = passage_cache.document_counts(passages)
    # The query: live words that are rare in your meetings, weighted by how much they come up now.
    weights = {
        w: math.log(1 + (n - df[w] + 0.5) / (df[w] + 0.5)) * (1 + math.log(count))
        for w, count in words.items()
        if 0 < df[w] <= max(2, n // 5)
    }
    query = dict(sorted(weights.items(), key=lambda kv: kv[1], reverse=True)[:12])
    if len(query) < 2:
        return []
    best: dict[Path, tuple[float, Passage, list[str]]] = {}
    for p in passages:
        present = set(p.tokens)
        shared = [w for w in query if w in present]
        if len(shared) < 2:
            continue
        score = sum(query[w] for w in shared) * (1 + 0.25 * (len(shared) - 2))
        folder = p.meeting.folder
        if folder not in best or score > best[folder][0]:
            best[folder] = (score, p, shared)
    ranked = sorted(best.values(), key=lambda item: (item[0], item[1].meeting.started), reverse=True)
    # A weak match is noise on a live call: keep only clear ones.
    floor = 2.5 * max(query.values()) / max(1, len(query)) + 3.0
    out = []
    for score, p, _shared in ranked[:limit]:
        if score < floor:
            break
        excerpt = " ".join(p.text.split())
        out.append({
            "folder": str(p.meeting.folder),
            "title": p.meeting.title,
            "started": p.meeting.started.isoformat(timespec="minutes"),
            "start": p.start,
            "kind": p.kind,
            "text": excerpt[:240] + ("…" if len(excerpt) > 240 else ""),
            "score": round(score, 2),
        })
    return out
