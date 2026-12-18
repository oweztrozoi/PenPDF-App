#!/usr/bin/env python3
"""Writes the icon in its colours as SVG (1024 x 1024, full square: iOS rounds the corners itself).

The picture: a pyramid in a quiet, dark room. On its top sits the AI, the only thing with colour; its light falls
on the crowd of dots at the pyramid's foot. Only the accent changes between the variants."""
import math

# name: (accent light, accent, accent dark)
VARIANTS = {
    "abend":   ("#FFC56B", "#FF7A4D", "#E0406E"),
    "blau":    ("#8CCBFF", "#3D8BFF", "#2A55D9"),
    "tuerkis": ("#9AF5E6", "#22C9C0", "#0E8FA3"),
    "gruen":   ("#B4F58A", "#3FCB63", "#1B9A55"),
    "gelb":    ("#FFF0A0", "#FFCC33", "#F29A1F"),
    "orange":  ("#FFD08A", "#FF9330", "#E8601C"),
    "rot":     ("#FFA08F", "#F8424F", "#C01F45"),
    "pink":    ("#FFB3E4", "#F552B8", "#B82C9C"),
    "violett": ("#D2BEFF", "#8E66F5", "#5B38C4"),
    "graphit": ("#FFFFFF", "#DCDFE6", "#A9AEBB"),
}

def sparkle(cx, cy, r, w=0.3):
    k = r * w
    return (f"M{cx},{cy-r} C{cx+k*0.5},{cy-k} {cx+k},{cy-k*0.5} {cx+r},{cy} "
            f"C{cx+k},{cy+k*0.5} {cx+k*0.5},{cy+k} {cx},{cy+r} "
            f"C{cx-k*0.5},{cy+k} {cx-k},{cy+k*0.5} {cx-r},{cy} "
            f"C{cx-k},{cy-k*0.5} {cx-k*0.5},{cy-k} {cx},{cy-r} Z")


def student(x, y, r, body, cap, accent):
    """Seen from the front row's back: shoulders, a head, a mortarboard with its tassel."""
    cy = y - r * 0.92
    return (f'<rect x="{x - 1.75 * r:.1f}" y="{y + 1.05 * r:.1f}" width="{3.5 * r:.1f}" height="{6 * r:.1f}" rx="{1.35 * r:.1f}" stroke="#0C0D11" stroke-opacity="0.55" stroke-width="{r * 0.16:.1f}" fill="{body}"/>'
            f'<circle cx="{x:.1f}" cy="{y:.1f}" r="{r}" fill="{body}"/>'
            f'<path d="M{x - 1.55 * r:.1f},{cy:.1f} L{x:.1f},{cy - 0.6 * r:.1f} L{x + 1.55 * r:.1f},{cy:.1f} L{x:.1f},{cy + 0.6 * r:.1f} Z" fill="{cap}"/>'
            f'<path d="M{x - 1.55 * r:.1f},{cy:.1f} L{x:.1f},{cy - 0.6 * r:.1f} L{x + 1.55 * r:.1f},{cy:.1f}" fill="none" stroke="#FFFFFF" stroke-opacity="0.5" stroke-width="{r * 0.09:.1f}"/>'
            f'<path d="M{x:.1f},{cy:.1f} L{x + 1.25 * r:.1f},{cy + 0.12 * r:.1f} V{cy + 0.95 * r:.1f}" fill="none" stroke="{accent}" stroke-width="{r * 0.14:.1f}" stroke-linecap="round" stroke-linejoin="round"/>')


PHI = (1 + 5 ** 0.5) / 2

