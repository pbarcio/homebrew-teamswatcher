"""A search index of every passage, kept on this Mac so Ask and live recall answer quickly.

Splitting and tokenizing every transcript takes seconds on a library of a few hundred calls,
and live recall does it every minute during a call. Here each meeting or email is read once
and kept in ~/.cache/ownscribe/passages.db (SQLite); only what changed is read again, and a
search only loads passages that share a word with the question.

It's a cache: delete it any time. Callers fall back to reading the files when it can't be used.
"""

from __future__ import annotations

import contextlib
import os
import sqlite3
from collections import Counter
from collections.abc import Callable, Iterable
from dataclasses import dataclass
from pathlib import Path

#: Goes up when passages are split or tokenized differently.
VERSION = 2


def cache_path() -> Path:
    return Path.home() / ".cache" / "ownscribe" / "passages.db"


def _signature(doc) -> str:
    parts = [doc.title]
    files = [doc.transcript or doc.notes, doc.summary, *doc.extra_files]
    for path in files:
        if path is None:
            continue
        try:
            stat = path.stat()
        except OSError:
            continue
        parts.append(f"{path.name}:{stat.st_mtime_ns}:{stat.st_size}")
    return "|".join(parts)


def _connect(path: Path) -> sqlite3.Connection:
    path.parent.mkdir(parents=True, exist_ok=True)
    fresh = not path.exists()
    db = sqlite3.connect(path, timeout=10)
    if fresh:
        with contextlib.suppress(OSError):
            os.chmod(path, 0o600)  # it holds what was said
    try:
        current = db.execute("PRAGMA user_version").fetchone()[0]
    except sqlite3.Error:
        db.close()
        raise
    if current != VERSION:
        with db:
            for table in ("docs", "passages", "terms"):
                db.execute(f"DROP TABLE IF EXISTS {table}")
            db.execute("CREATE TABLE docs (id INTEGER PRIMARY KEY, folder TEXT UNIQUE, sig TEXT, "
                       "count INTEGER, words INTEGER)")
            db.execute("CREATE TABLE passages (id INTEGER PRIMARY KEY, doc INTEGER, start REAL, kind TEXT, "
                       "text TEXT, key BLOB)")
            db.execute("CREATE INDEX passages_doc ON passages (doc)")
            db.execute("CREATE VIRTUAL TABLE terms USING fts5 (tokens, tokenize = \"unicode61 remove_diacritics 0\")")
            db.execute(f"PRAGMA user_version = {VERSION}")
    return db


def _drop(db: sqlite3.Connection, doc_id: int) -> None:
    db.execute("DELETE FROM terms WHERE rowid IN (SELECT id FROM passages WHERE doc = ?)", (doc_id,))
    db.execute("DELETE FROM passages WHERE doc = ?", (doc_id,))
    db.execute("DELETE FROM docs WHERE id = ?", (doc_id,))


@dataclass
class Row:
    """One passage, as listing() gives it."""

    doc: object
    start: float | None
    kind: str
    text: str
    key: bytes  # changes with its meeting's title or its text


def _try(work: Callable):
    """*work*() on the cache, once more from nothing when it's damaged; None when it can't be used."""
    for attempt in (1, 2):
        try:
            return work()
        except (sqlite3.OperationalError, OSError):  # busy, or a full or read-only disk
            return None
        except sqlite3.DatabaseError:
            if attempt == 2:
                return None
            # Damaged: it's only a copy, so start it again. Left as it is, every search would be slow.
            path = cache_path()
            for leftover in (path, path.with_name(path.name + "-journal")):
                with contextlib.suppress(OSError):
                    leftover.unlink()
        except sqlite3.Error:
            return None
    return None


def candidates(docs: list, words: Iterable[str], build: Callable, tokenize: Callable) -> tuple[list, int, int] | None:
    """(passages of *docs* sharing a word with *words*, tokens filled in; passages in all of *docs*;
    their words in total). None when the cache can't be used."""
    words = list(words)
    return _try(lambda: _candidates(docs, words, build, tokenize))


def listing(docs: list) -> list[Row] | None:
    """Every passage of *docs*, in the order of *docs*. None when the cache can't be used."""
    return _try(lambda: _listing(docs))


