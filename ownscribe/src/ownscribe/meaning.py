"""Search by meaning: finds "it'll cost forty thousand" for a question about the budget.

A small embedding model (EmbeddingGemma, about 330 MB, downloaded once) turns each passage into
512 numbers; passages about the same thing get similar ones, whatever words they use. They're kept
in ~/.cache/ownscribe/meaning.db, by the passage's title and text, so only new or changed passages
are read again. `ownscribe meaning` fills it, in the background after each call.

It adds to the word search (passage_cache.py), and never replaces it: names, numbers and product
names are found better by their letters. Without the model, or with it turned off, or when anything
here goes wrong, Ask works from words alone. Everything runs on this Mac.
"""

from __future__ import annotations

import contextlib
import hashlib
import logging
import os
import sqlite3
from collections.abc import Callable
from pathlib import Path

logger = logging.getLogger(__name__)

MODEL = "hf:ggml-org/embeddinggemma-300M-GGUF/embeddinggemma-300M-Q8_0.gguf"
#: Goes up when passages are turned into numbers differently.
VERSION = 1
DIMENSIONS = 512  # of the model's 768: its first ones carry the most
_CONTEXT = 2048
#: Read for a question when a few passages aren't in the index yet (a call that just ended).
TOP_UP = 60
#: Passages less alike than this have nothing to do with the question.
FLOOR = 0.15
#: Nor, when one is a clear match, ones this much less alike than it: a small model gets lost in them.
_CLEAR = 0.6
_BEST = 40  # by meaning, blended with those found by words
_RANK = 20  # how fast a passage's place in either list stops counting


def cache_path() -> Path:
    return Path.home() / ".cache" / "ownscribe" / "meaning.db"


def model_ready() -> bool:
    from ownscribe.summarization import model_is_cached

    return model_is_cached(MODEL)


def usable(config) -> bool:
    return config.search.by_meaning and model_ready()


def passage_key(title: str, text: str) -> bytes:
    return hashlib.blake2b(f"{title}\n{text}".encode(), digest_size=16).digest()


def _connect() -> sqlite3.Connection:
    path = cache_path()
    path.parent.mkdir(parents=True, exist_ok=True)
    fresh = not path.exists()
    db = sqlite3.connect(path, timeout=10)
    if fresh:
        with contextlib.suppress(OSError):
            os.chmod(path, 0o600)
    try:
        if db.execute("PRAGMA user_version").fetchone()[0] != VERSION:
            with db:
                db.execute("DROP TABLE IF EXISTS vectors")
                db.execute("CREATE TABLE vectors (key BLOB PRIMARY KEY, numbers BLOB) WITHOUT ROWID")
                db.execute(f"PRAGMA user_version = {VERSION}")
    except sqlite3.Error:
        db.close()
        raise
    return db


def _open() -> sqlite3.Connection:
    """The index; a damaged one is started again (it's only a copy)."""
    try:
        return _connect()
    except sqlite3.OperationalError:  # busy, or a full or read-only disk
        raise
    except sqlite3.DatabaseError:
        path = cache_path()
        for leftover in (path, path.with_name(path.name + "-journal")):
            with contextlib.suppress(OSError):
                leftover.unlink()
        return _connect()


class Embedder:
    """The embedding model, loaded on first use."""

    def __init__(self) -> None:
        self._llm = None

    def _load(self):
        if self._llm is None:
            from llama_cpp import Llama

            from ownscribe.summarization.llama_cpp_summarizer import _ensure_model, _suppress_stderr

            path = _ensure_model(MODEL)
            with _suppress_stderr():
                self._llm = Llama(model_path=str(path), embedding=True, n_ctx=_CONTEXT, n_batch=_CONTEXT,
                                  n_ubatch=_CONTEXT, n_gpu_layers=-1, verbose=False)
        return self._llm

    def _embed(self, text: str) -> bytes:
        import numpy as np

        llm = self._load()
        tokens = llm.tokenize(text.encode())
        if len(tokens) > _CONTEXT - 8:  # a very long summary: its start says what it's about
            text = llm.detokenize(tokens[: _CONTEXT - 48]).decode(errors="ignore")
        numbers = np.asarray(llm.embed(text), dtype="f4")[:DIMENSIONS]
        peak = float(np.abs(numbers).max()) or 1.0
        return np.round(numbers * (127 / peak)).astype("i1").tobytes()

    def passage(self, title: str, text: str) -> bytes:
        return self._embed(f"title: {title or 'none'} | text: {text}")

    def question(self, text: str) -> bytes:
        return self._embed(f"task: search result | query: {text}")

    def close(self) -> None:
        llm, self._llm = self._llm, None
        if llm is not None:
            with contextlib.suppress(Exception):
                llm.close()