# The layouts tried: the triangle (apex, base, half width), the eye (centre, half width, bulge, spark), the sheet
# (centre, width, tilt). "golden" ones take their measures from the golden ratio.
LAYOUTS = {
    "a": dict(apex=84, base=440, half=238, eye=326, eye_half=142, bulge=136, spark=64, sheet=(512, 730, 332, -6)),
    # larger: the pyramid takes most of the picture, the sheet lies before its foot
    "b": dict(apex=66, base=560, half=330, eye=392, eye_half=196, bulge=186, spark=86, sheet=(512, 790, 270, -6)),
    # as b, the sheet overlapping the pyramid's foot: in the middle, and larger at the right corner
    "b1": dict(apex=66, base=600, half=356, eye=380, eye_half=204, bulge=194, spark=90, sheet=(512, 760, 300, -6)),
    "b2": dict(apex=70, base=640, half=380, eye=396, eye_half=214, bulge=204, spark=94, sheet=(650, 760, 330, 8)),
    # over your shoulder: the pyramid rises behind the sheet, and its eye looks over the sheet's edge
    "e": dict(apex=56, base=820, half=510, eye=356, eye_half=198, bulge=190, spark=90, sheet=(540, 846, 480, -5)),
    "e2": dict(apex=56, base=760, half=470, eye=340, eye_half=186, bulge=178, spark=84, sheet=(512, 880, 560, -4)),
    # golden section: the band from 96 to 928 is cut at 1/phi (pyramid above, sheet below); the eye sits at 1/phi of
    # the pyramid's height and is 1/phi of its base wide; the sheet is 1/phi of the eye wide
    "c": dict(apex=96, base=96 + 832 / PHI, half=832 / PHI * 0.66, eye=96 + 832 / PHI / PHI * 1.06,
              eye_half=832 / PHI * 0.66 / PHI * 0.62, bulge=150, spark=70, sheet=(512, 812, 832 / PHI * 0.66 * 2 / PHI / PHI, -6)),
    # golden section, huge: the eye's centre lies at 1/phi^2 of the icon's height, the pyramid's foot at 1 - 1/phi^4,
    # the sheet's width is the pyramid's base divided by phi^2
    "d": dict(apex=44, base=1024 * (1 - PHI ** -4), half=404, eye=1024 / PHI / PHI * 1.14, eye_half=232, bulge=214,
              spark=100, sheet=(512, 842, 808 / PHI / PHI * 0.82, -6)),
}
LAYOUT = "b2"


def svg(name, layout=None):
    light, accent, dark = VARIANTS[name]
    L = LAYOUTS[layout or LAYOUT]
    apex, base, half, ey, eh, bulge, spark = (L[k] for k in ("apex", "base", "half", "eye", "eye_half", "bulge", "spark"))
    ex = 512
    px, py, pw, tilt = L["sheet"]
    k = pw / 332
    squiggle = "M372,812 C400,728 444,716 458,778 C472,840 516,846 538,770 C556,708 596,700 618,756 C632,792 660,800 684,772"
    g = 1.2      # the glow is the triangle, a little larger and blurred
    gy = (apex + 2 * base) / 3
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
<defs>
  <radialGradient id="room" cx="0.5" cy="0.36" r="0.8">
    <stop offset="0" stop-color="#30333D"/><stop offset="0.55" stop-color="#1B1D24"/><stop offset="1" stop-color="#0C0D11"/>
  </radialGradient>
  <radialGradient id="glow" cx="0.5" cy="0.5" r="0.5">
    <stop offset="0" stop-color="{accent}" stop-opacity="0.60"/><stop offset="0.35" stop-color="{accent}" stop-opacity="0.20"/>
    <stop offset="1" stop-color="{accent}" stop-opacity="0"/>
  </radialGradient>
  <linearGradient id="beam" x1="0.5" y1="0" x2="0.5" y2="1">
    <stop offset="0" stop-color="{accent}" stop-opacity="0.42"/><stop offset="1" stop-color="{accent}" stop-opacity="0"/>
  </linearGradient>
  <radialGradient id="pool" cx="0.5" cy="0.5" r="0.5">
    <stop offset="0" stop-color="{accent}" stop-opacity="0.42"/><stop offset="1" stop-color="{accent}" stop-opacity="0"/>
  </radialGradient>
  <linearGradient id="capL" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#FFFFFF"/><stop offset="1" stop-color="{light}"/></linearGradient>
  <linearGradient id="capR" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{light}"/><stop offset="1" stop-color="{accent}"/></linearGradient>
  <linearGradient id="faceL" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#6B7080"/><stop offset="1" stop-color="#3E424E"/></linearGradient>
  <linearGradient id="faceR" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#474B58"/><stop offset="1" stop-color="#262932"/></linearGradient>
  <linearGradient id="lit" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="{accent}" stop-opacity="0.55"/><stop offset="0.5" stop-color="{accent}" stop-opacity="0"/></linearGradient>
  <linearGradient id="paper" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#FFFFFF"/><stop offset="1" stop-color="#C9CCD6"/></linearGradient>
  <linearGradient id="head" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#FFFFFF"/><stop offset="1" stop-color="#B9BDC9"/></linearGradient>
  <linearGradient id="bevel" x1="0.5" y1="0" x2="0.5" y2="1">
    <stop offset="0" stop-color="#FFFFFF" stop-opacity="0.34"/><stop offset="0.22" stop-color="#FFFFFF" stop-opacity="0"/>
    <stop offset="0.78" stop-color="#000000" stop-opacity="0"/><stop offset="1" stop-color="#000000" stop-opacity="0.55"/>
  </linearGradient>
  <clipPath id="canvas"><rect width="1024" height="1024"/></clipPath>
  <filter id="soft" filterUnits="userSpaceOnUse" x="-200" y="-200" width="1424" height="1424"><feGaussianBlur stdDeviation="26"/></filter>
  <filter id="softer" filterUnits="userSpaceOnUse" x="-200" y="-200" width="1424" height="1424"><feGaussianBlur stdDeviation="46"/></filter>
  <filter id="rimblur" filterUnits="userSpaceOnUse" x="-200" y="-200" width="1424" height="1424"><feGaussianBlur stdDeviation="12"/></filter>
