"""Recording folder names and layout.

Recordings are grouped by year and month, one folder each::

    ~/ownscribe/2026/2026-10 October/2026-10-19 Mon 14.05 – Spec handoff/
        Notes.md  Transcript.md  Summary.md  recording.wav ...

While recording, before a title exists, the folder is just ``2026-10-19 Mon 14.05``.
Older layouts are still recognised wherever folders are read:

- ``2026-10-19 1405 - Spec handoff`` (TeamsWatcher 0.4 to 0.8), directly in the output folder
- ``2026-10-19_1405_spec-handoff`` (upstream ownscribe)

and so are their file names (``transcript.md``, ``summary.md``, ``<folder name>.md``).
``ownscribe tidy`` moves and renames them to the current layout.
"""

from __future__ import annotations

import re
from collections.abc import Iterator
from dataclasses import dataclass
from datetime import date, datetime
from pathlib import Path

WEEKDAYS = ("Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun")
MONTHS = (
    "January", "February", "March", "April", "May", "June",
    "July", "August", "September", "October", "November", "December",
)

#: Between the time and the title. An en dash reads as a separator, not as part of a word.
TITLE_SEPARATOR = " – "

NOTES_FILE = "Notes.md"
TRANSCRIPT_STEM = "Transcript"
SUMMARY_STEM = "Summary"

_WEEKDAY = "|".join(WEEKDAYS)
_DUP = r"(?: \((?P<n>\d+)\))?"
_CURRENT_RE = re.compile(
    rf"^(?P<date>\d{{4}}-\d{{2}}-\d{{2}}) (?:{_WEEKDAY}) (?P<h>\d{{2}})\.(?P<m>\d{{2}}){_DUP}(?: [–-] (?P<title>.+))?$"
)
_DASH_RE = re.compile(rf"^(?P<date>\d{{4}}-\d{{2}}-\d{{2}}) (?P<h>\d{{2}})(?P<m>\d{{2}}){_DUP}(?: - (?P<title>.+))?$")
_OLD_RE = re.compile(r"^(?P<date>\d{4}-\d{2}-\d{2})_(?P<h>\d{2})(?P<m>\d{2})(?:_(?P<slug>.+))?$")
_YEAR_RE = re.compile(r"^\d{4}$")
_MONTH_RE = re.compile(r"^(?P<year>\d{4})-(?P<month>\d{2})(?: .*)?$")
_UNSAFE_CHARS = re.compile(r'[\\/:*?"<>|\x00-\x1f]+')
_DUPLICATE_SUFFIX = re.compile(r" \(\d+\)$")


@dataclass(frozen=True)
class FolderName:
    date: str  # YYYY-MM-DD
    hour: str
    minute: str
    title: str | None  # None until the recording has been titled
    legacy: bool  # upstream style (underscores)
    current: bool = False  # today's style ("2026-10-19 Mon 14.05 – Title")

    @property
    def started(self) -> datetime:
        return datetime.strptime(f"{self.date} {self.hour}{self.minute}", "%Y-%m-%d %H%M")

    @property
    def started_key(self) -> tuple[str, str, str]:
        """Sorts by start time, even for an invalid date (unlike .started)."""
        return self.date, self.hour, self.minute

    @property
    def stamp(self) -> str:
        """The current-style stamp for this folder's start time."""
        return _stamp(self.date, self.hour, self.minute)


def _stamp(day: str, hour: str, minute: str) -> str:
    try:
        weekday = WEEKDAYS[date.fromisoformat(day).weekday()]
    except ValueError:
        return f"{day} {hour}.{minute}"
    return f"{day} {weekday} {hour}.{minute}"


def stamp_for(moment: datetime) -> str:
    """'2026-10-19 Mon 14.05': sorts by date, and reads at a glance. (Finder can't show ':'.)"""
    return _stamp(f"{moment:%Y-%m-%d}", f"{moment:%H}", f"{moment:%M}")


def month_folder_name(moment: datetime | date) -> str:
    return f"{moment:%Y-%m} {MONTHS[moment.month - 1]}"


def month_dir(base: Path, moment: datetime | date) -> Path:
    """base/2026/2026-10 October"""
    return base / f"{moment:%Y}" / month_folder_name(moment)


def safe_title(title: str, max_length: int = 80) -> str:
    """A title usable in file and folder names on macOS (and in Finder)."""
    cleaned = _UNSAFE_CHARS.sub(" ", title or "").strip(" .")
    cleaned = re.sub(r"\s+", " ", cleaned)[:max_length].rstrip(" .")
    return cleaned


