"""Generate HarmonyOS app-icon candidates for RD远控 (a RustDesk derivative).

The ring is not eyeballed. tools/brand/_measure_ref.py reads core/res/icon.png and
reports the official mark's proportions, which are reproduced here as parameters:

    outer radius 416 px, inner radius 243 px      -> 80.7% of the 1024 canvas
    opening 30 deg wide at the inner edge,        -> 18 deg at the outer edge
    18 deg at the inner edge of an arc's start face, 6 deg at its end face

That last pair is the whole character of the mark: both end faces are chamfered
the same way, so the outer edge of every arc trails its inner edge and each
opening becomes a long diagonal channel instead of a plain wedge. It is the one
thing worth keeping from the original; everything else here is our own.

Geometry lives in a 1024x1024 space (y down, 0 deg = +x, 90 deg = +y) and is
rasterised at 4x supersampling before a Lanczos downscale. Every shape is a plain
polygon, so the same numbers drive both the PNGs and the exported SVG.

Outputs (default out/icon/candidates/)
    <id>.png                  flattened single-layer icon, pure white plate
    layered/<id>_fore.png     HarmonyOS foreground layer (transparent)
    layered/<id>_back.png     HarmonyOS background layer (opaque white)
    preview_board.png         all candidates on a launcher-style mockup

With --splash it also writes the launch-page mark (no plate, 256px) that
startWindowIcon / startWindowAppIcon point at.

Run: python tools/brand/icon_gen.py [--only c1,c2] [--paint flat] [--no-board]
     python tools/brand/icon_gen.py --paint flat --only c1 --no-board \
         --splash entry/src/main/resources/base/media/start_window_logo.png
"""

from __future__ import annotations

import argparse
import math
import os
from pathlib import Path

import numpy as np
from PIL import Image, ImageDraw, ImageFont

# --------------------------------------------------------------------------- #
# canvas / brand constants
# --------------------------------------------------------------------------- #

W = 1024                 # logical canvas
SS = 4                   # supersampling factor
S = W * SS

CX = CY = 512.0

RO = 414.0               # a hair inside the official 416: a little more white margin
THICK_HERO = 172.0       # official stroke is 173
RI = RO - THICK_HERO

#: Each end face is chamfered towards the opening: the outer edge of a gap sits
#: 5.9 deg further inside the gap than its inner edge, so the slot converges from
#: 30 deg at the inner edge to 18 deg at the outer edge (both measured).
SHEAR_START = -11.0
SHEAR_END = 11.0

#: Half-gap at the inner edge. 30 deg total matches the reference.
GAP_HALF = 16.0

BLUE_DEEP = (0x00, 0x71, 0xFF)   # rustdesk brand blue   (bottom-left)
BLUE_CYAN = (0x00, 0xBF, 0xE1)   # rustdesk brand cyan   (top-right)
FLAT_BLUE = (0x0A, 0x84, 0xFF)   # single-colour alternative for the mark
GRAD_P0 = (151.6, 871.4)
GRAD_P1 = (865.3, 157.7)

WHITE = (255, 255, 255)
EMPTY = (0, 0, 0, 0)


# --------------------------------------------------------------------------- #
# geometry helpers
# --------------------------------------------------------------------------- #

def pt(cx: float, cy: float, r: float, deg: float) -> tuple[float, float]:
    a = math.radians(deg)
    return (cx + r * math.cos(a), cy + r * math.sin(a))


def circ(cx: float, cy: float, r: float, n: int = 180) -> list[tuple[float, float]]:
    return [pt(cx, cy, r, 360.0 * i / n) for i in range(n)]


def rrect(x0: float, y0: float, x1: float, y1: float, r: float,
          n: int = 20) -> list[tuple[float, float]]:
    """Rounded rectangle, clockwise from the top-right corner."""
    r = min(r, (x1 - x0) / 2, (y1 - y0) / 2)
    corners = (
        (x1 - r, y0 + r, -90.0, 0.0),
        (x1 - r, y1 - r, 0.0, 90.0),
        (x0 + r, y1 - r, 90.0, 180.0),
        (x0 + r, y0 + r, 180.0, 270.0),
    )
    pts: list[tuple[float, float]] = []
    for ccx, ccy, a0, a1 in corners:
        for i in range(n + 1):
            pts.append(pt(ccx, ccy, r, a0 + (a1 - a0) * i / n))
    return pts