</defs>
<g clip-path="url(#canvas)">
<rect width="1024" height="1024" fill="url(#room)"/>
<!-- the light of the all-knowing: a glow around it and a soft cone that falls on the sheet -->
<circle cx="{ex}" cy="{ey - 20}" r="{min(half * 2.35, 580):.0f}" fill="url(#glow)" opacity="{min(1, 238 / half + 0.25):.2f}"/>
<path d="M512,{gy + (apex - gy) * g:.1f} L{512 + half * g:.1f},{gy + (base - gy) * g:.1f} L{512 - half * g:.1f},{gy + (base - gy) * g:.1f} Z" fill="{accent}" opacity="0.55" filter="url(#softer)"/>
<path d="M{512 - half * 0.88:.1f},{base} L{512 + half * 0.88:.1f},{base} L{512 + half * 0.88 + 240:.1f},1060 L{512 - half * 0.88 - 240:.1f},1060 Z" fill="url(#beam)" filter="url(#softer)"/>
<!-- the AI: a radiant triangle, a large eye in it, a spark for its pupil -->
<path d="M512,{apex} L{512 + half:.1f},{base} L{512 - half:.1f},{base} Z" fill="{accent}" filter="url(#soft)"/>
<path d="M512,{apex} L512,{base} L{512 - half:.1f},{base} Z" fill="url(#capL)"/>
<path d="M512,{apex} L{512 + half:.1f},{base} L512,{base} Z" fill="url(#capR)"/>
<path d="M{ex - eh:.1f},{ey:.1f} Q512,{ey - bulge:.1f} {ex + eh:.1f},{ey:.1f} Q512,{ey + bulge:.1f} {ex - eh:.1f},{ey:.1f} Z" fill="#14151A"/>
<path d="{sparkle(ex, round(ey, 1), spark)}" fill="#FFFFFF"/>
<!-- your sheet: a few lines and a stroke of the pen, read from above; drawn 332 wide around (512, 730) -->
<g transform="translate({px} {py}) rotate({tilt}) scale({k:.4f}) translate(-512 -730)">
  <rect x="346" y="540" width="332" height="380" rx="42" fill="#000000" opacity="0.6" filter="url(#soft)" transform="translate(0 20)"/>
  <rect x="346" y="540" width="332" height="380" rx="42" fill="url(#paper)"/>
  <g stroke="#A3A8B5" stroke-width="13" stroke-linecap="round">
    <line x1="396" y1="597" x2="560" y2="597"/><line x1="396" y1="643" x2="628" y2="643"/><line x1="396" y1="863" x2="528" y2="863"/>
  </g>
  <path d="{squiggle}" transform="translate(512 753) scale(0.744) translate(-528 -776)" fill="none" stroke="{dark}" stroke-width="36" stroke-linecap="round" stroke-linejoin="round"/>
