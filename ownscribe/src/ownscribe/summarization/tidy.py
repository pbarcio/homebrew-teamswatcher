"""Small fixes to what the summary model writes, so notes don't carry its habits.

- "None." beside real items (long calls are summarized in parts, and one part had nothing);
- who was invited or on the call, listed as a decision;
- the same point twice in one section.

Only bullets are touched; a section left empty says "None.".
"""

from __future__ import annotations

import re

_BULLET = re.compile(r"^\s*(?:[-*•]|\d+[.)])\s+")
_SAID = r"( (were|was|are))?( (made|raised|mentioned|noted|identified|recorded|discussed|stated|left open))?" \
        r"( (in|during|on|for) (this|the) (meeting|call|part|section|transcript))?"
_NOTHING = re.compile(r"^(n/a|nothing|not applicable|none|no (explicit |clear |major |unresolved )?"
                      r"(decisions|open questions|questions|action items|blockers|risks))" + _SAID + r"\.?$", re.I)
_ATTENDANCE = re.compile(
    r"^(attendees?|participants?|invitees?|present|in attendance)\s*:|"
    r"^[^.;]{0,160}\b(was|were|is|are|had been|have been)\s+(also\s+|all\s+)?"
    r"(invited|in attendance|present|on the (call|invite|meeting invite))\b(?! to (lead|own|join|take|run|present))"
    r"(\s+(to|on|at|in|for)\s+(the|this)\s+(call|meeting|invite|session))?[^.;]{0,30}\.?$|"
    r"^[^.;]{0,120}\b(attended|joined)\s+(the|this)\s+(call|meeting|session)\.?$", re.I)


def _plain(line: str) -> str:
    return _BULLET.sub("", line).replace("**", "").strip()


def is_nothing(line: str) -> bool:
    return bool(_NOTHING.match(_plain(line)))


def is_attendance(line: str) -> bool:
    """A line that only says who was there or invited, which isn't a decision."""
    return bool(_ATTENDANCE.match(_plain(line)))


def tidy_summary(text: str) -> str:
    lines = text.split("\n")
    out: list[str] = []
    section: list[str] = []
    heading = ""

    def flush() -> None:
        body = [line for line in section if line.strip()]
        keep = list(section)
        if "decision" in heading.lower():
            keep = [line for line in keep if not (_BULLET.match(line) and is_attendance(line))]
        real = [line for line in keep if line.strip() and not is_nothing(line)]
        if real:
            keep = [line for line in keep if not (line.strip() and is_nothing(line))]
        elif body and not any(line.strip() for line in keep):
            keep = ["None.", ""]
        seen: set[str] = set()
        for line in keep:
            key = re.sub(r"\W+", " ", _plain(line).lower()).strip()
            if _BULLET.match(line) and not line.startswith((" ", "\t")) and key:
                if key in seen:
                    continue
                seen.add(key)
            out.append(line)

    for line in lines:
        if line.lstrip().startswith("#"):
            flush()
            section = []
            heading = line
            out.append(line)
        else:
            section.append(line)
    flush()
    return "\n".join(out)