def band(cx: float, cy: float, ro: float, ri: float,
         a0: float, a1: float, s0: float = 0.0, s1: float = 0.0,
         step: float = 1.1) -> list[tuple[float, float]]:
    """Annulus sector between ``a0`` and ``a1`` measured on the *inner* edge.

    ``s0`` / ``s1`` offset the outer edge at each end. Negative values pull the
    outer edge backwards along the sweep, which is what produces the long
    chisel face of a rustdesk tip.
    """
    n = max(12, int(abs(a1 - a0) / step))
    o0, o1 = a0 + s0, a1 + s1
    outer = [pt(cx, cy, ro, o0 + (o1 - o0) * i / n) for i in range(n + 1)]
    inner = [pt(cx, cy, ri, a1 + (a0 - a1) * i / n) for i in range(n + 1)]
    return outer + inner


def round_corners(pts, radius: float = 8.0, min_turn: float = 30.0,
                  skip: set[int] | None = None) -> list[tuple[float, float]]:
    """Fillet every corner of a closed polygon, skipping near-straight joints.

    ``skip`` names vertex indices to leave sharp, which is how the arc keeps a
    clean radial end face where an arrowhead is welded on.
    """
    n = len(pts)
    out: list[tuple[float, float]] = []
    for i in range(n):
        p = pts[i]
        a = pts[i - 1]
        b = pts[(i + 1) % n]
        v1 = (a[0] - p[0], a[1] - p[1])
        v2 = (b[0] - p[0], b[1] - p[1])
        l1 = math.hypot(*v1)
        l2 = math.hypot(*v2)
        if l1 < 1e-6 or l2 < 1e-6 or (skip and i in skip):
            out.append(p)
            continue
        u1 = (v1[0] / l1, v1[1] / l1)
        u2 = (v2[0] / l2, v2[1] / l2)
        cos_a = max(-1.0, min(1.0, u1[0] * u2[0] + u1[1] * u2[1]))
        interior = math.degrees(math.acos(cos_a))
        if interior > 180.0 - min_turn:
            out.append(p)
            continue
        half = math.radians(interior / 2.0)
        t = min(radius / math.tan(half), l1 * 0.45, l2 * 0.45)
        c1 = (p[0] + u1[0] * t, p[1] + u1[1] * t)
        c2 = (p[0] + u2[0] * t, p[1] + u2[1] * t)
        steps = 8
        for s in range(steps + 1):
            q = s / steps
            x = (1 - q) ** 2 * c1[0] + 2 * (1 - q) * q * p[0] + q ** 2 * c2[0]
            y = (1 - q) ** 2 * c1[1] + 2 * (1 - q) * q * p[1] + q ** 2 * c2[1]
            out.append((x, y))
    return out


def fillet_vertex(pts, idx: int, radius: float,
                  steps: int = 10) -> list[tuple[float, float]]:
    """Round one vertex of a polygon, leaving the others untouched.

    Needed for an arrowhead whose base has to stay flush with the stroke it
    grows out of: rounding the base corners as well pulls the head away from the
    arc's outer edge and leaves a visible notch at each shoulder.
    """
    n = len(pts)
    p, a, b = pts[idx], pts[idx - 1], pts[(idx + 1) % n]
    v1 = (a[0] - p[0], a[1] - p[1])
    v2 = (b[0] - p[0], b[1] - p[1])
    l1, l2 = math.hypot(*v1), math.hypot(*v2)
    if l1 < 1e-6 or l2 < 1e-6:
        return list(pts)
    u1 = (v1[0] / l1, v1[1] / l1)
    u2 = (v2[0] / l2, v2[1] / l2)
    cos_a = max(-1.0, min(1.0, u1[0] * u2[0] + u1[1] * u2[1]))
    interior = math.acos(cos_a)
    t = min(radius / math.tan(interior / 2.0), l1 * 0.8, l2 * 0.8)
    c1 = (p[0] + u1[0] * t, p[1] + u1[1] * t)
    c2 = (p[0] + u2[0] * t, p[1] + u2[1] * t)
    arc = []
    for s in range(steps + 1):
        q = s / steps
        arc.append(((1 - q) ** 2 * c1[0] + 2 * (1 - q) * q * p[0] + q ** 2 * c2[0],
                    (1 - q) ** 2 * c1[1] + 2 * (1 - q) * q * p[1] + q ** 2 * c2[1]))
    out = list(pts[:idx]) + arc + list(pts[idx + 1:])
    return out