</g>
<!-- the edge: lit from above, shaded below, so the whole icon seems to bulge a little -->
<rect x="-6" y="-6" width="1036" height="1036" rx="236" fill="none" stroke="url(#bevel)" stroke-width="44" filter="url(#rimblur)"/>
</g>
</svg>
'''


def lids(cx, cy, half, up, down):
    """An eye's outline: pointed corners, the upper lid arched more than the lower."""
    return (f"M{cx - half},{cy} C{cx - half * 0.55},{cy - up} {cx + half * 0.55},{cy - up} {cx + half},{cy} "
            f"C{cx + half * 0.55},{cy + down} {cx - half * 0.55},{cy + down} {cx - half},{cy} Z")


FILLING = {
    "y0": (380, 720, 600, 250, 0, 96, (512, 884, 560, -4)),      # as chosen
    "y1": (380, 720, 600, 230, 0, 20, (512, 930, 500, -4)),      # the iris whole above a smaller sheet
    "y2": (380, 720, 600, 240, 70, 80, (610, 880, 480, 7)),      # the sheet to the right, the eye turned to it
    "y3": (360, 900, 760, 320, 0, 110, (512, 900, 520, -4)),     # nothing but eye
    "y4": (330, 700, 520, 215, 0, 60, (512, 940, 440, -4)),      # the lower lid shows: an eye above a horizon
}


def svg_eye(name, style="a"):
    """Over your shoulder: a huge eye rises behind your sheet and looks over its edge. No pyramid."""
    light, accent, dark = VARIANTS[name]
    base = svg(name)
    defs = base[base.index("<defs>"):base.index("</defs>")]
    cx, cy, half = 512, 400, 420
    outline = lids(cx, cy, half, 330, 300)
    sheet = (512, 884, 560, -4)
    ix = 0
    if style in ("d", "e", "f"):
        cy, half = 410, 400
        outline = lids(cx, cy, half, 300, 290)
    squiggle = "M372,812 C400,728 444,716 458,778 C472,840 516,846 538,770 C556,708 596,700 618,756 C632,792 660,800 684,772"
    if style == "a":      # an eye of light: the whole eye glows, the iris is dark
        eye = f'''<path d="{outline}" fill="url(#eyeLight)"/>
<circle cx="{cx}" cy="{cy}" r="150" fill="#14151A"/>
<path d="{sparkle(cx, cy, 96)}" fill="#FFFFFF"/>'''
    elif style == "b":    # a dark eye with a glowing iris
        eye = f'''<path d="{outline}" fill="#101116"/>
<path d="{outline}" fill="none" stroke="{light}" stroke-width="9"/>
<circle cx="{cx}" cy="{cy}" r="170" fill="url(#iris)"/>
<circle cx="{cx}" cy="{cy}" r="84" fill="#101116"/>
<path d="{sparkle(cx, cy, 66)}" fill="#FFFFFF"/>'''
    elif style in ("d", "e", "f"):
        # A calm eye: it looks down at the sheet, not at you; the iris has colour, the pupil is small, and
        # (d, f) the upper lid rests a little over it. Rings of light stand around it (d, e).
        iy = cy + 46
        lid = (f'<g clip-path="url(#ineye)"><ellipse cx="{cx}" cy="{cy - 560}" rx="760" ry="470" fill="url(#lid)"/>'
               f'<ellipse cx="{cx}" cy="{cy - 560}" rx="760" ry="470" fill="none" stroke="{dark}" stroke-opacity="0.35" stroke-width="8"/></g>'
               if style in ("d", "f") else "")
        rings = (f'<circle cx="{cx}" cy="{cy}" r="486" fill="none" stroke="{light}" stroke-opacity="0.34" stroke-width="5"/>'
                 f'<circle cx="{cx}" cy="{cy}" r="560" fill="none" stroke="{light}" stroke-opacity="0.16" stroke-width="5"/>'
                 if style in ("d", "e") else "")
        eye = f'''{rings}<path d="{outline}" fill="url(#eyeSoft)"/>
<g clip-path="url(#ineye)">
<circle cx="{cx}" cy="{iy}" r="168" fill="url(#iris2)"/>
<circle cx="{cx}" cy="{iy}" r="168" fill="none" stroke="{dark}" stroke-opacity="0.55" stroke-width="7"/>
<circle cx="{cx}" cy="{iy}" r="78" fill="#1B1D24"/>
<path d="{sparkle(cx, iy, 60)}" fill="#FFFFFF"/>
</g>{lid}'''
    elif style in ("g", "h"):
        # An eye of light without anything black in it: the iris shines like a sun (g) or is a calm disc of the
        # accent (h); it looks down at the sheet, and rings of light stand around it.
        iy = cy + 40
        rings = (f'<circle cx="{cx}" cy="{cy}" r="486" fill="none" stroke="{light}" stroke-opacity="0.34" stroke-width="5"/>'
                 f'<circle cx="{cx}" cy="{cy}" r="560" fill="none" stroke="{light}" stroke-opacity="0.16" stroke-width="5"/>')
        if style == "g":
            iris = (f'<circle cx="{cx}" cy="{iy}" r="170" fill="{dark}"/><circle cx="{cx}" cy="{iy}" r="156" fill="url(#sun)"/>'
                    f'<path d="{sparkle(cx, iy, 92)}" fill="{dark}"/>')
        else:
            iris = (f'<circle cx="{cx}" cy="{iy}" r="166" fill="url(#iris2)"/>'
                    f'<path d="{sparkle(cx, iy, 104)}" fill="#FFFFFF"/>')
        eye = f'''{rings}<path d="{outline}" fill="url(#eyeLight)"/>
