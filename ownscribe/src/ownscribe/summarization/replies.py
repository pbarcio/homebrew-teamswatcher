"""Reading lists out of the model's JSON replies."""

from __future__ import annotations

import json
import re


def json_items(reply: str, key: str) -> list[dict]:
    """The objects in {"<key>": [...]} in *reply*. A reply cut off part-way (the model ran out of
    room) still gives the objects before the cut. No answer at all, or one with no such list, raises
    RuntimeError: an empty list has to mean "there are none", not "it failed"."""
    if not reply.strip():
        raise RuntimeError("The local model returned no answer.")
    start, end = reply.find("{"), reply.rfind("}")
    if 0 <= start < end:
        try:
            data = json.loads(reply[start : end + 1])
        except ValueError:
            data = None
        if isinstance(data, dict):
            if not isinstance(data.get(key), list):
                raise RuntimeError("The local model's answer couldn't be read.")
            return [item for item in data[key] if isinstance(item, dict)]
    opening = re.search(rf'"{re.escape(key)}"\s*:\s*\[', reply)
    if opening is None:
        raise RuntimeError("The local model's answer couldn't be read.")
    decoder, at, items = json.JSONDecoder(), opening.end(), []
    while True:
        while at < len(reply) and reply[at] in " \t\r\n,":
            at += 1
        try:
            item, at = decoder.raw_decode(reply, at)
        except ValueError:
            break
        if isinstance(item, dict):
            items.append(item)
    if not items:
        raise RuntimeError("The local model's answer was cut off.")
    return items
