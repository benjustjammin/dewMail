#!/usr/bin/env python3
"""Writes Dew Mail's app icon SVGs (Tools/AppIcon*.svg): two of the inbox's cards on the app's warm page, the front
one unread, marked with a small Dew drop where the unread dot would be. Four styles, matching Dew's icon choices.
Render each with Tools/render-icon.swift (see Tools/README or the commit that added this)."""
import colorsys, math, os

HERE = os.path.dirname(os.path.abspath(__file__))
DROP = "M512 232 C 556 302, 664 386, 664 482 A 152 152 0 0 1 512 634 A 152 152 0 0 1 360 482 C 360 386, 468 302, 512 232 Z"
# The drop where the unread dot sits: the drop's middle (512, 470) moved to the dot, scaled down.
DX, DY, SCALE = 318, 560, .25
SPOT = f"translate({DX} {DY}) scale({SCALE}) translate(-512 -470)"

def halo_fill():
    """A rainbow sweep for the drop's outline, swept from a point outside it (below and to the left), so the colours run
    across the drop in smooth bands with no pinched centre. The whole spectrum is spread over just the angle the
    drop covers as seen from that point."""
    cx, cy = DX - 150, DY + 120
    # Points around the drop's outline (its tip, sides and bottom), placed by SPOT.
    outline = [(512, 232), (560, 300), (464, 300), (630, 400), (394, 400), (664, 482), (360, 482),
               (620, 590), (404, 590), (512, 634)]
    points = [(DX + (x - 512) * SCALE, DY + (y - 470) * SCALE) for x, y in outline]
    angles = [math.atan2(y - cy, x - cx) for x, y in points]
    a_min, a_max = min(angles), max(angles)
    n, r, out = 90, 600, []
    for i in range(n):
        a0 = a_min + (a_max - a_min) * i / n
        a1 = a_min + (a_max - a_min) * (i + 1.5) / n
        rr, gg, bb = colorsys.hsv_to_rgb(0.0 + 0.80 * i / (n - 1), .72, 1)   # red → orange → … → violet
        out.append(f'<path d="M{cx} {cy} L{cx + r*math.cos(a0):.1f} {cy + r*math.sin(a0):.1f} L{cx + r*math.cos(a1):.1f} '
                   f'{cy + r*math.sin(a1):.1f}Z" fill="#{int(rr*255):02x}{int(gg*255):02x}{int(bb*255):02x}"/>')
    return "\n".join(out)

def icon(name, tile, back, front, title, line, drop, halo=False, shadow=".22", card_shadow=".12"):
    if halo:
        # The drop drawn as a thick rainbow outline (the card shows through the middle).
        mark = f'''<g mask="url(#ring)"><g filter="url(#soft)">{halo_fill()}</g></g>'''
    else:
        mark = f'''<use href="#drop" transform="{SPOT}" fill="url(#water)"/>
    <ellipse cx="452" cy="468" rx="24" ry="48" transform="{SPOT} rotate(-24 452 468)" fill="#fff" fill-opacity=".55"/>'''
    svg = f'''<!-- Dew Mail app icon "{name}". Made by Tools/make-icons.py; rendered by Tools/render-icon.swift.
     Elements with class="mac-only" are dropped for iOS, which masks the corners itself. -->
<svg viewBox="0 0 1024 1024" width="1024" height="1024" xmlns="http://www.w3.org/2000/svg">
  <defs>
    <linearGradient id="paper" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{tile[0]}"/><stop offset="1" stop-color="{tile[1]}"/></linearGradient>
    <linearGradient id="water" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{drop[0]}"/><stop offset="1" stop-color="{drop[1]}"/></linearGradient>
    <filter id="tile-shadow" x="-20%" y="-20%" width="140%" height="140%"><feDropShadow dx="0" dy="12" stdDeviation="14" flood-color="#1a1408" flood-opacity="{shadow}"/></filter>
    <filter id="card" x="-20%" y="-30%" width="140%" height="160%"><feDropShadow dx="0" dy="10" stdDeviation="16" flood-color="#2a1e0a" flood-opacity="{card_shadow}"/></filter>
    <filter id="soft" x="-10%" y="-10%" width="120%" height="120%"><feGaussianBlur stdDeviation="1.5"/></filter>
    <clipPath id="tile"><rect id="tile-rect" x="100" y="100" width="824" height="824" rx="185"/></clipPath>
    <path id="drop" d="{DROP}"/>
    <!-- the ring: the drop's own outline, hollowed by a smaller drop, so the shape and its point stay exact -->
    <mask id="ring"><use href="#drop" transform="{SPOT}" fill="#fff"/>
      <use href="#drop" transform="{SPOT} translate(512 500) scale(.5) translate(-512 -500)" fill="#000"/></mask>
  </defs>
  <rect class="mac-only" x="100" y="100" width="824" height="824" rx="185" fill="{tile[0]}" filter="url(#tile-shadow)"/>
  <g clip-path="url(#tile)">
    <rect x="100" y="100" width="824" height="824" fill="url(#paper)"/>
    <!-- the card behind, tilted -->
    <rect x="262" y="300" width="500" height="250" rx="54" fill="{back}" filter="url(#card)" transform="rotate(-6 512 425)"/>
    <!-- the front card: unread (the drop), a subject and a line of the email -->
    <rect x="232" y="410" width="560" height="300" rx="60" fill="{front}" filter="url(#card)"/>
    {mark}
    <rect x="404" y="528" width="290" height="40" rx="20" fill="{title}"/>
    <rect x="404" y="600" width="210" height="30" rx="15" fill="{line}"/>
  </g>
  <rect class="mac-only" x="101" y="101" width="822" height="822" rx="184" fill="none" stroke="#000" stroke-opacity=".07" stroke-width="2"/>
</svg>
'''
    with open(os.path.join(HERE, f"AppIcon{'' if name == 'Classic' else '-' + name}.svg"), "w") as f:
        f.write(svg)

BLUE = ("#62a8ff", "#2d5fea")
icon("Classic", tile=("#f8f6f2", "#eeeae3"), back="#fdfcfa", front="#ffffff", title="#1c1c1e", line="#d9d4cb", drop=BLUE)
icon("Ink", tile=("#2a2a2d", "#141416"), back="#2f2f33", front="#3a3a3f", title="#f2f0ec", line="#5d5c60", drop=BLUE,
     shadow=".35", card_shadow=".35")
# The halo styles are Classic and Ink with a rainbow drop.
icon("HaloLight", tile=("#f8f6f2", "#eeeae3"), back="#fdfcfa", front="#ffffff", title="#1c1c1e", line="#d9d4cb", drop=BLUE, halo=True)
icon("HaloDark", tile=("#2a2a2d", "#141416"), back="#2f2f33", front="#3a3a3f", title="#f2f0ec", line="#5d5c60", drop=BLUE, halo=True,
     shadow=".35", card_shadow=".35")
print("wrote 4 SVGs")
