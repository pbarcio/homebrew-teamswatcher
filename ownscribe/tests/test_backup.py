"""Backing up everything to one file, and putting it back."""

from __future__ import annotations

import json
import tomllib
import zipfile
from pathlib import Path
from unittest import mock

import pytest
from click.testing import CliRunner

from ownscribe import backup
from ownscribe.backup import BackupError, back_up, look, measure, restore
from ownscribe.cli import cli
from ownscribe.config import Config

DAY = "2026/2026-12 December"
QWEN, LLAMA = "hf:a/b/big.gguf", "hf:a/b/small.gguf"


class Mac:
    """A made-up Mac: its own home folder."""

    def __init__(self, home: Path, monkeypatch, model: str):
        self.home, self._monkeypatch = home, monkeypatch
        self.config = Config()
        self.config.output.dir = str(home / "ownscribe")
        self.config.summarization.model = model
        self.root = home / "ownscribe"
        self.root.mkdir(parents=True)

    def use(self):
        self._monkeypatch.setattr(Path, "home", classmethod(lambda cls: self.home))
        self._monkeypatch.setenv("XDG_DATA_HOME", str(self.home / ".local" / "share"))
        return self.config

    def put(self, path: str, text: str | bytes = "x") -> Path:
        file = self.home / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_bytes(text if isinstance(text, bytes) else text.encode())
        return file

    def meeting(self, name: str, text: str = "words", audio: bool = False) -> Path:
        self.put(f"ownscribe/{DAY}/{name}/Transcript.md", text)
        self.put(f"ownscribe/{DAY}/{name}/Notes.md", text)
        if audio:
            self.put(f"ownscribe/{DAY}/{name}/recording.flac", b"a" * 5000)
        return self.root / DAY / name

    def read(self, path: str) -> str:
        return (self.home / path).read_text()


@pytest.fixture
def old(tmp_path, monkeypatch):
    mac = Mac(tmp_path / "old", monkeypatch, QWEN)
    mac.meeting("2026-12-22 Tue 08.00 – Vendor sync", audio=True)
    mac.meeting("2026-12-22 Tue 09.00 – Règles")
    mac.meeting("2026-12-22 Tue 10.00 – One")
    mac.meeting("2026-12-22 Tue 10.00 – Two")
    mac.put("ownscribe/.emails/2026-12-20 Quote/email.json", "{}")
    mac.put("ownscribe/.emails/2026-12-20 Quote/earlier/1.eml", "Hi")
    mac.put("ownscribe/.commitments/actions.json", json.dumps({"version": 1, "items": [{"id": "a"}, {"id": "b"}]}))
    mac.put(".config/ownscribe/config.toml",
            f'[transcription]\nhotwords = "Contoso"\nmodel = "turbo"\n[output]\ndir = "/Users/old/ownscribe"\n'
            f'[summarization]\nmodel = "{QWEN}"\ncontext_size = 32768\n')
    mac.put(".config/ownscribe/projects.json", '{"projects": []}')
    mac.put(".config/ownscribe/mail_sync.json", "{}")
    mac.put(".config/teamswatcher/config.json", '{"appearance": "dark", "transcriptsDir": "/Users/old/ownscribe"}')
    mac.put(".config/teamswatcher/install.json", "{}")
    mac.put(".local/share/ownscribe/voices.json", '{"people": [{"name": "Dana Fox"}]}')
    return mac


@pytest.fixture
def new(tmp_path, monkeypatch):
    mac = Mac(tmp_path / "new", monkeypatch, LLAMA)
    mac.config.summarization.context_size = 16384
    return mac


def _tree(folder: Path) -> dict[str, bytes]:
    return {str(f.relative_to(folder)): f.read_bytes() for f in sorted(folder.rglob("*")) if f.is_file()}


