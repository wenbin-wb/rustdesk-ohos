"""Pre-flight checks for the generated icon assets against the HarmonyOS spec.

Spec points checked (see studio.harmonyos.com/harmonyos-guides/layered-image and
the 应用图标 design guide):
  * every layer is exactly 1024x1024
  * the background layer contains no transparent pixel
  * the foreground layer is a real PNG with an alpha channel
  * the flattened single-layer icon is fully opaque
  * the artwork stays inside the launcher squircle (nothing clipped by the mask)
  * every exported SVG parses
"""
from pathlib import Path
import sys
import xml.etree.ElementTree as ET

import numpy as np
from PIL import Image

OUT = Path("out/icon/candidates")
LAYERED = OUT / "layered"
SIZE = (1024, 1024)
failures: list[str] = []
checks = 0


def check(cond: bool, msg: str) -> None:
    global checks
    checks += 1
    if not cond:
        failures.append(msg)


for png in sorted(OUT.glob("c*.png")):
    im = Image.open(png)
    check(im.size == SIZE, f"{png.name}: size {im.size} != {SIZE}")
    arr = np.asarray(im.convert("RGBA"))
    check(bool((arr[:, :, 3] == 255).all()), f"{png.name}: single-layer icon has transparency")
    # "ink" = the mark, i.e. anything that is not the white plate
    ink = arr[:, :, :3].sum(axis=2) < 720
    check(bool(ink.any()), f"{png.name}: nothing drawn")

    bp = LAYERED / f"{png.stem}_back.png"
    back = Image.open(bp)
    check(back.size == SIZE, f"{bp.name}: size {back.size} != {SIZE}")
    b = np.asarray(back.convert("RGBA"))
    check(bool((b[:, :, 3] == 255).all()),
          f"{bp.name}: background layer has transparent pixels (spec violation)")
    check(bool((b[:, :, :3] == 255).all()), f"{bp.name}: background is not pure white")

    fp = LAYERED / f"{png.stem}_fore.png"
    fore = Image.open(fp)
    check(fore.size == SIZE, f"{fp.name}: size {fore.size} != {SIZE}")
    check(fore.mode == "RGBA", f"{fp.name}: mode {fore.mode}, expected RGBA")
    fa = np.asarray(fore)
    check(bool((fa[:, :, :3][fa[:, :, 3] == 0] == 0).all()) if (fa[:, :, 3] == 0).any()
          else True, f"{fp.name}: fully transparent pixels carry colour")

    # foreground must match the flattened icon outside the plate
    flat_alpha = (np.asarray(Image.open(png).convert("RGB")).sum(axis=2) < 720)
    fore_alpha = fa[:, :, 3] > 8
    diff = int(np.logical_xor(flat_alpha, fore_alpha).sum())
    check(diff < 40000, f"{png.stem}: foreground/flattened silhouette differs by {diff}px")

    # squircle containment: no ink outside the mask
    n = 4.3
    c = (1024 - 1) / 2.0
    g = (np.arange(1024) - c) / (c + 0.5)
    gx, gy = np.meshgrid(g, g)
    inside = (np.abs(gx) ** n + np.abs(gy) ** n) <= 1.0
    outside = int((ink & ~inside).sum())
    check(outside == 0, f"{png.stem}: {outside}px would be clipped by the squircle mask")

    ys, xs = np.nonzero(ink)
    span = max(xs.max() - xs.min(), ys.max() - ys.min())
    print(f"{png.stem:<18} ink span {span}px ({span / 10.24:.1f}% of canvas)  "
          f"bbox x[{xs.min()},{xs.max()}] y[{ys.min()},{ys.max()}]  "
          f"flat alpha diff {diff}")

for svg in sorted(OUT.glob("c*.svg")):
    try:
        ET.parse(svg)
    except ET.ParseError as exc:
        failures.append(f"{svg.name}: XML error {exc}")

print()
print(f"{checks} checks, {len(failures)} failures")
for f in failures:
    print("  FAIL", f)
sys.exit(1 if failures else 0)