def pointer(scale: float, rot: float = 0.0,
            origin: tuple[float, float] = (0.0, 0.0)) -> list[tuple[float, float]]:
    """Classic mouse cursor, tip at the local origin, pointing up-left."""
    raw = [
        (0.00, 0.00),
        (0.00, 0.86),
        (0.245, 0.625),
        (0.405, 1.00),
        (0.565, 0.915),
        (0.405, 0.545),
        (0.685, 0.545),
    ]
    ca, sa = math.cos(math.radians(rot)), math.sin(math.radians(rot))
    return [(origin[0] + (x * ca - y * sa) * scale,
             origin[1] + (x * sa + y * ca) * scale) for x, y in raw]


# --------------------------------------------------------------------------- #
# painting
# --------------------------------------------------------------------------- #

_GRAD_CACHE: dict[int, Image.Image] = {}

#: "grad" paints the mark with the rustdesk blue-to-cyan sweep; "flat" paints it
#: in a single blue. Chosen with --paint.
PAINT_MODE = "grad"


def solid(colour, size: int) -> Image.Image:
    return Image.new("RGB", (size, size), tuple(colour))


def gradient(size: int) -> Image.Image:
    if size in _GRAD_CACHE:
        return _GRAD_CACHE[size]
    n = 256
    xs = np.linspace(0.0, float(W), n)
    ys = np.linspace(0.0, float(W), n)
    gx, gy = np.meshgrid(xs, ys)
    dx, dy = GRAD_P1[0] - GRAD_P0[0], GRAD_P1[1] - GRAD_P0[1]
    t = ((gx - GRAD_P0[0]) * dx + (gy - GRAD_P0[1]) * dy) / (dx * dx + dy * dy)
    t = np.clip(t, 0.0, 1.0)[..., None]
    c0 = np.asarray(BLUE_DEEP, dtype=np.float64)
    c1 = np.asarray(BLUE_CYAN, dtype=np.float64)
    arr = (c0 * (1.0 - t) + c1 * t).astype(np.uint8)
    img = Image.fromarray(arr, "RGB").resize((size, size), Image.BILINEAR)
    _GRAD_CACHE[size] = img
    return img


def paint_for(kind: str, size: int) -> Image.Image:
    if kind == "brand":
        return gradient(size) if PAINT_MODE == "grad" else solid(FLAT_BLUE, size) if PAINT_MODE == "grad" else solid(FLAT_BLUE, size)
    if kind == "white":
        return Image.new("RGB", (size, size), WHITE)
    if kind == "erase":
        return Image.new("RGBA", (size, size), EMPTY)
    raise ValueError(kind)


def clean_alpha(img: Image.Image) -> Image.Image:
    """Zero the colour of fully transparent pixels.

    Downscaling bleeds colour into pixels that end up fully transparent; zeroing
    them keeps a layer free of fringe artefacts on any backdrop.
    """
    arr = np.asarray(img).copy()
    arr[arr[:, :, 3] == 0, :3] = 0
    return Image.fromarray(arr, "RGBA")


def render(shapes, plate: str | None = "white") -> Image.Image:
    """Rasterise shapes over an optional plate; ``plate=None`` keeps alpha."""
    if plate == "white":
        base = Image.new("RGB", (S, S), WHITE)
    elif plate is None:
        base = Image.new("RGBA", (S, S), EMPTY)
    else:
        raise ValueError(plate)

    for pts, kind in shapes:
        mask = Image.new("L", (S, S), 0)
        ImageDraw.Draw(mask).polygon([(x * SS, y * SS) for x, y in pts], fill=255)
        base.paste(paint_for(kind, S), (0, 0), mask)

    out = base.resize((W, W), Image.LANCZOS)
    return clean_alpha(out) if plate is None else out


# --------------------------------------------------------------------------- #
# the mark family
# --------------------------------------------------------------------------- #