def test_a_new_mac_gets_everything(old, new, tmp_path):
    file = tmp_path / "b.zip"
    made = back_up(old.use(), file, audio=True)
    assert made["meetings"] == 4 and made["size"] == file.stat().st_size
    assert file.stat().st_mode & 0o077 == 0  # only this account can read it
    assert look(file)["meetings"] == 4
    result = restore(new.use(), file)
    assert (result["added"], result["kept"], result["settings"], result["aside"]) == (4, 0, True, "")
    assert _tree(new.root) == _tree(old.root)
    assert "Dana Fox" in new.read(".local/share/ownscribe/voices.json")
    assert (new.home / ".config/ownscribe/projects.json").exists()
    # Only of use on the other Mac.
    assert not (new.home / ".config/teamswatcher/install.json").exists()
    assert not (new.home / ".config/ownscribe/mail_sync.json").exists()
    assert not list(new.home.rglob(".restore-*"))


def test_folders_and_the_summary_model_stay_this_macs(old, new, tmp_path):
    back_up(old.use(), tmp_path / "b.zip")
    restore(new.use(), tmp_path / "b.zip")
    settings = tomllib.loads(new.read(".config/ownscribe/config.toml"))
    assert settings["transcription"] == {"hotwords": "Contoso", "model": "turbo"}
    assert settings["output"]["dir"] == str(new.root)
    assert settings["summarization"] == {"model": LLAMA, "context_size": 16384}
    app = json.loads(new.read(".config/teamswatcher/config.json"))
    assert app == {"appearance": "dark", "transcriptsDir": str(new.root)}


def test_audio_only_when_asked_for(old, tmp_path):
    config = old.use()
    assert measure(config)["audio_bytes"] == 5000
    back_up(config, tmp_path / "b.zip")
    with zipfile.ZipFile(tmp_path / "b.zip") as pack:
        assert not [n for n in pack.namelist() if n.endswith(".flac")]


def test_what_is_here_already_is_left_alone(old, new, tmp_path):
    back_up(old.use(), tmp_path / "b.zip")
    renamed = new.meeting("2026-12-22 Tue 08.00 – Vendor sync, renamed", "corrected by hand")
    same = new.meeting("2026-12-22 Tue 10.00 – One", "mine")
    new.put("ownscribe/.commitments/actions.json",
            json.dumps({"version": 1, "items": [{"id": "b", "done": True}, {"id": "c"}]}))
    new.put(".local/share/ownscribe/voices.json", '{"people": [{"name": "Lee Park"}]}')
    result = restore(new.use(), tmp_path / "b.zip")
    assert (result["added"], result["kept"]) == (2, 2)
    names = {f.name for f in (new.root / DAY).iterdir()}
    assert names == {renamed.name, same.name, "2026-12-22 Tue 09.00 – Règles", "2026-12-22 Tue 10.00 – Two"}
    assert (renamed / "Notes.md").read_text() == "corrected by hand" and (same / "Notes.md").read_text() == "mine"
    items = json.loads(new.read("ownscribe/.commitments/actions.json"))["items"]
    assert items == [{"id": "b", "done": True}, {"id": "c"}, {"id": "a"}]
    # Voices are replaced, and the ones from before are kept.
    assert "Dana Fox" in new.read(".local/share/ownscribe/voices.json")
    assert "Lee Park" in (Path(result["aside"]) / ".local/share/ownscribe/voices.json").read_text()


def test_twice_changes_nothing_more(old, new, tmp_path):
    back_up(old.use(), tmp_path / "b.zip")
    restore(new.use(), tmp_path / "b.zip")
    before = _tree(new.root)
    result = restore(new.config, tmp_path / "b.zip")
    assert (result["added"], result["kept"]) == (0, 4) and _tree(new.root) == before


def test_a_restore_cut_short_can_be_run_again(old, new, tmp_path, monkeypatch):
    back_up(old.use(), tmp_path / "b.zip")
    new.use()
    real, calls = backup._write, []

    def stops(pack, info, target):
        calls.append(target)
        if len(calls) == 6:  # in the middle of a meeting
            raise KeyboardInterrupt
        real(pack, info, target)

    with mock.patch.object(backup, "_write", stops), pytest.raises(KeyboardInterrupt):
        restore(new.config, tmp_path / "b.zip")
    assert not (new.home / ".config/ownscribe/config.toml").exists() and not list(new.home.rglob(".restore-*"))
    restore(new.config, tmp_path / "b.zip")
    assert _tree(new.root) == {k: v for k, v in _tree(old.root).items() if not k.endswith(".flac")}


