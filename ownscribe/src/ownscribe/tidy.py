"""Bring the output folder up to the current layout, one readable folder per recording.

- Moves recording folders into year/month folders and renames them to
  "2026-10-19 Mon 14.05 – Title" (from "2026-10-19 1405 - Title", upstream's
  "2026-10-19_1405_slug" and untitled folders).
- Renames the files inside: transcript.md -> Transcript.md, summary.md -> Summary.md,
  "<folder name>.md" -> Notes.md.
- Moves notes from the old separate Exports folder into the matching recording folder.
- Removes recording folders that are empty, and the Exports folder once it's empty.

`plan_tidy` only looks; `apply_tidy` makes the changes. Nothing is ever deleted except
empty folders (and macOS .DS_Store files inside them).
"""

from __future__ import annotations

import contextlib
import time
from dataclasses import dataclass, field
from pathlib import Path

from ownscribe.output.naming import (
    NOTES_FILE,
    SUMMARY_STEM,
    TRANSCRIPT_STEM,
    folder_name,
    month_dir,
    parse_folder_name,
    recording_folders,
    unique_path,
)

_IGNORED_FILES = {".DS_Store"}


@dataclass
class TidyPlan:
    renames: list[tuple[Path, Path]] = field(default_factory=list)  # folder -> new folder (may move)
    file_renames: list[tuple[Path, Path]] = field(default_factory=list)  # file -> new name, in the NEW folder
    moves: list[tuple[Path, Path]] = field(default_factory=list)  # export file -> notes path
    removals: list[Path] = field(default_factory=list)  # empty folders
    unmatched_exports: list[Path] = field(default_factory=list)
    in_use: list[Path] = field(default_factory=list)  # changed recently: may still be recording

    @property
    def empty(self) -> bool:
        return not (self.renames or self.file_renames or self.moves or self.removals)


def _is_empty(folder: Path) -> bool:
    return all(p.name in _IGNORED_FILES for p in folder.rglob("*") if p.is_file())


def _last_change(folder: Path) -> float:
    """Newest modification time of the folder or anything in it (a growing recording counts)."""
    newest = folder.stat().st_mtime
    for p in folder.rglob("*"):
        with contextlib.suppress(OSError):
            newest = max(newest, p.stat().st_mtime)
    return newest


def _export_stamp_and_title(path: Path) -> tuple[str, str | None] | None:
    parsed = parse_folder_name(path.stem)  # export files share the folder naming scheme
    if parsed is None or parsed.legacy:
        return None
    return parsed.stamp, parsed.title


def _file_renames(folder: Path, target: Path) -> tuple[list[tuple[Path, Path]], bool]:
    """Old-style file names in *folder*, with their new names in *target*.
    Also returns whether the folder will have a Notes.md afterwards."""
    names = {p.name for p in folder.iterdir() if p.is_file()}
    renames: list[tuple[Path, Path]] = []
    planned: set[str] = set()

    def plan(old: str, new: str) -> None:
        # A case-only rename ("transcript.md" -> "Transcript.md") is fine on macOS.
        if old in names and old != new and (new not in names or new.lower() == old.lower()) and new not in planned:
            renames.append((target / old, target / new))
            planned.add(new)

    for ext in ("md", "json"):
        plan(f"{TRANSCRIPT_STEM.lower()}.{ext}", f"{TRANSCRIPT_STEM}.{ext}")
        plan(f"{SUMMARY_STEM.lower()}.{ext}", f"{SUMMARY_STEM}.{ext}")
    plan(f"{folder.name}.md", NOTES_FILE)
    return renames, NOTES_FILE in names or NOTES_FILE in planned


