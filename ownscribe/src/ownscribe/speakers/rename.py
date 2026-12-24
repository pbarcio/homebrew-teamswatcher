"""Name the speakers of a recording after the call ("Speaker 2" -> "Sarah").

Rewrites the speaker labels in the recording's Transcript, Notes and Summary (and the
notes copy elsewhere, if there is one), updates speakers.json, and, when voices are
remembered, saves each named voice so later calls recognize it.
"""

from __future__ import annotations

import json
import logging
import re
from dataclasses import dataclass, field
from pathlib import Path

from ownscribe.files import write_json, write_text
from ownscribe.output.naming import find_notes, find_summary, find_transcript
from ownscribe.speakers.assign import RECORD_FILE, read_record
from ownscribe.speakers.library import MIN_SECONDS_TO_REMEMBER, VoiceLibrary

logger = logging.getLogger(__name__)

_FRONT_SPEAKERS_RE = re.compile(r"^speakers: \[.*\]$", re.MULTILINE)


@dataclass
class RenameResult:
    changed_files: list[Path] = field(default_factory=list)
    remembered: list[str] = field(default_factory=list)
    problems: list[str] = field(default_factory=list)


def clean_name(name: str) -> str:
    """A name safe to put in a transcript header: no '*', brackets or line breaks."""
    name = re.sub(r"[*\[\]\r\n\t]+", " ", name or "")
    return re.sub(r"\s+", " ", name).strip()[:60]


def _mention_re(label: str) -> re.Pattern:
    # "Speaker 1" must not match inside "Speaker 10"; "Them" must not match "Theme".
    return re.compile(rf"(?<![\w]){re.escape(label)}(?![\w])")


def _rename_markdown(text: str, names: dict[str, str]) -> str:
    """Speaker headers (**Label** [mm:ss]), "Label:" lines and mentions in prose."""
    for old, new in names.items():
        text = re.sub(rf"^\*\*{re.escape(old)}\*\*(?= \[)", f"**{new}**", text, flags=re.MULTILINE)
        if not old.startswith("Speaker "):
            # A plain word like "Them" is only renamed where it is clearly the speaker label.
            text = re.sub(rf"^{re.escape(old)}:", f"{new}:", text, flags=re.MULTILINE)
            continue
        text = _mention_re(old).sub(new, text)
    return text


def _prose_names(names: dict[str, str], people: list[str]) -> dict[str, str]:
    """The renames that also apply to what's written about someone ("Arther agreed to..."). Not when
    the old name is still right on its own ("Arthur" for "Arthur Nettleton") or could be someone else's."""
    out = {}
    for old, new in names.items():
        words = old.lower().split()
        if old.startswith("Speaker ") or old in ("Them", "Me") or len(old) < 3 or not old[0].isupper():
            continue
        if new.lower().split()[: len(words)] == words:
            continue
        others = [p for p in people if p not in (old, new)]
        if any(set(words) & set(p.lower().split()) for p in others):
            continue
        out[old] = new
    return out


def _rename_prose(text: str, names: dict[str, str]) -> str:
    """Names in what was written about the meeting. What people said, below "Transcript", stays as it was."""
    heading = re.search(r"^#{1,3} Transcript\s*$", text, re.MULTILINE)
    end = heading.start() if heading else len(text)
    written, said = text[:end], text[end:]
    for old, new in names.items():
        written = _mention_re(old).sub(lambda _, new=new: new, written)
    return written + said


def _rename_json_prose(text: str, names: dict[str, str]) -> str:
    """The same for the written fields of chapters.json and actions.json."""
    data = json.loads(text)

    def walk(node):
        if isinstance(node, dict):
            return {k: walk(v) if isinstance(v, dict | list) or k in ("title", "summary", "gist", "text") else v
                    for k, v in node.items()}
        if isinstance(node, list):
            return [walk(v) for v in node]
        return _rename_prose(node, names) if isinstance(node, str) else node

    return json.dumps(walk(data), indent=2, ensure_ascii=False)


def _rename_front_matter(text: str, names: dict[str, str]) -> str:
    match = _FRONT_SPEAKERS_RE.search(text.split("\n---", 1)[0] if text.startswith("---") else "")
    if not match:
        return text
    try:
        speakers = json.loads(match.group(0)[len("speakers: ") :])
    except ValueError:
        return text
    renamed: list[str] = []
    for s in speakers:
        new = names.get(s, s)
        if new not in renamed:
            renamed.append(new)
    line = "speakers: [" + ", ".join(json.dumps(s, ensure_ascii=False) for s in renamed) + "]"
    return text[: match.start()] + line + text[match.end() :]


def _rename_json_transcript(text: str, names: dict[str, str]) -> str:
    data = json.loads(text)

    def walk(node):
        if isinstance(node, dict):
            for key, value in node.items():
                if key == "speaker" and isinstance(value, str) and value in names:
                    node[key] = names[value]
                else:
                    walk(value)
        elif isinstance(node, list):
            for item in node:
                walk(item)

    walk(data)
    return json.dumps(data, indent=2, ensure_ascii=False)


def _rewrite(path: Path, transform, result: RenameResult) -> None:
    try:
        before = path.read_text()
        after = transform(before)
        if after != before:
            write_text(path, after)
            result.changed_files.append(path)
    except (OSError, ValueError) as exc:
        result.problems.append(f"Could not update {path.name}: {exc}")


