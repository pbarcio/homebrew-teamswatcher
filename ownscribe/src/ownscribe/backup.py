"""One file with everything worth keeping, and putting it back.

In it: the meetings (transcripts, notes, summaries, names, to-dos, emails; their audio when asked
for), the voices you named, and the settings of ownscribe and TeamsWatcher. Not the AI models or
the search indexes, which come back by themselves.

Restoring never overwrites a meeting: one that's already here is left as it is, and only the missing
ones are added. Settings and voices are replaced, after the ones from before are put aside in
~/.config/teamswatcher/before-restore-<date>.

The file is an ordinary zip, readable without TeamsWatcher. It isn't encrypted: whoever has it can
read the meetings.
"""

from __future__ import annotations

import contextlib
import json
import os
import shutil
import stat
import tempfile
import zipfile
import zlib
from collections import Counter
from collections.abc import Callable
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path, PurePosixPath

from ownscribe.config import Config

MANIFEST = "teamswatcher-backup.json"
FORMAT = 1
AUDIO = {".wav", ".flac", ".m4a"}
_LEAVE_OUT = {".DS_Store", ".unfinished.json"}
#: Only of use on the Mac it was made on: where the app is installed, what's been read of its mail.
_THIS_MAC = {"install.json", ".teamswatcher-defaults.toml", "mail_sync.json"}


class BackupError(RuntimeError):
    pass


@dataclass
class Place:
    """A folder in the backup, and where it is on this Mac."""

    name: str
    folder: Path


def _places(config: Config) -> list[Place]:
    from ownscribe.speakers.library import library_path

    home = Path.home()
    return [
        Place("meetings", config.output.resolved_dir),
        Place("settings/ownscribe", home / ".config" / "ownscribe"),
        Place("settings/teamswatcher", home / ".config" / "teamswatcher"),
        Place("voices", library_path().parent),
    ]


def _files(place: Place, audio: bool) -> list[tuple[Path, str]]:
    """(file, name in the backup) of what's kept from *place*."""
    if place.name == "voices":
        file = place.folder / "voices.json"
        return [(file, "voices/voices.json")] if file.is_file() else []
    found = []
    for parent, folders, names in os.walk(place.folder):
        folders[:] = sorted(f for f in folders if not f.startswith(("before-restore-", ".restore-"))
                            and not (Path(parent) / f).is_symlink())
        for name in sorted(names):
            path = Path(parent) / name
            if name in _LEAVE_OUT or name.endswith(".tmp") or path.is_symlink() or not path.is_file():
                continue
            if place.name.startswith("settings/") and (name in _THIS_MAC or ".bak" in name):
                continue
            if path.suffix.lower() in AUDIO and not audio:
                continue
            found.append((path, f"{place.name}/{path.relative_to(place.folder).as_posix()}"))
    return found


def measure(config: Config) -> dict:
    """{"meetings": how many, "bytes": of everything but audio, "audio_bytes"}."""
    from ownscribe.output.naming import recording_folders

    sizes = {True: 0, False: 0}
    for place in _places(config):
        for path, _ in _files(place, audio=True):
            sizes[path.suffix.lower() in AUDIO] += path.stat().st_size
    root = config.output.resolved_dir
    return {"meetings": sum(1 for _ in recording_folders(root)) if root.is_dir() else 0,
            "bytes": sizes[False], "audio_bytes": sizes[True]}


def back_up(config: Config, target: Path, audio: bool = False,
            on_progress: Callable[[int, int], None] | None = None) -> dict:
    """Writes the backup to *target* in one step: a stopped one leaves nothing behind, and an older
    backup of the same name stays until the new one is whole."""
    target = Path(target).expanduser()
    files = [row for place in _places(config) for row in _files(place, audio) if row[0] != target]
    if not files:
        raise BackupError("There's nothing to back up yet.")
    total = sum(path.stat().st_size for path, _ in files)
    free = shutil.disk_usage(target.parent).free
    # Text packs to about a third; audio hardly at all.
    if free < total * (1 if audio else 0.6) + 50_000_000:
        raise BackupError("There isn't enough free space there for the backup.")
    facts = measure(config)
    fd, name = tempfile.mkstemp(dir=target.parent, prefix=".TeamsWatcher-", suffix=".tmp")
    os.close(fd)
    part = Path(name)  # readable only by this account, as mkstemp makes it
    done = 0
    try:
        with zipfile.ZipFile(part, "w", zipfile.ZIP_DEFLATED, compresslevel=5, strict_timestamps=False) as pack:
            pack.writestr(MANIFEST, json.dumps({
                "format": FORMAT, "made": datetime.now().isoformat(timespec="seconds"),
                "meetings": facts["meetings"], "audio": audio, "files": len(files)}, indent=2))
            for path, inside in files:
                try:
                    size = path.stat().st_size
                    kind = zipfile.ZIP_STORED if path.suffix.lower() in {".flac", ".m4a"} else zipfile.ZIP_DEFLATED
                    pack.write(path, inside, compress_type=kind)
                except FileNotFoundError:  # renamed or deleted just now
                    continue
                done += size
                if on_progress:
                    on_progress(done, total)
        with zipfile.ZipFile(part) as pack:
            if broken := pack.testzip():
                raise BackupError(f"The backup didn't come out right ({broken}). Try again.")
        os.replace(part, target)
    except OSError as exc:
        raise BackupError(f"Couldn't write the backup: {exc.strerror or exc}") from exc
    finally:
        part.unlink(missing_ok=True)
    return {**facts, "file": str(target), "size": target.stat().st_size, "audio": audio}


