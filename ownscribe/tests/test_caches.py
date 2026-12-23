"""The caches are copies: a damaged one is made again, never in the way."""
from __future__ import annotations

import json
import sqlite3
from pathlib import Path

import pytest

from ownscribe import passage_cache
from ownscribe.meeting_qa import build_passages, discover_meetings, tokenize
from ownscribe.meetings_index import build_index


@pytest.fixture
def library(tmp_path, monkeypatch):
    monkeypatch.setattr(passage_cache, "cache_path", lambda: tmp_path / "cache" / "passages.db")
    out = tmp_path / "out"
    for hour, text in (("09", "The cutover is on Friday."), ("10", "Label printing is broken again.")):
        folder = out / "2026" / "2026-12 December" / f"2026-12-22 Tue {hour}.00 – Call {hour}"
        folder.mkdir(parents=True)
        (folder / "Transcript.md").write_text(f"# Transcript\n\n**Me** [00:01]\n{text}\n")
    return out


def test_a_damaged_passage_cache_is_started_again(library):
    docs = discover_meetings(library)

    def search():
        found = passage_cache.candidates(docs, tokenize("cutover"), build_passages, tokenize)
        assert found is not None
        return [p.meeting.title for p in found[0]]

    assert search() == ["Call 09"]
    path = passage_cache.cache_path()
    path.write_bytes(b"this is not a database, whatever its name says" * 100)
    assert search() == ["Call 09"]
    with sqlite3.connect(path) as db:
        assert db.execute("SELECT count(*) FROM docs").fetchone() == (2,)


def test_a_damaged_index_entry_is_read_again(library, tmp_path):
    cache = tmp_path / "index.json"
    assert len(build_index(library, cache=cache)) == 2
    written = cache.stat().st_mtime_ns
    assert len(build_index(library, cache=cache)) == 2 and cache.stat().st_mtime_ns == written
    data = json.loads(cache.read_text())
    first = next(iter(data["meetings"].values()))
    first["entry"] = {"title": "half"}
    cache.write_text(json.dumps(data))
    assert sorted(e.title for e in build_index(library, cache=cache)) == ["Call 09", "Call 10"]
    for bad in ("[]", '{"version": 1', json.dumps({**data, "meetings": 3})):
        cache.write_text(bad)
        assert len(build_index(library, cache=cache)) == 2


def test_the_model_is_not_looked_up_online_once_downloaded(tmp_path, monkeypatch):
    import huggingface_hub

    from ownscribe.summarization.llama_cpp_summarizer import _ensure_model

    model = tmp_path / "m.gguf"
    model.write_bytes(b"x")
    monkeypatch.setattr(huggingface_hub, "try_to_load_from_cache", lambda *args: str(model))

    def online(**kwargs):
        raise AssertionError("asked the internet")

    monkeypatch.setattr(huggingface_hub, "hf_hub_download", online)
    assert _ensure_model("hf:owner/repo/m.gguf") == Path(model)


def test_a_tool_that_breaks_does_not_end_the_connection():
    from ownscribe.mcp_server import TOOLS, handle

    class Tools:
        def __getattr__(self, name):
            def broken(**kwargs):
                raise KeyError("speaker")
            return broken

    reply = handle(Tools(), {"id": 1, "method": "tools/call", "params": {"name": TOOLS[0]["name"], "arguments": {}}})
    assert reply["result"]["isError"]
