"""meeting.json: small facts about a recording that other files don't hold.

    {"version": 1, "template": "project"}

"template" is the summary template the summary was written with, so TeamsWatcher can show
it and offer the others.
"""

from __future__ import annotations

import json
from pathlib import Path

INFO_FILE = "meeting.json"


def read_info(folder: Path) -> dict:
    try:
        data = json.loads((Path(folder) / INFO_FILE).read_text())
    except (OSError, ValueError):
        return {}
    return data if isinstance(data, dict) else {}


def update_info(folder: Path, **values) -> Path:
    """Merges *values* into meeting.json (a value of None removes the key)."""
    data = read_info(folder)
    data["version"] = 1
    for key, value in values.items():
        if value is None:
            data.pop(key, None)
        else:
            data[key] = value
    path = Path(folder) / INFO_FILE
    path.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n")
    return path