def _open(source: Path) -> tuple[zipfile.ZipFile, dict]:
    try:
        pack = zipfile.ZipFile(source)
    except (OSError, zipfile.BadZipFile) as exc:
        raise BackupError("That file can't be opened as a TeamsWatcher backup.") from exc
    try:
        facts = json.loads(pack.read(MANIFEST))
        if not isinstance(facts, dict) or not isinstance(facts.get("format"), int):
            raise ValueError
    except (KeyError, ValueError, zipfile.BadZipFile) as exc:
        pack.close()
        raise BackupError("That isn't a TeamsWatcher backup.") from exc
    if facts["format"] > FORMAT:
        pack.close()
        raise BackupError("That backup was made by a newer TeamsWatcher. Update this one first.")
    return pack, facts


def look(source: Path) -> dict:
    """What's in a backup: {"made", "meetings", "audio", "files"}."""
    pack, facts = _open(Path(source).expanduser())
    pack.close()
    return {key: facts.get(key) for key in ("made", "meetings", "audio", "files")}


def _safe(name: str) -> PurePosixPath | None:
    """The path in *name*, unless it would end up outside its folder."""
    path = PurePosixPath(name)
    if path.is_absolute() or ".." in path.parts or "\\" in name or "\0" in name:
        return None
    return path


def _write(pack: zipfile.ZipFile, info: zipfile.ZipInfo, target: Path) -> None:
    target.parent.mkdir(parents=True, exist_ok=True)
    fd, name = tempfile.mkstemp(dir=target.parent, prefix=".restore-", suffix=".tmp")
    try:
        with os.fdopen(fd, "wb") as out, pack.open(info) as data:
            shutil.copyfileobj(data, out, 1 << 20)
        os.chmod(name, 0o600 if target.name in ("voices.json", "config.toml") else 0o644)
        with contextlib.suppress(ValueError, OverflowError):
            when = datetime(*info.date_time).timestamp()
            os.utime(name, (when, when))
        os.replace(name, target)
    finally:
        Path(name).unlink(missing_ok=True)


def _unit(path: PurePosixPath) -> PurePosixPath:
    """The meeting's or email's folder a file is in, which is added whole or not at all; for any
    other file, itself."""
    from ownscribe.emails import EMAILS_DIR
    from ownscribe.output.naming import parse_folder_name

    if path.parts[0] == EMAILS_DIR and len(path.parts) > 2:
        return PurePosixPath(*path.parts[:2])
    if not path.parts[0].startswith("."):
        for i, part in enumerate(path.parts[:-1]):
            if parse_folder_name(part):
                return PurePosixPath(*path.parts[: i + 1])
    return path


def _is_meeting(unit: PurePosixPath) -> bool:
    from ownscribe.output.naming import parse_folder_name

    return not unit.parts[0].startswith(".") and parse_folder_name(unit.name) is not None


def _already_here(root: Path, units: list[PurePosixPath]) -> set[PurePosixPath]:
    """Which of *units* are on this Mac. A meeting may have been renamed since: the date and time in front
    stay the same, which is enough to know it by when the backup has only one from that minute."""
    from ownscribe.output.naming import parse_folder_name, recording_folders

    here = {unit for unit in units if (root / unit).exists()}
    started = {parsed.started_key for _, parsed in recording_folders(root)}
    minutes = Counter(parse_folder_name(unit.name).started_key for unit in units if _is_meeting(unit))
    for unit in units:
        if _is_meeting(unit):
            key = parse_folder_name(unit.name).started_key
            if key in started and minutes[key] == 1:
                here.add(unit)
    return here


def _add_unit(pack: zipfile.ZipFile, root: Path, unit: PurePosixPath,
              files: list[tuple[zipfile.ZipInfo, PurePosixPath]]) -> None:
    """Puts one meeting in place in a single step, so one that's cut short isn't taken for a whole one."""
    target = root / unit
    if len(files) == 1 and files[0][1] == unit:
        _write(pack, files[0][0], target)
        return
    target.parent.mkdir(parents=True, exist_ok=True)
    staged = Path(tempfile.mkdtemp(dir=target.parent, prefix=".restore-"))
    try:
        for info, path in files:
            _write(pack, info, staged / path.relative_to(unit))
        staged.chmod(0o755)
        os.rename(staged, target)
    finally:
        shutil.rmtree(staged, ignore_errors=True)  # gone already, unless it was cut short


