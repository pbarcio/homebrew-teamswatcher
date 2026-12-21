"""Scoring the notes against meetings you've checked, so a change can be measured, not felt.

Check a meeting once: fix its action items (add what was missed, remove what isn't one, set the
owners), then mark it checked. The corrected list is kept in ``<notes folder>/.checked/`` as the
right answer. ``ownscribe score`` lists each checked meeting's action items again with the
local model, writes nothing to the meeting, and compares:

- missed: in your list, not found;
- extra: found, not in your list;
- wrong owner: found, given to someone else.

It also counts known slips in the summaries as saved, and how well voices are told apart.
Results are kept, so each run shows the change since the last one. Everything stays on this Mac.
"""

from __future__ import annotations

import hashlib
import json
from datetime import datetime
from pathlib import Path

from ownscribe.actions import ActionItem, extract_actions, read_actions, same_item

CHECKED_DIR = ".checked"
RESULTS_FILE = "results.json"
KEEP_RESULTS = 50


def checked_folder(output_dir: Path) -> Path:
    return Path(output_dir) / CHECKED_DIR


def _path(output_dir: Path, folder: Path) -> Path:
    # By the start time in the folder's name, which stays when a meeting is renamed.
    stamp = Path(folder).name.split(" – ")[0]
    return checked_folder(output_dir) / f"{stamp}.json"


def check(output_dir: Path, folder: Path) -> int:
    """Keeps the meeting's action items, as corrected, as the right answer. Returns how many."""
    folder = Path(folder)
    items = [{"text": i.text, "owner": i.owner} for i in read_actions(folder) if not i.dismissed]
    path = _path(output_dir, folder)
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(json.dumps({"folder": str(folder), "checked": datetime.now().isoformat(timespec="minutes"),
                                "items": items}, indent=2, ensure_ascii=False))
    return len(items)


def uncheck(output_dir: Path, folder: Path) -> bool:
    path = _path(output_dir, folder)
    if not path.exists():
        return False
    path.unlink()
    return True


def checked(output_dir: Path) -> list[tuple[Path, list[dict]]]:
    """(folder, right items) of each checked meeting still there, oldest first."""
    from ownscribe.output.naming import recording_folders

    base = checked_folder(output_dir)
    if not base.is_dir():
        return []
    by_stamp = {folder.name.split(" – ")[0]: folder for folder, _ in recording_folders(Path(output_dir))}
    out = []
    for path in sorted(base.glob("*.json")):
        if path.name == RESULTS_FILE or path.stem not in by_stamp:
            continue
        try:
            data = json.loads(path.read_text())
        except (OSError, ValueError):
            continue
        out.append((by_stamp[path.stem], [i for i in data.get("items", []) if isinstance(i, dict)]))
    return out


def _same_owner(a: str | None, b: str | None, me: str) -> bool:
    from ownscribe.commitments import my_names

    mine = my_names(me)
    a, b = (a or "").strip().lower(), (b or "").strip().lower()
    if a in mine and b in mine:
        return True
    return a == b or bool(a and b and a.split()[0] == b.split()[0])


def compare(right: list[dict], found: list[ActionItem], me: str) -> dict:
    """How *found* does against the *right* items: each found item answers at most one."""
    pairs = sorted(((same_item(r["text"], f.text), i, j) for i, r in enumerate(right) for j, f in enumerate(found)),
                   reverse=True)
    used_right: dict[int, int] = {}
    used_found: set[int] = set()
    for score, i, j in pairs:
        if score < 0.5:
            break
        if i not in used_right and j not in used_found:
            used_right[i] = j
            used_found.add(j)
    wrong = [{"text": right[i]["text"], "right": right[i].get("owner"), "got": found[j].owner}
             for i, j in used_right.items() if not _same_owner(right[i].get("owner"), found[j].owner, me)]
    return {"right": len(right), "matched": len(used_right),
            "missed": [r["text"] for i, r in enumerate(right) if i not in used_right],
            "extra": [f.text for j, f in enumerate(found) if j not in used_found], "wrong_owner": wrong}