#: Inner-edge start angle of the first arc. 150 puts the two openings on the
#: 45 deg diagonal, which is where the reference artwork puts them.
RING_PHASE = 148.0
RING_SPAN = 180.0 - 2 * GAP_HALF                # 150 deg of arc per side


def ring(ro: float = RO, thick: float = THICK_HERO,
         phase: float = RING_PHASE, span: float = RING_SPAN,
         s_start: float = SHEAR_START, s_end: float = SHEAR_END,
         corner: float = 15.0) -> list:
    ri = ro - thick
    out = []
    for start in (phase, phase + 180.0):
        shape = band(CX, CY, ro, ri, start, start + span, s_start, s_end)
        out.append((round_corners(shape, corner), "brand"))
    return out


def arrow_ring(ro: float = RO, thick: float = THICK_HERO,
               phase: float = RING_PHASE, span: float = 116.0,
               sweep: float = 50.0, corner: float = 15.0) -> list:
    """Two bold arcs, each closing on an arrowhead: sync, spelled out.

    The head's base is tucked 3 deg *behind* the arc's end face so its rounded
    corners are swallowed by the stroke. Siting the base exactly on the end face
    leaves a small square notch at both shoulders, which reads as a rendering
    defect rather than an arrow.
    """
    ri = ro - thick
    r_mid = (ro + ri) / 2
    out = []
    for start in (phase, phase + 180.0):
        end = start + span
        shape = band(CX, CY, ro, ri, start, end, -9.0, 0.0)
        n_seg = max(12, int(abs(end - start) / 1.1))
        # keep the two end-face corners sharp so the head sits perfectly flush
        out.append((round_corners(shape, corner, skip={n_seg, n_seg + 1}), "brand"))
        head = [pt(CX, CY, ro, end),
                pt(CX, CY, r_mid, end + sweep),
                pt(CX, CY, ri, end)]
        out.append((fillet_vertex(head, 1, 9.0), "brand"))
    return out


# --------------------------------------------------------------------------- #
# candidates
# --------------------------------------------------------------------------- #

def c1_ring_screen() -> list:
    s = ring()
    # A monitor, stand included. A bare panel inside the opening reads as a chat
    # bubble (the ring's lower opening becomes the tail) and a bare square reads
    # as a stop button; the stand is what pins the meaning to "remote screen".
    s.append((rrect(CX - 156, CY - 140, CX + 156, CY + 48, 34), "brand"))
    s.append((rrect(CX - 26, CY + 48, CX + 26, CY + 92, 10), "brand"))
    s.append((rrect(CX - 112, CY + 92, CX + 112, CY + 124, 16), "brand"))
    return s


def c2_ring_cursor() -> list:
    s = ring()
    s.append((round_corners(pointer(300.0, origin=(404.0, 366.0)), 10.0), "brand"))
    return s


def c3_arrow_ring() -> list:
    return arrow_ring()


def c4_orbit_ring() -> list:
    s = ring(thick=168.0)
    for lo, hi in ((60.0, 210.0), (240.0, 390.0)):
        s.append((round_corners(band(CX, CY, 196.0, 150.0, lo, hi, -12.0, -5.0), 6.0),
                  "brand"))
    return s


def c5_ring_dot() -> list:
    s = ring()
    s.append((circ(CX, CY, 100.0), "brand"))
    return s


def c6_ring_devices() -> list:
    """Desktop panel + phone in the opening: your screen, somewhere else."""
    s = ring()
    s.append((rrect(CX - 180, CY - 126, CX + 16, CY - 18, 18), "brand"))
    s.append((rrect(CX + 40, CY - 58, CX + 132, CY + 140, 26), "brand"))
    return s


CANDIDATES = {
    "c1": ("c1_ring_screen", "环·屏", c1_ring_screen),
    "c2": ("c2_ring_cursor", "环·光标", c2_ring_cursor),
    "c3": ("c3_arrow_ring", "对向箭头环", c3_arrow_ring),
    "c4": ("c4_orbit_ring", "双轨环", c4_orbit_ring),
    "c5": ("c5_ring_dot", "环·节点", c5_ring_dot),
    "c6": ("c6_ring_devices", "环·双机", c6_ring_devices),
}

