"""Measure the official rustdesk mark: radii, gap angles and end-face shear."""
import math
from pathlib import Path

import numpy as np
from PIL import Image

src = Path("core/res/icon.png")
im = Image.open(src).convert("RGB")
a = np.asarray(im).astype(np.int16)
# "ink" = anything clearly not white
ink = (a.sum(axis=2) < 720)

h, w = ink.shape
ys, xs = np.nonzero(ink)
cx, cy = xs.mean(), ys.mean()
print(f"image {w}x{h}  ink bbox x[{xs.min()},{xs.max()}] y[{ys.min()},{ys.max()}]")
print(f"centroid ({cx:.1f},{cy:.1f})")

# radial extent
r = np.hypot(xs - cx, ys - cy)
print(f"outer radius max {r.max():.1f}  min {r.min():.1f}")

def coverage(radius: float, steps: int = 3600):
    angs = np.deg2rad(np.arange(steps) * 360.0 / steps)
    px = (cx + radius * np.cos(angs)).astype(int)
    py = (cy + radius * np.sin(angs)).astype(int)
    ok = (px >= 0) & (px < w) & (py >= 0) & (py < h)
    cov = np.zeros(steps, dtype=bool)
    cov[ok] = ink[py[ok], px[ok]]
    return cov

def runs(cov):
    """Angular runs of empty (gap) coverage, in degrees, 0..360 with wrap."""
    steps = len(cov)
    gap = ~cov
    if gap.all():
        return [(0.0, 360.0)]
    # rotate to start at an covered index
    start = int(np.nonzero(cov)[0][0])
    rolled = np.roll(gap, -start)
    out, i = [], 0
    while i < steps:
        if rolled[i]:
            j = i
            while j < steps and rolled[j]:
                j += 1
            a0 = (start + i) * 360.0 / steps
            a1 = (start + j) * 360.0 / steps
            out.append((a0 % 360.0, a1 % 360.0, (a1 - a0)))
            i = j
        else:
            i += 1
    return out

for rad in (250, 300, 340, 370, 395):
    print(f"r={rad:>4}  gaps={[(round(b,1),round(c,1)) for _,b,c in runs(coverage(rad))]}")

# inner hole radius: smallest radius fully covered
for rad in range(150, 320, 5):
    if coverage(rad).all():
        print(f"inner radius ~ {rad} (first fully covered radius)")
        break

# outer radius: largest radius with any coverage
for rad in range(460, 380, -2):
    if coverage(rad).any():
        print(f"outer radius ~ {rad}")
        break