def _fill(db: sqlite3.Connection, embedder, missing: list[tuple[bytes, str, str]],
          on_progress: Callable[[int, int], None] | None = None) -> None:
    from ownscribe.summarization.model_lock import model_turn

    for i in range(0, len(missing), 16):
        batch = missing[i : i + 16]
        with model_turn():  # a second or so at a time, so a call being written up isn't held up
            rows = [(key, embedder.passage(title, text)) for key, title, text in batch]
        with db:  # kept as it goes: stopping loses a moment's work
            db.executemany("INSERT OR REPLACE INTO vectors (key, numbers) VALUES (?, ?)", rows)
        if on_progress:
            on_progress(i + len(batch), len(missing))


def update(docs: list, embedder=None, on_progress: Callable[[int, int], None] | None = None) -> int | None:
    """Reads every passage of *docs* that isn't in the index, newest first, and drops the ones that are
    gone. *docs* has to be everything. Returns how many were read, or None when it couldn't."""
    from ownscribe import passage_cache

    rows = passage_cache.listing(docs)
    if rows is None:
        return None
    own = embedder is None
    embedder = embedder or Embedder()
    try:
        db = _open()
    except (sqlite3.Error, OSError):
        return None
    try:
        known = {key for (key,) in db.execute("SELECT key FROM vectors")}
        wanted = {row.key for row in rows}
        if not rows:  # the folder isn't there right now, say: nothing to go by
            return 0
        missing = list({row.key: (row.key, row.doc.title, row.text) for row in rows if row.key not in known}.values())
        _fill(db, embedder, missing, on_progress)
        with db:
            db.executemany("DELETE FROM vectors WHERE key = ?", [(key,) for key in known - wanted])
        return len(missing)
    except (sqlite3.Error, OSError):
        return None
    finally:
        db.close()
        if own:
            embedder.close()


def nearest(question: str, docs: list, embedder=None) -> list | None:
    """The passages of *docs* closest in meaning to *question*, best first; None when that can't be told."""
    own = embedder is None
    embedder = embedder or Embedder()
    try:
        return _nearest(question, docs, embedder)
    except Exception:  # words alone still answer
        logger.warning("Couldn't search by meaning", exc_info=True)
        return None
    finally:
        if own:
            embedder.close()


def _nearest(question: str, docs: list, embedder) -> list | None:
    import numpy as np

    from ownscribe import passage_cache
    from ownscribe.meeting_qa import Passage
    from ownscribe.summarization.model_lock import model_turn

    rows = passage_cache.listing(docs)
    if not rows:
        return None
    db = _open()
    try:
        known = dict(db.execute("SELECT key, numbers FROM vectors"))
        missing = [(r.key, r.doc.title, r.text) for r in rows if r.key not in known][:TOP_UP]
        if missing:
            _fill(db, embedder, missing)
            known = dict(db.execute("SELECT key, numbers FROM vectors"))
    finally:
        db.close()
    rows = [r for r in rows if len(known.get(r.key, b"")) == DIMENSIONS]
    if not rows:
        return None
    with model_turn():
        asked = np.frombuffer(embedder.question(question), dtype="i1").astype("f4")
    table = np.frombuffer(b"".join(known[r.key] for r in rows), dtype="i1").reshape(len(rows), DIMENSIONS).astype("f4")
    alike = table @ asked / (np.linalg.norm(table, axis=1) * np.linalg.norm(asked) + 1e-9)
    out = []
    best = float(alike.max())
    for i in np.argsort(-alike)[:_BEST]:
        if alike[i] < max(FLOOR, _CLEAR * best):
            break
        row = rows[i]
        out.append(Passage(row.doc, row.text, row.start, kind=row.kind, score=float(alike[i])))
    return out


def blend(by_words: list, by_meaning: list) -> list:
    """One list from both, best first: a passage near the top of either comes early, one in both earlier."""
    places: dict[tuple, list] = {}
    for found in (by_words, by_meaning):
        for place, passage in enumerate(found):
            entry = places.setdefault((passage.meeting.folder, passage.start, passage.text), [passage, 0.0])
            entry[1] += 1 / (_RANK + place)
    for passage, score in places.values():
        passage.score = score
    return sorted((p for p, _ in places.values()), key=lambda p: (p.score, p.meeting.started), reverse=True)