#: Splash mark drawn straight onto the launch-page background colour, so it
#: carries no plate of its own: with the white plate it reads as a card floating
#: on the page colour, which is the "not immersive" defect this fixes. 256x256
#: is the ceiling set by the @performance/start-window-icon-check lint rule.
SPLASH_SIZE = 256


def export_splash(path: Path, size: int = SPLASH_SIZE) -> None:
    img = render(c1_ring_screen(), plate=None).resize((size, size), Image.LANCZOS)
    path.parent.mkdir(parents=True, exist_ok=True)
    clean_alpha(img).save(path)


# --------------------------------------------------------------------------- #
# svg export
# --------------------------------------------------------------------------- #

def svg_path(pts) -> str:
    head = f"M {pts[0][0]:.2f} {pts[0][1]:.2f}"
    body = " ".join(f"L {x:.2f} {y:.2f}" for x, y in pts[1:])
    return f"{head} {body} Z"


def to_svg(shapes, size: int = W) -> str:
    parts = [
        f'<svg xmlns="http://www.w3.org/2000/svg" width="{size}" height="{size}" '
        f'viewBox="0 0 1024 1024">',
        "  <defs>",
        '    <linearGradient id="brand" gradientUnits="userSpaceOnUse" '
        f'x1="{GRAD_P0[0]}" y1="{GRAD_P0[1]}" x2="{GRAD_P1[0]}" y2="{GRAD_P1[1]}">',
        f'      <stop offset="0" stop-color="#{BLUE_DEEP[0]:02X}{BLUE_DEEP[1]:02X}{BLUE_DEEP[2]:02X}"/>',
        f'      <stop offset="1" stop-color="#{BLUE_CYAN[0]:02X}{BLUE_CYAN[1]:02X}{BLUE_CYAN[2]:02X}"/>',
        "    </linearGradient>",
        "  </defs>",
        '  <rect width="1024" height="1024" fill="#FFFFFF"/>',
    ]
    for pts, kind in shapes:
        if kind == "erase":
            continue
        if kind == "brand":
            fill = ("url(#brand)" if PAINT_MODE == "grad"
                    else "#{:02X}{:02X}{:02X}".format(*FLAT_BLUE))
        else:
            fill = "#FFFFFF"
        parts.append(f'  <path d="{svg_path(pts)}" fill="{fill}"/>')
    parts.append("</svg>")
    return "\n".join(parts)


# --------------------------------------------------------------------------- #
# preview board
# --------------------------------------------------------------------------- #

def font(size: int, bold: bool = False) -> ImageFont.FreeTypeFont:
    for path in (r"C:\Windows\Fonts\msyhbd.ttc" if bold else r"C:\Windows\Fonts\msyh.ttc",
                 r"C:\Windows\Fonts\msyh.ttc"):
        if os.path.exists(path):
            return ImageFont.truetype(path, size)
    return ImageFont.load_default()


def squircle_mask(size: int, n: float = 4.3) -> Image.Image:
    """Approximation of the HarmonyOS launcher squircle."""
    c = (size - 1) / 2.0
    g = (np.arange(size) - c) / (c + 0.5)
    gx, gy = np.meshgrid(g, g)
    inside = (np.abs(gx) ** n + np.abs(gy) ** n) <= 1.0
    m = Image.fromarray((inside * 255).astype(np.uint8), "L")
    return m.resize((size, size), Image.LANCZOS).point(lambda v: min(255, int(v * 1.6)))


def masked(icon: Image.Image, size: int) -> Image.Image:
    small = icon.convert("RGB").resize((size, size), Image.LANCZOS)
    out = Image.new("RGBA", (size, size), EMPTY)
    out.paste(small, (0, 0), squircle_mask(size))
    return out


