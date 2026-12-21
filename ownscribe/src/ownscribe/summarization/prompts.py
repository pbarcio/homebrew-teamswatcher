"""Prompt templates for meeting summarization."""

from __future__ import annotations

import re

_THINK_RE = re.compile(r"<think>[\s\S]*?</think>\s*", re.IGNORECASE)
_ORPHAN_THINK_CLOSE_RE = re.compile(r"^[\s\S]*?</think>\s*", re.IGNORECASE)


def clean_response(text: str) -> str:
    """Strip reasoning/thinking tags from LLM responses."""
    text = _THINK_RE.sub("", text).strip()
    if "</think>" in text.lower():
        text = _ORPHAN_THINK_CLOSE_RE.sub("", text).strip()
    return text

MEETING_SUMMARY_SYSTEM = (
    "You are a meeting notes assistant. You produce clear, structured summaries of meeting transcripts. "
    "A decision is a choice the people on the call made that changes what happens next; who was invited or "
    "attended, small talk and scheduling the next call are not decisions. An open question is one still "
    "unanswered when the call ended. Write \"None.\" only when a section has nothing else in it. Call people "
    "by name; for a label like \"Speaker 2\", say what was said without the label."
)

MEETING_SUMMARY_PROMPT = """Summarize the following meeting transcript into structured meeting notes.

Include these sections:
## Summary
A brief 2-3 sentence overview of what the meeting was about.

## Key Points
Bullet points of the main topics discussed and decisions made.

## Action Items
Bullet points of any tasks, assignments, or follow-ups mentioned. Include who is responsible if mentioned.

## Decisions
Bullet points of any explicit decisions that were made.

## Open Questions
Bullet points of questions raised but not answered, and choices left undecided. Write "None." if there are none.

---

Transcript:
{transcript}"""

# --- Templates for common kinds of meeting, picked from the meeting's title ---

ONE_ON_ONE_SUMMARY_PROMPT = """Summarize the following one-on-one meeting transcript into notes for both people.

Include these sections:
## Summary
Two or three sentences on what was covered.

## Updates
Bullet points of progress, wins and problems each person raised.

## Feedback and Support
Bullet points of any feedback given, concerns, or help asked for. Leave out anything personal that is \
not about work.

## Action Items
Bullet points of tasks, with who is responsible.

## Open Questions
Bullet points of things left to think about or decide. Write "None." if there are none.

---

Transcript:
{transcript}"""

STANDUP_SUMMARY_PROMPT = """Summarize the following stand-up meeting transcript.

Include these sections:
## Summary
One or two sentences.

## By Person
For each person who spoke, one bullet: what they did, what they will do next, and anything blocking them.

## Blockers
Bullet points of blockers and who can unblock them. Write "None." if there are none.

## Action Items
Bullet points of tasks, with who is responsible.

---

Transcript:
{transcript}"""

CLIENT_SUMMARY_PROMPT = """Summarize the following call with a client, customer or vendor.

Include these sections:
## Summary
Two or three sentences on the purpose and outcome of the call.

## Their Needs and Concerns
Bullet points of what they asked for, care about, or are worried about, in their words where possible.

## What We Committed To
Bullet points of promises made to them, with who and by when.

## Decisions
Bullet points of anything agreed.

## Open Questions
Bullet points of questions still to answer, on either side. Write "None." if there are none.

## Next Steps
Bullet points of follow-ups, with owners and dates.

---

Transcript:
{transcript}"""

PROJECT_SUMMARY_PROMPT = """Summarize the following project check-in transcript.

Include these sections:
## Summary
Two or three sentences on where the project stands.

## Status
Bullet points of progress since last time, and what is on track or behind.

## Risks and Blockers
Bullet points of risks, blockers and dependencies, with who owns each.

## Decisions
Bullet points of explicit decisions.

## Action Items
Bullet points of tasks, with who is responsible and by when.

## Open Questions
Bullet points of questions raised but not answered. Write "None." if there are none.

---

Transcript:
{transcript}"""

LECTURE_SUMMARY_SYSTEM = (
    "You are an academic note-taking assistant. "
    "You produce clear, structured notes from lecture and seminar transcripts."
)

