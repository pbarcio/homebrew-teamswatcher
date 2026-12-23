"""Big model files carry on where they stopped (downloads.py), against a small local server."""

from __future__ import annotations

import hashlib
import threading
from http.server import BaseHTTPRequestHandler, HTTPServer
from types import SimpleNamespace

import pytest

from ownscribe import downloads

pytestmark = pytest.mark.real_downloads
DATA = bytes(range(256)) * 4000
SHA = hashlib.sha256(DATA).hexdigest()


@pytest.fixture
def hub(tmp_path, monkeypatch):
    """A server that can cut the connection (`cuts`: bytes sent before each cut) or ignore ranges."""
    state = SimpleNamespace(asked=[], cuts=[], ranges=True, data=DATA, blob=tmp_path / "blobs" / SHA)

    class Handler(BaseHTTPRequestHandler):
        def do_GET(self):
            wanted = self.headers.get("Range")
            start = int(wanted[6:-1]) if wanted and state.ranges else 0
            state.asked.append(int(wanted[6:-1]) if wanted else 0)
            body = state.data[start:]
            self.send_response(206 if start else 200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body[: state.cuts.pop(0)] if state.cuts else body)

        def log_message(self, *args):
            pass

    server = HTTPServer(("127.0.0.1", 0), Handler)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    meta = SimpleNamespace(etag=SHA, size=len(DATA), location=f"http://127.0.0.1:{server.server_port}/m")
    monkeypatch.setattr(downloads, "BIG", 1000)
    monkeypatch.setattr(downloads, "_metadata", lambda repo, filename: meta)
    monkeypatch.setattr(downloads, "_blob", lambda repo, sha256: state.blob)
    monkeypatch.setattr(downloads.time, "sleep", lambda seconds: None)
    state.meta = meta
    yield state
    server.shutdown()
    server.server_close()


def part(hub):
    return hub.blob.with_name(f"{SHA}.part")


def test_carries_on_from_what_an_earlier_run_left(hub):
    hub.blob.parent.mkdir()
    part(hub).write_bytes(DATA[:300_000])
    seen = []
    downloads.fetch("a/b", "m", lambda done, total: seen.append((done, total)))
    assert hub.asked == [300_000]
    assert hub.blob.read_bytes() == DATA and not part(hub).exists()
    assert seen[-1] == (len(DATA), len(DATA))


def test_carries_on_after_a_lost_connection(hub):
    hub.cuts = [200_000, 100_000]
    downloads.fetch("a/b", "m")
    assert hub.asked == [0, 200_000, 300_000] and hub.blob.read_bytes() == DATA


def test_what_is_there_is_kept_when_the_connection_stays_away(hub):
    hub.cuts = [200_000] + [0] * 10
    with pytest.raises(downloads.DownloadStoppedError):
        downloads.fetch("a/b", "m")
    assert part(hub).stat().st_size == 200_000 and not hub.blob.exists()


def test_starts_over_when_the_server_sends_everything_again(hub):
    hub.ranges = False
    hub.blob.parent.mkdir()
    part(hub).write_bytes(DATA[:300_000])
    downloads.fetch("a/b", "m")
    assert hub.blob.read_bytes() == DATA


def test_a_damaged_file_never_reaches_the_cache(hub):
    hub.data = b"x" + DATA[1:]
    with pytest.raises(downloads.DownloadStoppedError, match="damaged"):
        downloads.fetch("a/b", "m")
    assert not hub.blob.exists() and not part(hub).exists()


def test_small_and_unchecked_files_are_left_to_huggingface_hub(hub):
    hub.meta.etag = "abc"
    downloads.fetch("a/b", "m")
    hub.meta.etag, hub.meta.size = SHA, 10
    downloads.fetch("a/b", "m")
    assert hub.asked == [] and not hub.blob.exists()