def plan_tidy(
    output_dir: Path,
    export_dirs: list[Path],
    default_title: str = "Recording",
    min_age_seconds: float = 600,
) -> TidyPlan:
    """What tidying would change. Folders changed in the last *min_age_seconds* are left
    alone, so a recording (or its processing) in progress is never renamed or removed."""
    plan = TidyPlan()
    cutoff = time.time() - min_age_seconds
    if not output_dir.is_dir():
        return plan

    exports: dict[str, list[Path]] = {}
    for export_dir in export_dirs:
        if export_dir.is_dir():
            for f in sorted(export_dir.glob("*.md")):
                if parsed := _export_stamp_and_title(f):
                    exports.setdefault(parsed[0], []).append(f)
                else:
                    plan.unmatched_exports.append(f)

    export_dir_set = {d.resolve() for d in export_dirs if d.exists()}
    folders = sorted(
        ((f, p) for f, p in recording_folders(output_dir) if f.resolve() not in export_dir_set),
        key=lambda item: (item[1].started_key, item[0].name),
    )
    # Every folder that will exist afterwards, so new names never clash.
    taken = {f for f, _ in folders}

    for folder, parsed in folders:
        if _last_change(folder) > cutoff:
            plan.in_use.append(folder)
            exports.pop(parsed.stamp, None)  # its notes stay in Exports for now
            continue
        if _is_empty(folder):
            plan.removals.append(folder)
            taken.discard(folder)
            continue

        matching_exports = exports.pop(parsed.stamp, [])
        export_title = next(
            (t for f in matching_exports if (t := _export_stamp_and_title(f)[1])), None
        )
        title = parsed.title or export_title or default_title
        try:
            started = parsed.started
        except ValueError:
            continue
        target = month_dir(output_dir, started) / folder_name(parsed.stamp, title)
        if target != folder:
            if target in taken:
                base_name, n = target.name, 2
                while (candidate := target.with_name(f"{base_name} ({n})")) in taken or candidate.exists():
                    n += 1
                target = candidate
            taken.discard(folder)
            taken.add(target)
            plan.renames.append((folder, target))

        file_renames, has_notes = _file_renames(folder, target)
        plan.file_renames.extend(file_renames)

        for i, export in enumerate(matching_exports):
            if i == 0 and not has_notes:
                notes_name = NOTES_FILE
            else:
                notes_name = "Notes (from Exports).md" if i == 0 else f"Notes (from Exports {i + 1}).md"
            plan.moves.append((export, target / notes_name))

    for leftovers in exports.values():
        plan.unmatched_exports.extend(leftovers)

    for export_dir in export_dirs:
        if export_dir.is_dir():
            moved = {src for src, _ in plan.moves}
            remaining = [p for p in export_dir.rglob("*") if p.is_file() and p.name not in _IGNORED_FILES]
            if all(p in moved for p in remaining):
                plan.removals.append(export_dir)
    return plan


def _remove_empty_folder(folder: Path) -> None:
    for p in sorted(folder.rglob("*"), key=lambda p: len(p.parts), reverse=True):
        if p.is_file() and p.name in _IGNORED_FILES:
            p.unlink()
        elif p.is_dir():
            p.rmdir()
    folder.rmdir()


def apply_tidy(plan: TidyPlan) -> list[str]:
    """Carry out *plan*. Returns problems (if any) as messages; continues past them."""
    problems = []
    failed: dict[Path, Path] = {}  # planned folder -> where it still is, if its move failed
    for src, dst in plan.renames:
        try:
            if dst.exists():
                dst = unique_path(dst)
            dst.parent.mkdir(parents=True, exist_ok=True)
            src.rename(dst)
        except OSError as e:
            failed[dst] = src
            problems.append(f"Could not move {src.name}: {e}")

    def where(path: Path) -> Path:
        """*path* inside its planned folder, or inside the folder's old place if it didn't move."""
        folder = failed.get(path.parent)
        return folder / path.name if folder is not None else path

    for src, dst in plan.file_renames:
        src, dst = where(src), where(dst)
        try:
            if src.exists():
                src.rename(dst)
        except OSError as e:
            problems.append(f"Could not rename {src}: {e}")
    for src, dst in plan.moves:
        dst = where(dst)
        try:
            src.rename(unique_path(dst, ".md"))
        except OSError as e:
            problems.append(f"Could not move {src.name}: {e}")
    for folder in plan.removals:
        try:
            if folder.exists() and _is_empty(folder):
                _remove_empty_folder(folder)
        except OSError as e:
            problems.append(f"Could not remove {folder.name}: {e}")
    return problems