LECTURE_SUMMARY_PROMPT = """Summarize the following lecture transcript into structured notes.

Include these sections:
## Summary
A brief 2-3 sentence overview of what the lecture covered.

## Key Concepts
Bullet points of the main concepts, terms, and definitions discussed. Include brief explanations.

## Key Takeaways
Bullet points of the most important insights and conclusions.

---

Transcript:
{transcript}"""

BRIEF_SUMMARY_SYSTEM = (
    "You are a concise summarization assistant. You produce short, scannable summaries."
)

BRIEF_SUMMARY_PROMPT = """Summarize the following transcript into 3-5 concise bullet points.
Return only the bullet points, no headers or additional structure.

Transcript:
{transcript}"""


# --- Map-reduce over a transcript too long for one context window ---
#
# The reduce step runs under whatever template produced the partial notes, so it
# must not assume any particular sections: a user template can define arbitrary
# ones. It asks the model to mirror the structure it is given instead.

REDUCE_SUMMARY_SYSTEM = (
    "You are given several partial sets of notes, each covering a consecutive part of "
    "the same long transcript. You consolidate them into one final set of notes that "
    "keeps the exact structure the partial notes already use."
)

REDUCE_SUMMARY_PROMPT = """The notes below were produced from consecutive parts of a single long transcript. \
Every part was summarized with the same instructions, so the parts already share their structure.

Merge them into one set of notes covering the whole transcript:
- Keep exactly the sections and headings that appear in the partial notes, in the same order. \
Do not add, rename, drop, or reorder sections.
- If the partial notes use no headings, return the merged notes in that same shape.
- Consecutive parts overlap, so fold duplicates and near-duplicates into a single entry.
- Keep every distinct fact, decision, task, and owner. Do not invent anything the partial notes do not state.
- Drop a "None." when any part has a real entry for that section, and drop a question a later part answers.
- Write the result as the final notes for the whole transcript, never as commentary about the parts.

{partials}

Return only the merged notes."""

PARTIAL_HEADER = "--- Notes from part {index} of {total} ---"


def format_partials(partials: list[str]) -> str:
    """Render per-chunk summaries as a labelled block for the reduce prompt."""
    total = len(partials)
    return "\n\n".join(
        f"{PARTIAL_HEADER.format(index=i, total=total)}\n{partial.strip()}"
        for i, partial in enumerate(partials, 1)
    )


MEMO_SUMMARY_SYSTEM = "You turn someone's spoken voice memos into clear, short notes. You only use what they said."

MEMO_SUMMARY_PROMPT = """Turn this voice memo into notes.

Include these sections, leaving out any with nothing in them:
## Summary
One or two sentences: what the memo is about.

## Key Points
Bullet points of the ideas, facts and thoughts, in the speaker's words where possible.

## To Do
Bullet points of things the speaker said they need to do, with any dates mentioned.

---

Transcript:
{transcript}"""

TEMPLATES: dict[str, dict[str, str]] = {
    "meeting": {"system": MEETING_SUMMARY_SYSTEM, "prompt": MEETING_SUMMARY_PROMPT},
    "one-on-one": {"system": MEETING_SUMMARY_SYSTEM, "prompt": ONE_ON_ONE_SUMMARY_PROMPT},
    "standup": {"system": MEETING_SUMMARY_SYSTEM, "prompt": STANDUP_SUMMARY_PROMPT},
    "client": {"system": MEETING_SUMMARY_SYSTEM, "prompt": CLIENT_SUMMARY_PROMPT},
    "project": {"system": MEETING_SUMMARY_SYSTEM, "prompt": PROJECT_SUMMARY_PROMPT},
    "lecture": {"system": LECTURE_SUMMARY_SYSTEM, "prompt": LECTURE_SUMMARY_PROMPT},
    "brief": {"system": BRIEF_SUMMARY_SYSTEM, "prompt": BRIEF_SUMMARY_PROMPT},
    "memo": {"system": MEMO_SUMMARY_SYSTEM, "prompt": MEMO_SUMMARY_PROMPT},
}