def slug_to_title(slug: str) -> str:
    """'quarterly-planning' -> 'Quarterly planning' (for folders named by upstream ownscribe)."""
    words = slug.replace("-", " ").replace("_", " ").strip()
    return words[:1].upper() + words[1:]


def parse_folder_name(name: str) -> FolderName | None:
    for pattern, current in ((_CURRENT_RE, True), (_DASH_RE, False)):
        if m := pattern.match(name):
            title = m.group("title")
            if title:
                title = _DUPLICATE_SUFFIX.sub("", title)
            return FolderName(m.group("date"), m.group("h"), m.group("m"), title or None, False, current)
    if m := _OLD_RE.match(name):
        slug = m.group("slug")
        return FolderName(m.group("date"), m.group("h"), m.group("m"), slug_to_title(slug) if slug else None, True)
    return None


def folder_name(stamp: str, title: str | None) -> str:
    title = safe_title(title or "")
    return f"{stamp}{TITLE_SEPARATOR}{title}" if title else stamp


def unique_path(path: Path, extension: str = "") -> Path:
    """*path*, or the first free 'name (2)', 'name (3)', ... next to it.

    Pass the file *extension* (e.g. ".md") for files; folder names may contain dots.
    """
    if not path.exists():
        return path
    stem = path.name[: -len(extension)] if extension and path.name.endswith(extension) else path.name
    suffix = extension if extension and path.name.endswith(extension) else ""
    n = 2
    while True:
        candidate = path.with_name(f"{stem} ({n}){suffix}")
        if not candidate.exists():
            return candidate
        n += 1


# -- Where recordings live ---------------------------------------------------------------


def is_month_dir(path: Path, base: Path) -> bool:
    """True for base/YYYY/YYYY-MM ... folders."""
    return (
        path.parent.parent == base
        and bool(_YEAR_RE.match(path.parent.name))
        and bool(_MONTH_RE.match(path.name))
        and path.name.startswith(path.parent.name + "-")
    )


def in_recordings_tree(folder: Path, base: Path) -> bool:
    """Whether *folder* is a recording folder ownscribe manages: in a month folder of
    *base*, or (older layouts) directly in *base*."""
    try:
        folder, base = folder.resolve(), base.resolve()
    except OSError:
        return False
    return folder.parent == base or is_month_dir(folder.parent, base)


def recording_folders(base: Path) -> Iterator[tuple[Path, FolderName]]:
    """Every recording folder under *base*: in year/month folders, and directly in
    *base* (older layouts). Unordered."""
    if not base.is_dir():
        return
    for entry in base.iterdir():
        if not entry.is_dir():
            continue
        if parsed := parse_folder_name(entry.name):
            yield entry, parsed
        elif _YEAR_RE.match(entry.name):
            for month in entry.iterdir():
                if not (month.is_dir() and _MONTH_RE.match(month.name)):
                    continue
                for folder in month.iterdir():
                    if folder.is_dir() and (parsed := parse_folder_name(folder.name)):
                        yield folder, parsed


def relative_to_base(folder: Path, base: Path) -> Path:
    """*folder*'s path inside *base* (for mirroring it in a separate audio folder)."""
    try:
        return folder.resolve().relative_to(base.resolve())
    except (OSError, ValueError):
        return Path(folder.name)


# -- Files inside a recording folder -----------------------------------------------------


def transcript_name(ext: str = "md") -> str:
    return f"{TRANSCRIPT_STEM}.{ext}"


def summary_name(ext: str = "md") -> str:
    return f"{SUMMARY_STEM}.{ext}"


def find_file(folder: Path, stem: str, extensions: tuple[str, ...] = ("md", "json")) -> Path | None:
    """folder/Stem.ext, or the older lower-case folder/stem.ext."""
    for ext in extensions:
        for name in (f"{stem.capitalize()}.{ext}", f"{stem.lower()}.{ext}"):
            path = folder / name
            if path.is_file():
                return path
    return None


def find_transcript(folder: Path, extensions: tuple[str, ...] = ("md", "json")) -> Path | None:
    return find_file(folder, TRANSCRIPT_STEM, extensions)


def find_summary(folder: Path, extensions: tuple[str, ...] = ("md", "json")) -> Path | None:
    return find_file(folder, SUMMARY_STEM, extensions)


_NOT_NOTES = {"transcript.md", "summary.md", "speakers.md"}


def find_notes(folder: Path) -> Path | None:
    """Notes.md, or the older '<folder name>.md' (or any other Markdown file in the folder)."""
    for name in (NOTES_FILE, f"{folder.name}.md"):
        path = folder / name
        if path.is_file():
            return path
    candidates = sorted(p for p in folder.glob("*.md") if p.name.lower() not in _NOT_NOTES)
    return candidates[0] if candidates else None
