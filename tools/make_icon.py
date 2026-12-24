"""Draw the app icon: one bubble speaks, the other is the notes.

python3 tools/make_icon.py   writes AppIcon.png, and AppIcon-small.png with less detail for 16 and 32 points.
Needs rsvg-convert (brew install librsvg).
"""
import subprocess
from pathlib import Path

WHITE, PURPLE, CORAL = "#FFFFFF", "#5650CE", "#FF7A66"
CREAM = ("#FFF8EE", "#FCE9D2")
ROOT = Path(__file__).resolve().parent.parent

# The speaking bubble, around the middle of the tile. The notes bubble is its mirror image, lower down.
BUBBLE = ("M-194 -292 H4 A106 106 0 0 1 110 -186 V-122 A106 106 0 0 1 4 -16 H-104 L-208 58 Q-230 74 -230 46 V-22 "
          "A106 106 0 0 1 -300 -122 V-186 A106 106 0 0 1 -194 -292Z")
MIRROR = 'transform="translate(0 232) scale(-1 1)"'


def pill(x, y, w, h):
    return f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{min(w, h) / 2}" fill="{WHITE}"/>'


def svg(small):
    gap = 52 if small else 30
    if small:
        wave = [(-190, 84), (-100, 150), (-10, 84)]
        thick, middle = 46, -184
        lines = [pill(-36, 16, 262, 48), pill(-36, 100, 170, 48)]
    else:
        wave = [(-207, 56), (-151, 112), (-95, 160), (-39, 104), (17, 50)]
        thick, middle = 30, -182
        lines = [pill(-46, 6, 282, 32), pill(-46, 66, 282, 32), pill(-46, 126, 176, 32)]
    bars = [pill(x - thick / 2, middle - h / 2, thick, h) for x, h in wave]
    tile = 'x="100" y="100" width="824" height="824" rx="186"'
    return f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">
<defs>
<linearGradient id="tile" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{CREAM[0]}"/><stop offset="1" stop-color="{CREAM[1]}"/></linearGradient>
<filter id="soft" x="-20%" y="-20%" width="140%" height="140%"><feGaussianBlur stdDeviation="14"/></filter>
<mask id="gap" maskUnits="userSpaceOnUse" x="-512" y="-512" width="1024" height="1024">
<rect x="-512" y="-512" width="1024" height="1024" fill="#fff"/>
<path d="{BUBBLE}" {MIRROR} fill="#000" stroke="#000" stroke-width="{gap * 2}" stroke-linejoin="round"/></mask>
</defs>
<rect {tile} transform="translate(0 12)" fill="#000" fill-opacity=".28" filter="url(#soft)"/>
<rect {tile} fill="url(#tile)"/>
<g transform="translate(512 512)">
<g mask="url(#gap)"><path d="{BUBBLE}" fill="{PURPLE}"/></g>
<path d="{BUBBLE}" {MIRROR} fill="{CORAL}"/>
{"".join(bars + lines)}
</g>
</svg>'''


for name, small in (("AppIcon.png", False), ("AppIcon-small.png", True)):
    subprocess.run(["rsvg-convert", "-w", "1024", "-h", "1024", "-o", str(ROOT / name)],
                   input=svg(small).encode(), check=True)
    print("saved", name)