TITLE_SYSTEM = "You generate short meeting titles."

TITLE_PROMPT = (
    "Based on this meeting summary, generate a short title of 3-5 words. "
    "Return ONLY the title, nothing else. No quotes, no punctuation, no explanation."
    "\n\n{summary}"
)

SPEAKER_NAMES_SYSTEM = "You work out who is who in meeting transcripts. You never guess."

SPEAKER_NAMES_PROMPT = (
    "In this meeting transcript, these speakers are unnamed: {labels}. For each one, give their "
    "name only if the conversation makes it clear: they introduce themselves (\"this is Sarah\"), "
    "or someone answers them or hands over to them by name (\"thanks, Mike\", \"Priya, go ahead\") "
    "and the next line is theirs. Otherwise use null. A name said by a speaker is usually NOT their "
    "own name. Reply with JSON only, mapping each label to a first name (or full name) or null, "
    "for example {{\"Speaker 1\": \"Sarah\", \"Speaker 2\": null}}."
    "\n\n{transcript}"
)

TRANSCRIPT_TITLE_PROMPT = (
    "Here is the start of a meeting transcript. Write a short, specific title of 3-6 words "
    "that says what the meeting was about, like a calendar entry (for example "
    "\"Cutover plan for payroll\" or \"Vendor contract renewal\"). Avoid generic words like "
    "\"Meeting\", \"Call\", \"Discussion\" or \"Sync\" on their own. "
    "Return ONLY the title, nothing else. No quotes, no punctuation at the end, no explanation."
    "\n\n{transcript}"
)


def resolve_template(
    template_name: str, user_templates: dict | None = None,
) -> tuple[str, str]:
    """Resolve a template name to (system_prompt, user_prompt).

    Looks up user-defined templates first, then built-ins. Falls back to "meeting".
    A user template inherits missing fields from the built-in of the same name.
    """
    name = template_name or "meeting"
    user_templates = user_templates or {}
    builtin = TEMPLATES.get(name, TEMPLATES["meeting"])

    if name in user_templates:
        t = user_templates[name]
        return (
            t.system_prompt or builtin["system"],
            t.prompt or builtin["prompt"],
        )
    return builtin["system"], builtin["prompt"]


def list_templates() -> list[str]:
    """Return the names of all built-in templates."""
    return list(TEMPLATES.keys())


TEMPLATE_LABELS = {
    "meeting": "General meeting",
    "one-on-one": "One-on-one",
    "standup": "Stand-up",
    "client": "Client or vendor call",
    "project": "Project check-in",
    "lecture": "Lecture",
    "brief": "Brief bullets",
    "memo": "Voice memo",
}

# Picked from the meeting's title when no template is set. First match wins; a user
# template with a `match` pattern is tried before these.
AUTO_TEMPLATE_RULES: list[tuple[str, str]] = [
    (r"\b(1:1|1-1|1 on 1|one[- ]on[- ]one|catch[- ]?up with)\b", "one-on-one"),
    (r"\b(stand[- ]?up|daily scrum|daily sync|scrum)\b", "standup"),
    (r"\b(client|customer|vendor|supplier|partner|kick[- ]?off|demo|onboarding|renewal|sales)\b", "client"),
    (r"\b(check[- ]?in|status|cutover|go[- ]live|project|sprint|planning|review|retro|handoff|launch)\b",
     "project"),
]


def pick_template(title: str | None, configured: str = "", user_templates: dict | None = None) -> str:
    """The template to summarize a meeting with.

    A template set in the config (other than "auto") always wins. Otherwise a user template
    whose `match` pattern fits the title, then the built-in rules, then "meeting".
    """
    if configured and configured != "auto":
        return configured
    text = (title or "").strip()
    if text:
        for name, t in (user_templates or {}).items():
            pattern = getattr(t, "match", "") or ""
            try:
                if pattern and re.search(pattern, text, re.IGNORECASE):
                    return name
            except re.error:
                continue
        for pattern, name in AUTO_TEMPLATE_RULES:
            if re.search(pattern, text, re.IGNORECASE):
                return name
    return "meeting"