def test_a_stopped_backup_leaves_the_older_one(old, tmp_path):
    file = tmp_path / "b.zip"
    file.write_bytes(b"the older one")

    def stop(done, total):
        raise KeyboardInterrupt

    with pytest.raises(KeyboardInterrupt):
        back_up(old.use(), file, on_progress=stop)
    assert file.read_bytes() == b"the older one" and not list(tmp_path.glob(".Teams*"))


def test_other_files_are_refused(new, tmp_path):
    config = new.use()
    (tmp_path / "text.zip").write_text("hello")
    with zipfile.ZipFile(tmp_path / "other.zip", "w") as pack:
        pack.writestr("a.txt", "a")
    with zipfile.ZipFile(tmp_path / "newer.zip", "w") as pack:
        pack.writestr(backup.MANIFEST, '{"format": 99}')
    for name in ("text.zip", "other.zip", "newer.zip"):
        with pytest.raises(BackupError):
            restore(config, tmp_path / name)


@pytest.mark.parametrize("name", ["meetings/../../../evil.txt", "/etc/evil", "settings/ownscribe/../../../evil"])
def test_nothing_is_written_outside_its_folders(new, tmp_path, name):
    with zipfile.ZipFile(tmp_path / "b.zip", "w") as pack:
        pack.writestr(backup.MANIFEST, '{"format": 1}')
        pack.writestr("meetings/fine.txt", "fine")
        pack.writestr(name, "evil")
    with pytest.raises(BackupError):
        restore(new.use(), tmp_path / "b.zip")
    assert not list(tmp_path.rglob("*evil*")) and not (new.root / "fine.txt").exists()


def test_a_damaged_backup_changes_nothing(old, new, tmp_path):
    file = tmp_path / "b.zip"
    back_up(old.use(), file)
    data = bytearray(file.read_bytes())
    with zipfile.ZipFile(file) as pack:
        info = next(i for i in pack.infolist() if i.filename.endswith("voices.json"))
    data[info.header_offset + 30 + len(info.filename) + 3] ^= 0xFF
    file.write_bytes(bytes(data))
    with pytest.raises(BackupError, match="damaged"):
        restore(new.use(), file)
    assert not (new.root / DAY).exists()


def test_not_enough_space(old, tmp_path):
    with mock.patch("shutil.disk_usage", return_value=mock.Mock(free=1000)), pytest.raises(BackupError, match="space"):
        back_up(old.use(), tmp_path / "b.zip")


def test_the_commands(old, new, tmp_path):
    file = str(tmp_path / "b.zip")
    with mock.patch("ownscribe.cli.Config.load", return_value=old.use()):
        size = json.loads(CliRunner().invoke(cli, ["backup", "--json"]).stdout)
        assert size["event"] == "done" and size["meetings"] == 4
        lines = [json.loads(x) for x in CliRunner().invoke(cli, ["backup", file, "--json"]).stdout.splitlines()]
        assert lines[-1]["event"] == "done" and {"event": "progress", "percent": 100} in lines
    with mock.patch("ownscribe.cli.Config.load", return_value=new.use()):
        seen = json.loads(CliRunner().invoke(cli, ["restore", file, "--look", "--json"]).stdout)
        assert seen["meetings"] == 4 and not (new.root / DAY).exists()
        lines = CliRunner().invoke(cli, ["restore", file, "--json"]).stdout.splitlines()
        assert json.loads(lines[-1])["added"] == 4
        (tmp_path / "bad.zip").write_text("no")
        bad = CliRunner().invoke(cli, ["restore", str(tmp_path / "bad.zip"), "--json"])
        assert bad.exit_code == 1 and json.loads(bad.stdout)["event"] == "error"