def summary_slips(output_dir: Path) -> dict:
    """Known slips in the summaries as saved: {"summaries", "stray_none", "attendance", "repeats"}."""
    from ownscribe.output.naming import find_summary, recording_folders
    from ownscribe.summarization.tidy import is_attendance, is_nothing, tidy_summary

    out = {"summaries": 0, "with_slips": 0, "stray_none": 0, "attendance": 0}
    if not Path(output_dir).is_dir():
        return out
    for folder, _ in recording_folders(Path(output_dir)):
        path = find_summary(folder, ("md",))
        if path is None:
            continue
        text = path.read_text(errors="replace")
        out["summaries"] += 1
        tidied = tidy_summary(text)
        if tidied == text:
            continue
        out["with_slips"] += 1
        before, after = text.split("\n"), tidied.split("\n")
        out["stray_none"] += max(0, sum(map(is_nothing, before)) - sum(map(is_nothing, after)))
        out["attendance"] += max(0, sum(map(is_attendance, before)) - sum(map(is_attendance, after)))
    return out


def _voices() -> dict | None:
    try:
        from ownscribe.speakers.library import VoiceLibrary

        report = VoiceLibrary().report()
    except Exception:  # no voice library, or its packages aren't installed
        return None
    if not report["people"]:
        return None
    return {"people": len(report["people"]), "same": (report["same"] or {}).get("median"),
            "other": (report["other"] or {}).get("median"), "suggested": report.get("suggested_threshold")}


def _setup_id() -> str:
    """Changes when the prompt does, to say why a score moved."""
    from ownscribe.summarization.prompts import ACTIONS_PROMPT, ACTIONS_SYSTEM

    return hashlib.sha256((ACTIONS_SYSTEM + ACTIONS_PROMPT).encode()).hexdigest()[:8]


def results(output_dir: Path) -> list[dict]:
    """Past scores, newest last."""
    try:
        data = json.loads((checked_folder(output_dir) / RESULTS_FILE).read_text())
    except (OSError, ValueError):
        return []
    return data if isinstance(data, list) else []


def score(output_dir: Path, summarizer, me: str, model: str = "", on_progress=None, save: bool = True) -> dict:
    """Scores every checked meeting. Nothing in the meetings changes."""
    from ownscribe.corrections import load
    from ownscribe.output.export import started_at
    from ownscribe.output.markdown import parse_transcript
    from ownscribe.output.naming import find_transcript, parse_folder_name

    rows = []
    targets = checked(output_dir)
    for n, (folder, right) in enumerate(targets, 1):
        parsed = parse_folder_name(folder.name)
        title = (parsed.title if parsed else None) or folder.name
        if on_progress:
            on_progress(n, len(targets), title)
        transcript = find_transcript(folder, ("md",))
        result = parse_transcript(transcript.read_text(errors="replace")) if transcript else None
        if result is None:
            continue
        try:
            found = extract_actions(summarizer, result, me, started_at(folder).date(),
                                    learned=load(output_dir, exclude=folder))
        except Exception as exc:  # one failure doesn't lose the rest
            rows.append({"folder": str(folder), "title": title, "error": str(exc) or type(exc).__name__})
            continue
        rows.append({"folder": str(folder), "title": title, **compare(right, found, me)})
    good = [r for r in rows if "error" not in r]
    total = {
        "when": datetime.now().isoformat(timespec="minutes"), "model": model, "prompt": _setup_id(),
        "meetings": len(good), "failed": len(rows) - len(good),
        "right": sum(r["right"] for r in good), "matched": sum(r["matched"] for r in good),
        "missed": sum(len(r["missed"]) for r in good), "extra": sum(len(r["extra"]) for r in good),
        "wrong_owner": sum(len(r["wrong_owner"]) for r in good),
        "summaries": summary_slips(output_dir), "voices": _voices(),
    }
    history = results(output_dir)
    if save and good:
        checked_folder(output_dir).mkdir(parents=True, exist_ok=True)
        (checked_folder(output_dir) / RESULTS_FILE).write_text(
            json.dumps([*history, total][-KEEP_RESULTS:], indent=2, ensure_ascii=False))
    return {"total": total, "previous": history[-1] if history else None, "meetings": rows}