def template_choices(user_templates: dict | None = None) -> list[dict[str, str]]:
    """Templates to offer in a menu: [{"name", "label"}], meeting kinds first."""
    names = ["meeting", "one-on-one", "standup", "client", "project", "brief", "lecture"]
    names += [n for n in (user_templates or {}) if n not in names]
    return [{"name": n, "label": TEMPLATE_LABELS.get(n, n.replace("-", " ").capitalize())} for n in names]


FOLLOWUP_SYSTEM = (
    "You write short, clear follow-up emails after work meetings, in the voice of {me}. "
    "You only state what the notes say. You never invent dates, owners or promises."
)

FOLLOWUP_PROMPT = """Write the follow-up email {me} sends to the other people after this meeting.

Meeting: {title}
People: {people}

Rules:
- First line: "Subject: " and a short, specific subject.
- Then a blank line and the email. Start with a one-line greeting and thanks, by first name if known.
- Cover, as short bullet lists under bold labels: **Decided**, **Next steps** (each with who and \
by when, if known), and **Still open** (only if anything is). Leave out a label with nothing under it.
- End with a short closing line, then "Thanks," on its own line. No signature name.
- Plain text with **bold** labels only. No other markdown.
{style}
Meeting notes:
{notes}"""

FOLLOWUP_DETAILED_SYSTEM = (
    "You write thorough, well-organised follow-up emails after work meetings, in the voice of {me}, "
    "for people who need the full picture, including anyone who missed the meeting. "
    "You write in the first person as {me} (\"I\", \"my\"), never naming {me} in the third person. "
    "You only state what the notes and transcript say. You never invent dates, owners, numbers or promises. "
    "The email will be forwarded, so it covers only the work of this meeting: no small talk, games, hobbies, "
    "jokes, personal remarks about anyone (age, retirement, personality), and no stories about other clients."
)

FOLLOWUP_DETAILED_PROMPT = """Write a detailed follow-up email {me} sends to the other people after this meeting.

Meeting: {title}
People: {people}

Rules:
- First line: "Subject: " and a specific subject that names the main topics.
- Then a blank line and the email. Start with a greeting by first name if known, thanks, and two or three \
sentences on what the meeting covered and why.
- Then these sections, each under a bold label, leaving out any with nothing for it:
  **Discussion**: one short paragraph or a few bullets per topic discussed, in the order they came up. \
Include the specifics: systems, names, numbers, dates, options considered, concerns raised and who raised them.
  **Decisions**: each decision, with the reason behind it when it was given.
  **Action items**: each one as "- Name: task, by when" ("- Owner TBD: …" when no one took it). Your own \
items say "Me:".
  **Open questions and risks**: what's unresolved, who is looking into it, and what it blocks.
  **Next steps**: the next meeting or checkpoint, if one was mentioned.
- Leave out small talk, jokes, personal remarks about anyone, other clients' business and anything that \
would embarrass someone if the email were forwarded. Only work that concerns the people on this meeting.
- Close with a line inviting corrections or additions, then "Thanks," on its own line. No signature name.
- Plain text with **bold** labels and "- " bullets only. No other markdown, no tables.
- Aim for 350 to 700 words; longer meetings can go longer. Don't pad: every line should carry information.
{style}
Meeting notes and transcript:
{notes}

Now write the email. Remember: first person as {me}; only this project's work; leave out small talk, games, \
personal remarks and other clients' stories even though they're in the notes."""

FOLLOWUP_STYLES = {
    "": "- Keep it under 150 words.",
    "detailed": "",
    "shorter": "- Make it as short as possible: under 70 words, one line per item.",
    "formal": "- Use a formal, polished tone suitable for a client or senior leader. Under 180 words.",
    "friendly": "- Use a warm, friendly tone. Under 150 words.",
}


CHAPTERS_SYSTEM = (
    "You split work meeting transcripts into chapters: the stretches where one topic was discussed. "
    "You only use what the transcript says."
)

