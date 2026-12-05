from __future__ import annotations

import subprocess
import sys
import time

from ownscribe.summarization.model_lock import model_turn


def test_processes_take_turns(tmp_path, monkeypatch):
    monkeypatch.setenv("XDG_CACHE_HOME", str(tmp_path))
    holder = (
        "import time\n"
        "from ownscribe.summarization.model_lock import model_turn\n"
        "with model_turn():\n"
        "    print('in', flush=True)\n"
        "    time.sleep(0.6)\n"
    )
    other = subprocess.Popen([sys.executable, "-c", holder], stdout=subprocess.PIPE, text=True,
                             env={**__import__("os").environ, "XDG_CACHE_HOME": str(tmp_path)})
    assert other.stdout.readline().strip() == "in"
    start = time.monotonic()
    with model_turn(), model_turn():  # nested in one process doesn't deadlock
        waited = time.monotonic() - start
    other.wait()
    assert waited > 0.3