def _merge_typed(pack: zipfile.ZipFile, info: zipfile.ZipInfo, target: Path) -> None:
    """Commitments typed in on both Macs: this one's, and those of the backup that aren't among them."""
    from ownscribe.files import write_json

    try:
        mine, theirs = json.loads(target.read_text()), json.loads(pack.read(info))
        known = {item["id"] for item in mine["items"]}
        new = [item for item in theirs["items"] if item["id"] not in known]
        mine["items"] += new
    except (OSError, ValueError, KeyError, TypeError):
        return  # what's here stays as it is
    if new:
        write_json(target, mine)


def restore(config: Config, source: Path, on_progress: Callable[[int, int], None] | None = None) -> dict:
    """Puts a backup back. Returns {"added": meetings, "kept": meetings already here, "settings": bool,
    "aside": where the settings from before are}."""
    from ownscribe.actions import ACTIONS_FILE
    from ownscribe.commitments import TYPED_DIR

    pack, _ = _open(Path(source).expanduser())
    with pack:
        try:
            whole = pack.testzip() is None
        except (OSError, EOFError, zipfile.BadZipFile, zlib.error):
            whole = False
        if not whole:
            raise BackupError("The backup is damaged, so nothing was changed.")
        places = {place.name: place.folder for place in _places(config)}
        units: dict[PurePosixPath, list[tuple[zipfile.ZipInfo, PurePosixPath]]] = {}
        settings: list[tuple[zipfile.ZipInfo, Path]] = []
        total = 0
        for info in pack.infolist():
            path = _safe(info.filename)
            if path is None:
                raise BackupError("That backup has files that don't belong in one, so nothing was changed.")
            if info.is_dir() or info.filename == MANIFEST or stat.S_ISLNK(info.external_attr >> 16):
                continue
            if path.parts[0] == "meetings" and len(path.parts) > 1:
                inside = PurePosixPath(*path.parts[1:])
                units.setdefault(_unit(inside), []).append((info, inside))
            elif str(path) == "voices/voices.json":
                settings.append((info, places["voices"] / "voices.json"))
            elif path.parts[0] == "settings" and len(path.parts) > 2 and path.name not in _THIS_MAC \
                    and (folder := places.get(f"settings/{path.parts[1]}")):
                settings.append((info, folder / Path(*path.parts[2:])))
            total += info.file_size
        root = config.output.resolved_dir
        base = root
        while not base.exists():
            base = base.parent
        if shutil.disk_usage(base).free < total + 200_000_000:
            raise BackupError("There isn't enough free space on this Mac to restore it.")

        done = 0
        here = _already_here(root, list(units))
        for unit, files in units.items():
            if unit not in here:
                _add_unit(pack, root, unit, files)
            elif unit == PurePosixPath(TYPED_DIR, ACTIONS_FILE):
                _merge_typed(pack, files[0][0], root / unit)
            done += sum(info.file_size for info, _ in files)
            if on_progress:
                on_progress(done, total)
        # Last: a restore that stops before here can simply be run again.
        aside = _put_aside([target for _, target in settings])
        for info, target in settings:
            _write(pack, info, target)
            if target == places["settings/ownscribe"] / "config.toml":
                _keep_mine(target, config)
            elif target == places["settings/teamswatcher"] / "config.json":
                _keep_app_places(target, root)
        meetings = {unit for unit in units if _is_meeting(unit)}
    return {"added": len(meetings - here), "kept": len(meetings & here), "settings": bool(settings),
            "aside": str(aside) if aside else ""}


def _put_aside(targets: list[Path]) -> Path | None:
    """Copies the files about to be replaced to a folder of their own."""
    there = [t for t in targets if t.is_file()]
    if not there:
        return None
    home = Path.home()
    folder = home / ".config" / "teamswatcher" / f"before-restore-{datetime.now():%Y-%m-%d-%H%M%S}"
    for target in there:
        copy = folder / (target.relative_to(home) if target.is_relative_to(home) else Path(target.name))
        copy.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(target, copy)
    return folder


def _keep_mine(config_file: Path, config: Config) -> None:
    """The folders stay what they are on this Mac, as the backup's may not exist here, and so does the
    summary model, which was chosen for this Mac's memory."""
    from ownscribe.files import write_text
    from ownscribe.settings_file import set_value

    text = config_file.read_text()
    for dotted in ("output.dir", "output.audio_dir", "export.copy_to", "summarization.model",
                   "summarization.context_size"):
        section, key = dotted.split(".")
        text = set_value(text, dotted, getattr(getattr(config, section), key))
    write_text(config_file, text)


def _keep_app_places(config_file: Path, root: Path) -> None:
    from ownscribe.files import write_text

    try:
        data = json.loads(config_file.read_text())
    except ValueError:
        return
    if isinstance(data, dict):
        data["transcriptsDir"] = str(root)
        for key in ("ownscribePath", "logDir"):  # where things are on the other Mac
            data.pop(key, None)
        write_text(config_file, json.dumps(data, indent=2, ensure_ascii=False) + "\n")