def _listing(docs: list) -> list[Row]:
    from ownscribe.meeting_qa import build_passages, tokenize

    db = _connect(cache_path())
    try:
        by_id = _refresh(db, docs, build_passages, tokenize)[0]
        rows: dict[int, list[Row]] = {}
        for doc_id, start, kind, text, key in db.execute(
                "SELECT doc, start, kind, text, key FROM passages ORDER BY id"):
            if doc_id in by_id:
                rows.setdefault(doc_id, []).append(Row(by_id[doc_id], start, kind, text, key))
        return [row for doc_id in by_id for row in rows.get(doc_id, [])]
    finally:
        db.close()


def _refresh(db: sqlite3.Connection, docs: list, build: Callable, tokenize: Callable) -> tuple[dict, int, int]:
    """Reads what changed. Returns ({row ID: doc}, passages in all of *docs*, their words in total)."""
    from ownscribe.meaning import passage_key

    known = {folder: (i, sig, count, total)
             for i, folder, sig, count, total in db.execute("SELECT id, folder, sig, count, words FROM docs")}
    by_id: dict[int, object] = {}
    passages_total = words_total = 0
    with db:
        for doc in docs:
            key, sig = str(doc.folder), _signature(doc)
            row = known.get(key)
            if row is None or row[1] != sig:
                if row is not None:
                    _drop(db, row[0])
                try:
                    built = build(doc)
                except OSError:
                    continue
                cursor = db.execute("INSERT INTO docs (folder, sig, count, words) VALUES (?, ?, 0, 0)", (key, sig))
                doc_id, total = cursor.lastrowid, 0
                title = tokenize(doc.title) * 2  # title words count double
                for p in built:
                    tokens = tokenize(p.text) + title
                    total += len(tokens)
                    pid = db.execute("INSERT INTO passages (doc, start, kind, text, key) VALUES (?, ?, ?, ?, ?)",
                                     (doc_id, p.start, p.kind, p.text, passage_key(doc.title, p.text))).lastrowid
                    db.execute("INSERT INTO terms (rowid, tokens) VALUES (?, ?)", (pid, " ".join(tokens)))
                db.execute("UPDATE docs SET count = ?, words = ? WHERE id = ?", (len(built), total, doc_id))
                row = (doc_id, sig, len(built), total)
                known[key] = row
            by_id[row[0]] = doc
            passages_total += row[2]
            words_total += row[3]
        # Renamed or deleted since: their words go too.
        asked = {str(d.folder) for d in docs}
        for folder, row in known.items():
            if folder not in asked and not os.path.exists(folder):
                _drop(db, row[0])
    return by_id, passages_total, words_total


def _candidates(docs: list, words: list[str], build: Callable, tokenize: Callable) -> tuple[list, int, int]:
    from ownscribe.meeting_qa import Passage

    wanted = sorted({w for w in words if w})
    db = _connect(cache_path())
    try:
        by_id, passages_total, words_total = _refresh(db, docs, build, tokenize)
        if not wanted or not by_id:
            return [], passages_total, words_total
        match = " OR ".join(f'"{w}"' for w in wanted)
        found = []
        for pid, tokens in db.execute("SELECT rowid, tokens FROM terms WHERE terms MATCH ?", (match,)):
            found.append((pid, tokens))
        rows: dict[int, tuple] = {}
        ids = [pid for pid, _ in found]
        for i in range(0, len(ids), 500):
            chunk = ids[i : i + 500]
            marks = ",".join("?" * len(chunk))
            for pid, doc_id, start, kind, text in db.execute(
                    f"SELECT id, doc, start, kind, text FROM passages WHERE id IN ({marks})", chunk):
                rows[pid] = (doc_id, start, kind, text)
        out = []
        for pid, tokens in found:
            row = rows.get(pid)
            if row is None or row[0] not in by_id:
                continue
            out.append(Passage(by_id[row[0]], row[3], row[1], kind=row[2], tokens=tokens.split(" ")))
        return out, passages_total, words_total
    finally:
        db.close()


def document_counts(passages: list) -> Counter:
    """In how many passages each word appears."""
    df: Counter = Counter()
    for p in passages:
        df.update(set(p.tokens))
    return df
