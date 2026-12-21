"""Learning from corrections: what you fixed in earlier lists, shown to the local model.

There's no separate log. The lists themselves (actions.json) say what you changed:

- "dismissed": you said it's not a commitment;
- "owner_was": the owner the model gave it ("" for nobody) before you changed it;
- "added": the model missed it and you typed it in.

A few of these that fit the meeting or email at hand (else the newest) go into the prompt.
"""

from __future__ import annotations

import re
from dataclasses import dataclass, field
from pathlib import Path

NOT_ITEMS, OWNERS, MISSED = 8, 5, 5


@dataclass
class Corrections:
    """(text, …) newest first."""

    not_items: list[str] = field(default_factory=list)
    owners: list[tuple[str, str, str]] = field(default_factory=list)  # text, was, now
    missed: list[tuple[str, str]] = field(default_factory=list)  # text, owner

    @property
    def count(self) -> int:
        return len(self.not_items) + len(self.owners) + len(self.missed)

    def prompt(self, text: str) -> str:
        """The block added to the system prompt for a transcript or email, or ""."""
        from ownscribe.meeting_qa import tokenize

        words = set(tokenize(text))

        def pick(rows: list, limit: int) -> list:
            def fit(row) -> float:
                own = set(tokenize(row if isinstance(row, str) else row[0]))
                return round(len(own & words) / len(own), 1) if own else 0.0

            return sorted(rows, key=fit, reverse=True)[:limit]  # stable: newest first among equals

        parts = []
        if self.not_items:
            parts.append("These were listed before and are NOT action items, so leave out items of the same kind:\n"
                         + "\n".join(f"- {t}" for t in pick(self.not_items, NOT_ITEMS)))
        if self.owners:
            parts.append("The owner was wrong on these, so take care who really agreed to do it:\n"
                         + "\n".join(f'- "{t}": {now or "nobody"}, not {was or "nobody"}'
                                     for t, was, now in pick(self.owners, OWNERS)))
        if self.missed:
            parts.append("These were missed before, so include items of the same kind:\n"
                         + "\n".join(f"- {t}" + (f" ({owner})" if owner else "")
                                     for t, owner in pick(self.missed, MISSED)))
        if not parts:
            return ""
        return ("\n\nThe person has corrected earlier lists. Learn from these examples, but only list what "
                "this one says:\n" + "\n".join(parts))


def load(output_dir: Path, exclude: Path | None = None) -> Corrections:
    """Every correction in the notes folder, newest first, without those made in *exclude* (so
    scoring a checked meeting doesn't give the answers away)."""
    from ownscribe.actions import read_actions
    from ownscribe.emails import all_emails
    from ownscribe.output.naming import recording_folders

    output_dir = Path(output_dir)
    skip = exclude.resolve() if exclude else None
    folders: list[tuple[str, Path]] = []
    if output_dir.is_dir():
        for folder, parsed in recording_folders(output_dir):
            try:
                folders.append((parsed.started.isoformat(), folder))
            except ValueError:
                continue
        folders += [(info.get("sent") or "", folder) for folder, info in all_emails(output_dir)]
    folders.sort(key=lambda row: row[0], reverse=True)
    out = Corrections()
    for _, folder in folders:
        if skip is not None and folder.resolve() == skip:
            continue
        for item in read_actions(folder):
            if item.dismissed:
                if not item.added:
                    out.not_items.append(item.text)
            elif item.added:
                out.missed.append((item.text, item.owner or ""))
            elif item.owner_was is not None and (item.owner or "") != item.owner_was \
                    and not re.match(r"speaker \d+$", item.owner_was, re.I):  # a voice without a name yet
                out.owners.append((item.text, item.owner_was, item.owner or ""))
    return out