def rename_speakers(
    folder: Path,
    names: dict[str, str],
    *,
    remember: bool = False,
    library: VoiceLibrary | None = None,
    extra_notes: list[Path] | None = None,
) -> RenameResult:
    """Rename speakers in *folder*: *names* maps current labels to new names.

    Two labels given the same name become one speaker. *extra_notes* are copies of the
    notes file kept elsewhere (e.g. OneDrive) to update too.
    """
    result = RenameResult()
    record = read_record(folder)
    me_label = (record or {}).get("me", "")
    names = {old: clean_name(new) for old, new in names.items() if clean_name(new) and clean_name(new) != old}
    if me_label:
        names.pop(me_label, None)  # your own label comes from Settings, not from here
    if not names:
        return result

    md_files = [p for p in (find_transcript(folder, ("md",)), find_summary(folder, ("md",)), find_notes(folder)) if p]
    for path in md_files:
        _rewrite(path, lambda t: _rename_front_matter(_rename_markdown(t, names), names), result)
    for path in extra_notes or []:
        if path.is_file():
            _rewrite(path, lambda t: _rename_front_matter(_rename_markdown(t, names), names), result)
    for path in (find_transcript(folder, ("json",)), find_summary(folder, ("json",))):
        if path is not None:
            _rewrite(path, lambda t: _rename_json_transcript(t, names), result)

    people = [s.get("label") or "" for s in (record or {}).get("speakers", [])] + ([me_label] if me_label else [])
    prose = _prose_names(names, people)
    if prose:
        written = [find_summary(folder, ("md",)), find_notes(folder), folder / "Follow-up.md", *(extra_notes or [])]
        for path in written:
            if path is not None and path.is_file():
                _rewrite(path, lambda t: _rename_prose(t, prose), result)
        for name in ("chapters.json", "actions.json"):
            if (folder / name).is_file():
                _rewrite(folder / name, lambda t: _rename_json_prose(t, prose), result)

    if record is not None:
        merged: list[dict] = []
        for speaker in record["speakers"]:
            old = speaker.get("label")
            if old in names:
                speaker["label"] = names[old]
                speaker["named"] = True
                speaker["recognized"] = False
                speaker.pop("ignored", None)
                speaker.pop("suggestion", None)
                speaker.pop("suggestion_source", None)
            same = next((m for m in merged if m.get("label") == speaker.get("label")), None)
            if same is None:
                merged.append(speaker)
                continue
            same["seconds"] = round(same.get("seconds", 0) + speaker.get("seconds", 0), 1)
            same["samples"] = sorted(
                [*same.get("samples", []), *speaker.get("samples", [])], key=lambda s: s.get("start", 0)
            )[:3]
            if "embedding" in speaker:
                same.setdefault("extra_embeddings", []).append(speaker["embedding"])
        record["speakers"] = merged

        if remember:
            import numpy as np

            library = library or VoiceLibrary()
            for speaker in merged:
                if not speaker.get("named") or speaker.get("label") == record.get("them"):
                    continue
                # Only voices you named: a guess isn't learned from until you've confirmed it.
                if speaker.get("recognized"):
                    continue
                # A few seconds make a poor print, and would blur the person's others.
                if float(speaker.get("seconds") or 0) < MIN_SECONDS_TO_REMEMBER:
                    continue
                prints = [speaker.get("embedding"), *speaker.get("extra_embeddings", [])]
                for vector in (p for p in prints if p):
                    library.add(speaker["label"], np.asarray(vector, dtype=np.float32))
                    if speaker["label"] not in result.remembered:
                        result.remembered.append(speaker["label"])
            for speaker in merged:
                speaker.pop("extra_embeddings", None)
            if result.remembered:
                try:
                    library.save()
                except OSError as exc:  # the names in the meeting are what was asked for
                    logging.getLogger(__name__).warning("Voices not remembered: %s", exc)
                    result.remembered = []
        else:
            for speaker in merged:
                speaker.pop("extra_embeddings", None)

        path = folder / RECORD_FILE
        write_json(path, record)
        result.changed_files.append(path)

    # Action items owned by a renamed speaker, and mentions of them in the task text.
    from ownscribe.actions import ACTIONS_FILE

    actions_path = folder / ACTIONS_FILE
    if actions_path.exists():
        try:
            data = json.loads(actions_path.read_text())
            changed = False
            for item in data.get("items", []):
                if item.get("owner") in names:
                    item["owner"] = names[item["owner"]]
                    changed = True
                for old_label, new_name in names.items():
                    if old_label.startswith("Speaker "):
                        text = _mention_re(old_label).sub(new_name, item.get("text", ""))
                        if text != item.get("text"):
                            item["text"] = text
                            changed = True
            if changed:
                write_json(actions_path, data)
                result.changed_files.append(actions_path)
        except (OSError, ValueError):
            result.problems.append(f"Couldn't update {actions_path.name}")

    # Chapters that mention them ("Speaker 2 explained the routing").
    chapters_path = folder / "chapters.json"
    labels = {old: new for old, new in names.items() if old.startswith("Speaker ")}
    if labels and chapters_path.exists():
        def mentions(text: str) -> str:
            for old_label, new_name in labels.items():
                text = _mention_re(old_label).sub(new_name, text)
            return text

        _rewrite(chapters_path, mentions, result)
    return result


def notes_copy_path(copy_dir: Path | None, folder: Path) -> Path | None:
    """Where the notes copy for *folder* would be in *copy_dir* (named after the folder)."""
    if copy_dir is None:
        return None
    return copy_dir / f"{folder.name}.md"
