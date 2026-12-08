"""Draws the app icon: a tuning meter with the needle dead centre."""
import math
import sys

from PIL import Image, ImageDraw

S = 1024
BG = (15, 110, 86)          # teal 600
ARC = (225, 245, 238)       # teal 50
GOOD = (93, 202, 165)       # teal 200
NEEDLE = (250, 199, 117)    # amber 100

img = Image.new("RGB", (S, S), BG)
d = ImageDraw.Draw(img)
cx, cy, r = S / 2, S * 0.70, S * 0.40

# in-tune zone and arc
d.pieslice([cx - r, cy - r, cx + r, cy + r], start=-90 - 12, end=-90 + 12, fill=GOOD)
d.ellipse([cx - r * 0.80, cy - r * 0.80, cx + r * 0.80, cy + r * 0.80], fill=BG)
d.arc([cx - r, cy - r, cx + r, cy + r], start=-160, end=-20, fill=ARC, width=26)

# ticks
for i in range(-7, 8):
    a = math.radians(-90 + i * 10)
    long = i % 7 == 0 or i == 0
    r0 = r * (0.70 if long else 0.80)
    d.line([cx + r0 * math.cos(a), cy + r0 * math.sin(a), cx + r * 0.97 * math.cos(a), cy + r * 0.97 * math.sin(a)],
           fill=ARC, width=22 if i == 0 else 12)

# needle and hub
d.line([cx, cy, cx, cy - r * 1.02], fill=NEEDLE, width=30)
d.ellipse([cx - 52, cy - 52, cx + 52, cy + 52], fill=NEEDLE)

img.save(sys.argv[1] if len(sys.argv) > 1 else "icon-1024.png")
