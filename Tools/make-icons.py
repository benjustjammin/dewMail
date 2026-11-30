#!/usr/bin/env python3
"""Writes Dew Mail's app icon SVGs (Tools/AppIcon*.svg): an envelope sealed with the Dew drop, in four styles that
match Dew's icons. Render each with Tools/render-icon.swift."""
import colorsys, math, os

HERE = os.path.dirname(os.path.abspath(__file__))
DROP = "M512 232 C 556 302, 664 386, 664 482 A 152 152 0 0 1 512 634 A 152 152 0 0 1 360 482 C 360 386, 468 302, 512 232 Z"
# The drop sits on the point of the envelope's flap, like a seal.
SEAL = "translate(512 556) scale(.62) translate(-512 -470)"

def halo_wedges(cx=512, cy=556, r=700, n=360):
    out = []
    for i in range(n):
        a0, a1 = math.radians(i - 90), math.radians(i + 1.6 - 90)
        h = (0.03 + i / n) % 1
        rr, gg, bb = colorsys.hsv_to_rgb(h, .74, 1)
        out.append(f'<path d="M{cx} {cy} L{cx + r*math.cos(a0):.1f} {cy + r*math.sin(a0):.1f} '
                   f'L{cx + r*math.cos(a1):.1f} {cy + r*math.sin(a1):.1f}Z" fill="#{int(rr*255):02x}{int(gg*255):02x}{int(bb*255):02x}"/>')
    return "\n".join(out)

def icon(name, tile, envelope, flap, drop, halo=False, shadow=".22", edge="#0b1b3a"):
    halo_svg = ""
    if halo:
        halo_svg = f'''<g mask="url(#ringmask)" filter="url(#soft)">{halo_wedges()}</g>'''
    svg = f'''<!-- Dew Mail app icon "{name}": an envelope sealed with the Dew drop. Made by Tools/make-icons.py; rendered by Tools/render-icon.swift.
     Elements with class="mac-only" are dropped for iOS, which masks the corners itself. -->
<svg viewBox="0 0 1024 1024" width="1024" height="1024" xmlns="http://www.w3.org/2000/svg">
  <defs>
    <linearGradient id="paper" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{tile[0]}"/><stop offset="1" stop-color="{tile[1]}"/></linearGradient>
    <linearGradient id="env" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{envelope[0]}"/><stop offset="1" stop-color="{envelope[1]}"/></linearGradient>
    <linearGradient id="water" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{drop[0]}"/><stop offset="1" stop-color="{drop[1]}"/></linearGradient>
    <filter id="tile-shadow" x="-20%" y="-20%" width="140%" height="140%"><feDropShadow dx="0" dy="12" stdDeviation="14" flood-color="#0b1b3a" flood-opacity="{shadow}"/></filter>
    <filter id="lift" x="-20%" y="-20%" width="140%" height="140%"><feDropShadow dx="0" dy="10" stdDeviation="16" flood-color="#0b1b3a" flood-opacity=".14"/></filter>
    <filter id="soft" x="-10%" y="-10%" width="120%" height="120%"><feGaussianBlur stdDeviation="2"/></filter>
    <clipPath id="tile"><rect id="tile-rect" x="100" y="100" width="824" height="824" rx="185"/></clipPath>
    <path id="drop" d="{DROP}"/>
    <mask id="ringmask"><use href="#drop" transform="{SEAL}" fill="none" stroke="#fff" stroke-width="160" stroke-linejoin="round"/></mask>
  </defs>
  <rect class="mac-only" x="100" y="100" width="824" height="824" rx="185" fill="{tile[0]}" filter="url(#tile-shadow)"/>
  <g clip-path="url(#tile)">
    <rect x="100" y="100" width="824" height="824" fill="url(#paper)"/>
    <!-- the envelope -->
    <rect x="206" y="312" width="612" height="432" rx="64" fill="url(#env)" filter="url(#lift)"/>
    <path d="M244 354 L512 566 L780 354" fill="none" stroke="{flap}" stroke-width="22" stroke-linecap="round" stroke-linejoin="round"/>
    {halo_svg}
    <!-- the drop as its seal, with one small highlight -->
    <use href="#drop" transform="{SEAL}" fill="{'#fff' if halo and tile[0] in ('#ffffff',) else 'url(#water)'}"/>
    <ellipse cx="452" cy="468" rx="22" ry="44" transform="{SEAL} rotate(-24 452 468)" fill="#fff" fill-opacity="{'0' if halo else '.5'}"/>
  </g>
  <rect class="mac-only" x="101" y="101" width="822" height="822" rx="184" fill="none" stroke="{edge}" stroke-opacity=".08" stroke-width="2"/>
</svg>
'''
    with open(os.path.join(HERE, f"AppIcon{'' if name == 'Classic' else '-' + name}.svg"), "w") as f:
        f.write(svg)

icon("Classic", tile=("#ffffff", "#f2f5fa"), envelope=("#f4f7fc", "#e3eaf5"), flap="#cdd8ea", drop=("#62a8ff", "#2d5fea"))
icon("Ink", tile=("#2a2b30", "#121316"), envelope=("#3a3c43", "#2a2b31"), flap="#55585f", drop=("#62a8ff", "#2d5fea"), shadow=".35", edge="#000")
icon("HaloLight", tile=("#ffffff", "#ffffff"), envelope=("#f6f6f8", "#ececf0"), flap="#d9d9df", drop=("#ffffff", "#ffffff"), halo=True, shadow=".18", edge="#000")
icon("HaloDark", tile=("#1b1b1e", "#0c0c0e"), envelope=("#2c2c31", "#222226"), flap="#45454c", drop=("#111113", "#111113"), halo=True, shadow=".35", edge="#000")
print("wrote 4 SVGs")
