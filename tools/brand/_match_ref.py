"""Overlay the parametric ring on the official artwork and score the match."""
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import numpy as np
from PIL import Image

import icon_gen as g


def ink_mask(img):
    a = np.asarray(img.convert("RGB")).astype(np.int16)
    return a.sum(axis=2) < 720


ref = ink_mask(Image.open("core/res/icon.png"))

best = None
for ro in (412.0, 414.0, 416.0, 418.0):
    for th in (169.0, 171.0, 173.0, 175.0):
        for phase in (148.0, 150.0, 152.0):
            for gap in (14.0, 15.0, 16.0):
                for sh in (4.0, 5.9, 8.0):
                    shapes = g.ring(ro=ro, thick=th, phase=phase,
                                    span=180.0 - 2 * gap,
                                    s_start=-sh, s_end=sh, corner=6.0)
                    mine = ink_mask(g.render(shapes, plate="white"))
                    iou = (ref & mine).sum() / (ref | mine).sum()
                    if best is None or iou > best[0]:
                        best = (float(iou), ro, th, phase, gap, sh)

print("best:", best)
iou, ro, th, phase, gap, sh = best
shapes = g.ring(ro=ro, thick=th, phase=phase, span=180.0 - 2 * gap,
                s_start=-sh, s_end=sh, corner=6.0)
mine = ink_mask(g.render(shapes, plate="white"))
overlay = np.full((1024, 1024, 3), 255, dtype=np.uint8)
overlay[ref & ~mine] = (230, 60, 60)
overlay[mine & ~ref] = (40, 90, 230)
overlay[ref & mine] = (155, 155, 170)
Image.fromarray(overlay).save("out/icon/candidates/_match_overlay.png")
print(f"IoU {iou:.4f}")