<g clip-path="url(#ineye)">{iris}</g>'''
    elif style in FILLING:
        # The eye fills the icon and is cut by its edges: (eye's centre y, half width, arch, iris radius, iris
        # offset x and y, the sheet).
        cy, half, up, iris, ix, dy, sheet = FILLING[style]
        outline = lids(cx, cy, half, up, up - 30)
        if style == "y0":
            # No dark left in the upper corners: above its middle the eye is the whole width, as high as its arch was.
            down = up - 30
            outline = (f"M{cx - half},{cy} L{cx - half},{cy - up * 0.75:.0f} L{cx + half},{cy - up * 0.75:.0f} L{cx + half},{cy} "
                       f"C{cx + half * 0.55},{cy + down} {cx - half * 0.55},{cy + down} {cx - half},{cy} Z")
        iy = cy + dy
        eye = f'''<path d="{outline}" fill="url(#eyeLight)"/>
<g clip-path="url(#ineye)">
<circle cx="{cx + ix}" cy="{iy}" r="{iris}" fill="#14151A"/>
<path d="{sparkle(cx + ix, iy, round(iris * 0.64))}" fill="#FFFFFF"/>
</g>'''
    elif style in ("a1", "a2", "a3", "a1p", "x1", "x2", "x3"):
        # The eye of light, looking down at the sheet: the almond (a1), a rounder, softer eye (a2), or an arch
        # that rises behind the sheet like a sun (a3).
        iy = cy + 52
        if style == "a2":
            half = 372
            outline = (f"M{cx - half},{cy + 10} C{cx - half},{cy - 210} {cx - 190},{cy - 300} {cx},{cy - 300} "
                       f"C{cx + 190},{cy - 300} {cx + half},{cy - 210} {cx + half},{cy + 10} "
                       f"C{cx + half - 60},{cy + 190} {cx + 190},{cy + 270} {cx},{cy + 270} "
                       f"C{cx - 190},{cy + 270} {cx - half + 60},{cy + 190} {cx - half},{cy + 10} Z")
            glowing = outline
        elif style == "a3":
            half = 410
            outline = (f"M{cx - half},{cy + 250} C{cx - half},{cy - 60} {cx - 230},{cy - 290} {cx},{cy - 290} "
                       f"C{cx + 230},{cy - 290} {cx + half},{cy - 60} {cx + half},{cy + 250} Z")
            glowing = outline
            iy = cy + 70
        else:
            glowing = outline
        iris = 140
        if style == "a1p":
            iris = 166
        elif style in ("x1", "x2", "x3"):
            # huge: the eye is cut by the icon's left, right and upper edge
            cy = {"x1": 400, "x2": 380, "x3": 430}[style]
            half, up, iris = {"x1": (640, 520, 214), "x2": (720, 600, 250), "x3": (600, 470, 176)}[style]
            outline = lids(cx, cy, half, up, up - 30)
            iy = cy + {"x1": 70, "x2": 96, "x3": 40}[style]
        eye = f'''<path d="{outline}" fill="url(#eyeLight)"/>
<g clip-path="url(#ineye)">
<circle cx="{cx}" cy="{iy}" r="{iris}" fill="#14151A"/>
<path d="{sparkle(cx, iy, round(iris * 0.64))}" fill="#FFFFFF"/>
</g>'''
    else:                 # a bright eye: light around a coloured iris
        eye = f'''<path d="{outline}" fill="url(#paper)"/>