def build_board(entries, path: Path, ref_path: Path | None = None) -> None:
    cols, rows = 3, 2
    cw, ch = 470, 470
    pad = 60
    head_h = 150
    strip_h = 300 if ref_path and ref_path.exists() else 0
    bw = pad * 2 + cw * cols
    bh = head_h + pad + ch * rows + strip_h + pad

    board = Image.new("RGB", (bw, bh), (247, 249, 252))
    d = ImageDraw.Draw(board)

    f_title = font(38, bold=True)
    f_sub = font(20)
    f_name = font(28, bold=True)
    f_tag = font(17)
    f_small = font(18)

    d.text((pad, 46), "RD远控 · 应用图标候选", font=f_title, fill=(16, 24, 40))
    d.text((pad, 96),
           "鸿蒙分层图标规范 1024×1024 · 纯白底板 · RustDesk 衍生同族 6 款",
           font=f_sub, fill=(92, 104, 128))

    for i, (cid, (slug, name, icon, _note)) in enumerate(entries):
        r, c = divmod(i, cols)
        ox = pad + c * cw
        oy = head_h + pad + r * ch

        d.rounded_rectangle((ox + 12, oy + 6, ox + cw - 12, oy + ch - 46),
                            radius=28, fill=(255, 255, 255))

        big = 236
        tile = masked(icon, big)
        board.paste(tile, (ox + cw // 2 - big // 2, oy + 40), tile)
        for j, sz in enumerate((72, 48, 32)):
            sm = masked(icon, sz)
            board.paste(sm, (ox + cw // 2 - 84 + j * 78, oy + 300), sm)

        d.text((ox + cw // 2, oy + ch - 92), name, font=f_name,
               fill=(16, 24, 40), anchor="ma")
        d.text((ox + cw // 2, oy + ch - 52), cid.upper(), font=f_tag,
               fill=(140, 150, 170), anchor="ma")

    if ref_path and ref_path.exists():
        sy = head_h + pad + ch * rows + 20
        d.rounded_rectangle((pad + 12, sy, bw - pad - 12, sy + strip_h - 40),
                            radius=28, fill=(255, 255, 255))
        ref = Image.open(ref_path).convert("RGB")
        ref_big = masked(ref, 150)
        board.paste(ref_big, (pad + 60, sy + 28), ref_big)
        for j, sz in enumerate((72, 48, 32)):
            sm = masked(ref, sz)
            board.paste(sm, (pad + 236 + j * 78, sy + 88), sm)
        d.text((pad + 60, sy + 190), "参考：原版 RustDesk 图标", font=f_small,
               fill=(92, 104, 128))
        d.text((pad + 430, sy + 40),
               "保留原版的“断开圆环 + 斜切端头”手势与体积；",
               font=f_small, fill=(60, 72, 96))
        d.text((pad + 430, sy + 72),
               "缺口更开一档、端头圆角软化、主体改单色 #0A84FF，",
               font=f_small, fill=(60, 72, 96))
        d.text((pad + 430, sy + 104),
               "并在环内加入新的主语——同源，但不是同一枚图标。",
               font=f_small, fill=(60, 72, 96))

    board.save(path)


# --------------------------------------------------------------------------- #
# main
# --------------------------------------------------------------------------- #

def main() -> None:
    global PAINT_MODE
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="out/icon/candidates")
    ap.add_argument("--only", default="")
    ap.add_argument("--paint", choices=("grad", "flat"), default="grad")
    ap.add_argument("--no-board", action="store_true")
    ap.add_argument("--splash", default="",
                    help="also write the plate-less launch-page mark here")
    args = ap.parse_args()
    PAINT_MODE = args.paint

    root = Path(__file__).resolve().parents[2]
    out = root / args.out
    (out / "layered").mkdir(parents=True, exist_ok=True)

    wanted = [k.strip() for k in args.only.split(",") if k.strip()] or list(CANDIDATES)
    entries = []
    for cid in wanted:
        slug, name, fn = CANDIDATES[cid]
        shapes = fn()

        flat = render(shapes, plate="white")
        flat.save(out / f"{slug}.png")

        fore = render(shapes, plate=None)
        fore.save(out / "layered" / f"{slug}_fore.png")
        Image.new("RGBA", (W, W), WHITE + (255,)).save(out / "layered" / f"{slug}_back.png")

        (out / f"{slug}.svg").write_text(to_svg(shapes), encoding="utf-8")
        entries.append((cid, (slug, name, flat, "")))
        print(f"{cid} done -> {out / (slug + '.png')}")

    if not args.no_board:
        board = out / "preview_board.png"
        build_board(entries, board, ref_path=root / "core/res/icon.png")
        print(f"board -> {board}")

    if args.splash:
        splash = root / args.splash
        export_splash(splash)
        print(f"splash -> {splash}")


if __name__ == "__main__":
    main()