CHAPTERS_PROMPT = """Split this meeting into chapters, in order.

Rules:
- One chapter per topic, usually 3 to 10 for an hour. A short call can have just 1 or 2.
- "start": the [m:ss] time of the line where the topic begins, copied from the transcript.
- "title": 2 to 6 words naming the topic, like "Q3 budget" or "Launch date slip". No numbering.
- "gist": one short sentence on what was said or decided. Use people's names, never labels like "Speaker 2": \
say what was said without them.
- The first chapter starts at the first line.

Transcript:
{transcript}"""


# --- Search prompts ---

SEARCH_FIND_SYSTEM = (
    "You are a meeting search assistant. Given meeting summaries and a question, "
    "identify which meetings are relevant to answering the question. "
    "You MUST choose only from the provided meeting IDs. "
    "Return at most 5 meetings per request. When in doubt, include the meeting "
    "— it is better to include a marginally relevant meeting than to miss one. "
    'Return a JSON object: {"relevant": ["id1", "id2"]}. '
    'If none are relevant, return {"relevant": []}.'
)

SEARCH_FIND_PROMPT = """Question: {question}

Meetings:
{summaries}

Return ONLY valid JSON: {{"relevant": ["meeting-id-1", "meeting-id-2"]}}"""

SEARCH_ANSWER_SYSTEM = (
    "You are a meeting assistant. Answer the user's question based on the "
    "meeting transcripts provided. Each transcript is prefixed with a header "
    "like '## [folder-name] Date Time — Title'.\n"
    "\n"
    "Always use this exact format:\n"
    "\n"
    "1. Start with a 1-2 sentence summary answering the question.\n"
    "2. Then list supporting quotes grouped by meeting:\n"
    "\n"
    "**Meeting display name**\n"
    "- **SPEAKER** [timestamp]: \"Verbatim quote from the transcript.\"\n"
    "\n"
    "Example:\n"
    "\n"
    "The deadline was set for March 15th.\n"
    "\n"
    "**2026-02-13 15:01 — Quarterly Planning**\n"
    "- **SPEAKER_03** [00:13]: \"So the deadline for Q1 deliverables is March 15th.\"\n"
    "- **SPEAKER_01** [00:21]: \"They will hear from us by Friday.\"\n"
    "\n"
    "Rules:\n"
    "- Use the meeting display name from the transcript header (after the folder name in brackets).\n"
    "- Copy quotes verbatim from the transcript. Do not paraphrase.\n"
    "- If the answer is not found in the transcripts, say so.\n"
    "- Keep the answer concise."
)

SEARCH_ANSWER_PROMPT = """Question: {question}

{transcripts}

Answer using the format from your instructions (summary, then quoted evidence grouped by meeting)."""


TRANSLATE_SYSTEM = (
    "You translate lines of a work meeting transcript into {target}. Translate each line on its own, "
    "keeping names, numbers, product and company names as they are. Write natural, plain {target}; "
    "don't add, explain or summarize. A line already in {target} is copied unchanged."
)

TRANSLATE_PROMPT = """Translate these {count} numbered lines into {target}.
Reply with JSON: {{"translations": [...]}} holding exactly {count} strings, in the same order.

{lines}"""

ACTIONS_SYSTEM = (
    "You pull action items out of work meeting transcripts for {me}. An action item is a concrete "
    "task someone agreed to do, was asked to do, or volunteered for. Not decisions, opinions, or "
    "things already done. In the transcript, \"{me}\" is the person you work for."
)

ACTIONS_PROMPT = """The meeting was on {date}. Each line starts with [m:ss], the time into the recording.

List the action items as JSON: {{"items": [{{"task": ..., "owner": ..., "due": ..., "due_date": ..., "at": ...}}]}}
- task: a short imperative sentence ("Send the updated runbook to the vendor").
- owner: who will do it, with the name or label used in the transcript; null if unclear.
- due: the deadline as said ("Thursday", "end of month"); null if none.
- due_date: that deadline as YYYY-MM-DD, worked out from the meeting date; null if none or unsure.
- at: the [m:ss] time where it was agreed.
Only include items you are confident about. An empty list is fine.

Transcript:
{transcript}"""
