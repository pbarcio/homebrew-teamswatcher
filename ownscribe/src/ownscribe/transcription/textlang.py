"""Which language a transcribed line is in, from its words.

Whisper's language detection works on audio stretches, and a stretch can hold more than
one language (people switch without pausing). Whisper also often writes the words in the
language actually spoken even when told another one. So after transcribing, each line's
text is checked for clearly English, Spanish, Portuguese, French or German function words,
which tells the translation step which lines need translating.
"""

from __future__ import annotations

import re

_WORDS = {
    "en": """the and is are was were to of that it you we they this have has had for with what can will
        be not but just so about there here would could should our your my their them he she do does
        did going think know yeah okay right well""",
    "es": """el la los las que de del y en un una es por para con se su sus lo le les al como más pero
        muy está están son hay este esta eso esto porque también cuando donde yo tú nosotros vamos
        tenemos puede bueno sí ahora entonces hacer creo""",
    "pt": """o os as que de do da dos das e em um uma é por para com se não mais mas muito está são
        tem isso isto porque também quando onde eu você nós vamos temos pode então fazer acho""",
    "fr": """le la les des que de du et en un une est pour avec se ne pas plus mais très sont il elle
        nous vous ils ce cette c'est parce aussi quand où je tu faire oui alors""",
    "de": """der die das und ist sind zu von mit den dem ein eine nicht auch aber sehr wir ich sie es
        für auf wie was wenn dann noch schon haben hat kann ja nein also""",
}
_SETS = {code: frozenset(words.split()) for code, words in _WORDS.items()}
_MARKS = {"es": "ñ¿¡", "pt": "ãõç", "fr": "œàèùâêîôûç", "de": "äöüß"}
_WORD_RE = re.compile(r"[a-záéíóúñüãõçàèùâêîôûäöœß']+")


def guess_language(text: str, allowed: list[str] | None = None) -> str | None:
    """The language *text* is clearly in, or None when it's too short or unclear."""
    words = _WORD_RE.findall(text.lower())
    if len(words) < 3:
        return None
    codes = [c for c in (allowed or list(_SETS)) if c in _SETS] or list(_SETS)
    scores = {}
    for code in codes:
        score = sum(1 for w in words if w in _SETS[code])
        score += 2 * sum(text.lower().count(ch) for ch in _MARKS.get(code, ""))
        scores[code] = score
    ranked = sorted(scores.items(), key=lambda kv: kv[1], reverse=True)
    best, top = ranked[0]
    second = ranked[1][1] if len(ranked) > 1 else 0
    if top >= 2 and top >= 2 * second and top / len(words) >= 0.15:
        return best
    return None


def tag_languages(segments, translate_to: str = "en") -> int:
    """Sets each segment's language from its text where the text is clear. Returns how many
    segments end up in a language other than *translate_to*."""
    other = 0
    for seg in segments:
        guess = guess_language(seg.text)
        if guess:
            seg.language = guess
        if seg.language and translate_to and seg.language != translate_to:
            other += 1
    return other