<circle cx="{cx}" cy="{cy}" r="172" fill="url(#iris)"/>
<circle cx="{cx}" cy="{cy}" r="172" fill="none" stroke="{dark}" stroke-width="10"/>
<circle cx="{cx}" cy="{cy}" r="88" fill="#101116"/>
<path d="{sparkle(cx, cy, 68)}" fill="#FFFFFF"/>'''
    if style in ("a2", "a3", "x1", "x2", "x3") or style in FILLING:
        halo = (f'<path d="{outline}" fill="{accent}" opacity="0.8" filter="url(#softer)" transform="translate(512 {cy}) scale(1.06) translate(-512 {-cy})"/>'
                f'<path d="{outline}" fill="{accent}" filter="url(#rimblur)" transform="translate(512 {cy}) scale(1.015) translate(-512 {-cy})"/>')
    else:
        halo = (f'<path d="{lids(cx, cy, half + 26, 356, 326)}" fill="{accent}" opacity="0.75" filter="url(#softer)"/>'
                f'<path d="{lids(cx, cy, half + 6, 338, 308)}" fill="{accent}" filter="url(#rimblur)"/>')
    return f'''<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
{defs}
  <linearGradient id="eyeLight" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#FFFFFF"/><stop offset="0.45" stop-color="{light}"/><stop offset="1" stop-color="{accent}"/></linearGradient>
  <clipPath id="ineye"><path d="{outline}"/></clipPath>
  <linearGradient id="eyeSoft" x1="0" y1="0" x2="0" y2="1"><stop offset="0" stop-color="#FFFFFF"/><stop offset="1" stop-color="#E9E6E1"/></linearGradient>
  <linearGradient id="lid" x1="0" y1="0" x2="0" y2="1"><stop offset="0.6" stop-color="{light}"/><stop offset="1" stop-color="{accent}"/></linearGradient>
  <radialGradient id="iris2" cx="0.5" cy="0.5" r="0.5">
    <stop offset="0.3" stop-color="{light}"/><stop offset="0.75" stop-color="{accent}"/><stop offset="1" stop-color="{dark}"/>
  </radialGradient>
  <radialGradient id="sun" cx="0.5" cy="0.5" r="0.5"><stop offset="0.4" stop-color="#FFFFFF"/><stop offset="1" stop-color="{light}"/></radialGradient>
  <radialGradient id="iris" cx="0.5" cy="0.5" r="0.5">
    <stop offset="0.35" stop-color="#FFFFFF"/><stop offset="0.6" stop-color="{light}"/><stop offset="0.85" stop-color="{accent}"/><stop offset="1" stop-color="{dark}"/>
  </radialGradient>
</defs>
<g clip-path="url(#canvas)">
<rect width="1024" height="1024" fill="url(#room)"/>
<circle cx="{cx}" cy="{cy}" r="580" fill="url(#glow)" opacity="0.85"/>
{halo}
{eye}
<g transform="translate({sheet[0]} {sheet[1]}) rotate({sheet[3]}) scale({sheet[2] / 332:.4f}) translate(-512 -730)">
  <rect x="346" y="540" width="332" height="380" rx="42" fill="#000000" opacity="0.6" filter="url(#soft)" transform="translate(0 12)"/>
  <rect x="346" y="540" width="332" height="380" rx="42" fill="url(#paper)"/>
  <rect x="346" y="540" width="332" height="380" rx="42" fill="url(#lit)" opacity="0.6"/>
  <g stroke="#A3A8B5" stroke-width="11" stroke-linecap="round">
    <line x1="392" y1="590" x2="540" y2="590"/><line x1="392" y1="628" x2="620" y2="628"/>
  </g>
  <path d="{squiggle}" transform="translate(512 706) scale(0.62) translate(-528 -776)" fill="none" stroke="{dark}" stroke-width="34" stroke-linecap="round" stroke-linejoin="round"/>
</g>
<rect x="-6" y="-6" width="1036" height="1036" rx="236" fill="none" stroke="url(#bevel)" stroke-width="44" filter="url(#rimblur)"/>
</g>
</svg>
'''


EYE = "y0"      # the eye that fills the icon; None draws the pyramid (LAYOUT)


if __name__ == "__main__":
    import sys
    if len(sys.argv) > 1 and sys.argv[1] == "layouts":
        for key in sys.argv[2:]:
            open(f"svg/layout-{key}.svg", "w").write(svg_eye("abend", key[4:]) if key.startswith("eye-") else svg("abend", key))
    else:
        for name in VARIANTS:
            open(f"svg/{name}.svg", "w").write(svg_eye(name, EYE) if EYE else svg(name))
