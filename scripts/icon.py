"""Draws the Letterbox icon, a white envelope on a blue gradient, and writes the sizes for iconutil.

Run through scripts/make-icon.sh. Lengths are in points on Apple's 1024 grid.
"""
import sys
from pathlib import Path
import numpy as np
from PIL import Image, ImageFilter

TOP, BOTTOM = (74, 190, 255), (24, 62, 214)
CANVAS, TILE, CORNER = 1024, 824, 228          # an 824 tile leaves room for the shadow
W, H, R = 270, 188, 50                         # envelope: half width, half height, corner radius
TIP, RISE, SOFT, GAP = 48, 208, 46, 26         # flap: point below centre, height, point roundness, line width

SS = 3                                         # draw at 3x, then scale down
c = (np.arange(CANVAS * SS) + .5) / SS - CANVAS / 2
x, y = np.meshgrid(c, c)

def image(mask): return Image.fromarray((mask * 255).astype("uint8")).resize((CANVAS, CANVAS), Image.LANCZOS)

q = np.maximum(np.abs(c) - (TILE / 2 - CORNER), 0) / CORNER
tile = image((q[:, None] ** 2.6 + q[None, :] ** 2.6 <= 1) & (np.abs(x) <= TILE / 2) & (np.abs(y) <= TILE / 2))

body = np.hypot(np.maximum(np.abs(x) - W + R, 0), np.maximum(np.abs(y) - H + R, 0)) <= R
slope = RISE / W
line = TIP - slope * (np.sqrt(x * x + SOFT * SOFT) - SOFT)
steep = slope * x / np.sqrt(x * x + SOFT * SOFT)   # keeps the line one width all the way along
envelope = image(body & (np.abs(y - line) / np.hypot(steep, 1) > GAP / 2))

t = np.clip((np.arange(CANVAS) - 100) / TILE, 0, 1)[:, None]
blue = np.repeat((np.array(TOP) * (1 - t) + np.array(BOTTOM) * t)[:, None, :], CANVAS, axis=1).round().astype("uint8")

def shadow(mask, colour, strength, drop, blur):
    moved = Image.new("L", mask.size); moved.paste(mask.point(lambda a: int(a * strength)), (0, drop))
    s = Image.new("RGBA", mask.size, colour + (255,)); s.putalpha(moved.filter(ImageFilter.GaussianBlur(blur)))
    return s

face = Image.fromarray(blue).convert("RGBA")
face.alpha_composite(shadow(envelope, (8, 24, 110), .28, 12, 14))
face.paste((255, 255, 255, 255), (0, 0), envelope)
face.putalpha(tile)
icon = shadow(tile, (0, 0, 0), .3, 10, 10)
icon.alpha_composite(face)

out = Path(sys.argv[1]); out.mkdir(parents=True, exist_ok=True)
# No 16 or 32: macOS 27 does not accept ours as its icon shape and shrinks them onto a grey plate.
# Without them it scales down the larger ones, which pass.
for n in (128, 256, 512):
    icon.resize((n, n), Image.LANCZOS).save(out / f"icon_{n}x{n}.png")
    icon.resize((2 * n, 2 * n), Image.LANCZOS).save(out / f"icon_{n}x{n}@2x.png")
