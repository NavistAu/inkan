#!/usr/bin/env -S uv run --script
# /// script
# requires-python = ">=3.11"
# dependencies = ["numpy", "pillow"]
# ///
"""Draws the Inkan app icon: a vermilion hanko impression whose carving is a fingerprint, on a paper plate.

    scripts/icon.py            Resources/Inkan.icns, by way of build/Inkan.iconset
    scripts/icon.py --preview  also build/icon-preview/: each size alone, and a sheet on light and dark

Everything is computed here, from fixed seeds: the ridges are level lines of a phase field (a loop blended
into the ridges that run across below it, with a few minutiae as phase singularities), not a traced print.
Each size is drawn at its own pixel size: the smaller ones carry fewer, wider ridges, hinted to whole
pixels, so they stay a seal and not a smudge.
"""
import subprocess
import sys
from pathlib import Path

import numpy as np
from PIL import Image, ImageFilter

ROOT = Path(__file__).resolve().parent.parent
TAU = 2 * np.pi

# The world: washi under shuniku (vermilion seal paste).
PAPER_TOP = np.array([0xF8, 0xF3, 0xE9]) / 255
PAPER_BOTTOM = np.array([0xEE, 0xE5, 0xD5]) / 255
SHUNIKU = np.array([0xC2, 0x33, 0x26]) / 255   # where the paste lies thick
SHUNIKU_THIN = np.array([0xD9, 0x5A, 0x45]) / 255

# Apple's macOS grid on a 1024 canvas: an 824 plate, centred.
PLATE_HALF = 412
PLATE_EXP = 5.0          # superellipse exponent: close to the continuous-corner plate

# Per size: the seal's radius, its ring, the gap to the carving, and how many ridges fit the carving's
# radius. Lengths are in 1024 units. `texture` is how much of the pressed-ink unevenness shows: none
# below 64 px, where it would only be noise.
TIERS = {
    16:   dict(plate=448, seal=384, ring=64, gap=56, ridges=1.8, duty=0.27, minutiae=False, texture=0.0,
               snap=(0.3, 0.65)),
    32:   dict(plate=416, seal=352, ring=48, gap=40, ridges=2.4, duty=0.28, minutiae=False, texture=0.0,
               snap=(0.2, 0.7)),
    64:   dict(plate=416, seal=344, ring=48, gap=34, ridges=4.0, duty=0.25, minutiae=False, texture=0.0,
               snap=(0.15, 0.85)),
    128:  dict(seal=342, ring=44, gap=30, ridges=5.0, duty=0.24, minutiae=True, texture=0.7),
    256:  dict(seal=338, ring=42, gap=28, ridges=6.0, duty=0.23, minutiae=True, texture=1.0),
    512:  dict(seal=338, ring=42, gap=28, ridges=7.0, duty=0.23, minutiae=True, texture=1.0),
    1024: dict(seal=338, ring=42, gap=28, ridges=7.0, duty=0.23, minutiae=True, texture=1.0),
}

# --- noise, in 1024 units, so every size samples the same paper and the same ink ---

def _hash(i, j, seed):
    h = np.sin(i * 127.1 + j * 311.7 + seed * 74.7) * 43758.5453
    return h - np.floor(h)


def vnoise(x, y, scale, seed):
    x = x / scale
    y = y / scale
    xi, yi = np.floor(x), np.floor(y)
    xf, yf = x - xi, y - yi
    u, v = xf * xf * (3 - 2 * xf), yf * yf * (3 - 2 * yf)
    a, b = _hash(xi, yi, seed), _hash(xi + 1, yi, seed)
    c, d = _hash(xi, yi + 1, seed), _hash(xi + 1, yi + 1, seed)
    return (a + (b - a) * u) * (1 - v) + (c + (d - c) * u) * v


def fbm(x, y, scale, seed, octaves=4):
    total, amp, norm = 0.0, 1.0, 0.0
    for o in range(octaves):
        total = total + amp * vnoise(x, y, scale / 2 ** o, seed + o * 13)
        norm += amp
        amp *= 0.5
    return total / norm   # about 0..1, centred near 0.5


def smax(a, b, k):
    h = np.clip(0.5 + 0.5 * (a - b) / k, 0, 1)
    return b + (a - b) * h + k * h * (1 - h)


# --- the fingerprint ---

# The print, in carving units (the carving's radius is 1), y up: a loop, the commonest print. Its ridges
# come in from the left, turn round a core high and right of centre, and go back out; below, they run across
# the finger and meet the loop at a delta.
PRINT = dict(
    center=(0.22, 0.18), axis=-150, bend=-0.25, tip=0.9,
    across=(-0.45, 0.35), delta=0.20,
)
# Minutiae as (x, y, sign): each adds or ends one ridge there.
MINUTIAE = [(-0.46, 0.50, 1), (-0.30, 0.66, -1), (0.52, 0.30, -1), (0.62, 0.05, 1),
            (-0.60, -0.22, 1), (0.18, -0.62, -1), (0.34, 0.74, 1), (-0.12, -0.80, -1)]


def ridge_phase(x, y, tier):
    """Phase whose integer level lines are ridge centres, and its smooth part's gradient, per sample."""
    g = {**PRINT, **tier}
    dx, dy = x - g["center"][0], y - g["center"][1]
    # Each ridge of the loop is a level line of the distance to its axis: a ray from the core, bending as
    # it leaves through the loop's open side.
    ang = np.radians(g["axis"])
    t = dx * np.cos(ang) + dy * np.sin(ang)          # along the axis, toward the open side
    n = -dx * np.sin(ang) + dy * np.cos(ang)         # across it
    n = n - g["bend"] * np.maximum(t, 0) ** 2
    loop = np.sqrt(n ** 2 + (np.minimum(t, 0) * g["tip"]) ** 2)
    y0, sag = g["across"]
    across = (y0 - y) + sag * x ** 2
    f = smax(loop, across, g["delta"])
    p = g["ridges"] * f
    theta = MINUTIAE if tier["minutiae"] else []
    gx, gy = np.gradient(p)   # per sample; scaled by the caller
    for mx, my, s in theta:
        p = p + s * np.arctan2(y - my, x - mx) / TAU
    return p, gx, gy


def draw(size, tier=None):
    tier = tier or TIERS[size]
    ss = 2 if size >= 1024 else 4 if size >= 128 else 8
    n = size * ss
    px = 1024 / n                         # 1024 units per sample
    c = (np.arange(n) + 0.5) * px
    X, Y = np.meshgrid(c, c)              # 1024 units, y down
    cx = X - 512
    cy = Y - 512

    # The plate.
    a = tier.get("plate", PLATE_HALF)
    F = (np.abs(cx) / a) ** PLATE_EXP + (np.abs(cy) / a) ** PLATE_EXP
    plate_d = (F ** (1 / PLATE_EXP) - 1) * a          # about the distance to the edge, in units
    plate = np.clip(0.5 - plate_d / px, 0, 1)

    t = np.clip((Y - 100) / 824, 0, 1)[..., None]
    rgb = PAPER_TOP * (1 - t) + PAPER_BOTTOM * t
    tex = tier["texture"]
    if tex:
        grain = fbm(X, Y, 3.0, 5, 2) - 0.5
        fibre = fbm(X, Y, 7.0, 9, 3) - 0.5                         # short fibres, every way
        cloud = fbm(X, Y, 180.0, 21, 3) - 0.5
        rgb = rgb * (1 + tex * (0.03 * grain + 0.02 * fibre + 0.03 * cloud))[..., None]
    # A hairline just inside the plate's edge, so it holds its shape on a light window too.
    rim = np.clip(1 - (-plate_d) / max(4.0, 1.2 * 1024 / size), 0, 1) * (plate_d < 0.5 * px)
    rgb = rgb * (1 - 0.10 * rim)[..., None]

    # The seal, with a hand's slight unevenness: pressure falls off toward the upper right.
    R = tier["seal"]
    r = np.hypot(cx, cy)
    pressure = np.full_like(r, 0.8)
    if tex:
        lean = 0.5 + 0.5 * np.clip((cx * -0.45 + cy * 0.65) / R, -1, 1)
        pressure = 0.7 * lean + 0.6 * fbm(X, Y, 120.0, 33, 3) - 0.15
    edge = (fbm(X, Y, 9.0, 41, 3) - 0.5) * 5.5 * tex                 # ragged ink edge, units

    ring_mid = R - tier["ring"] / 2
    ring_d = np.abs(r - ring_mid) - tier["ring"] / 2 + edge * 0.7
    if tex:
        # A worn rim: here and there the outer edge is bitten back, as on an old stone seal.
        ang = np.arctan2(cy, cx)
        wear = fbm(np.cos(ang) * 260, np.sin(ang) * 260, 40.0, 63, 3)
        bite = np.clip((wear - 0.66) / 0.06, 0, 1) * 13 * tex
        outer = r - R + edge + bite * np.clip((r - ring_mid) / (tier["ring"] / 2), 0, 1) ** 0.5
        ring_d = np.maximum(ring_d, outer)
    ink = np.clip(0.5 - ring_d / px, 0, 1)

    inner = R - tier["ring"] - tier["gap"]
    u, v = cx / inner, -cy / inner                    # carving units, y up
    p, gx, gy = ridge_phase(u, v, tier)
    grad = np.hypot(gx, gy) / px                      # phase per 1024 unit
    frac = np.abs(p - np.round(p))
    ridge_d = (frac - tier["duty"]) / np.maximum(grad, 1e-6) + edge * 0.8
    ridges = np.clip(0.5 - ridge_d / px, 0, 1)
    field = np.clip(0.5 - (r - inner + edge) / px, 0, 1)
    ink = np.maximum(ink, ridges * field)

    alpha = 0.97 * ink
    if tex:
        # Where the paste did not reach the paper: specks, more of them where the press was light.
        speck = fbm(X, Y, 5.0, 57, 3)
        thin = np.clip((speck - (0.66 + 0.22 * pressure)) / 0.05, 0, 1)
        alpha = alpha * (1 - tex * 0.85 * thin)
        dens = np.clip(pressure, 0, 1)[..., None]
        colour = SHUNIKU_THIN * (1 - dens) + SHUNIKU * dens
    else:
        colour = SHUNIKU
    # Paste over paper: it multiplies, so the paper's fibres still show a little through it.
    pasted = colour * (1 - 0.6 * tex * (PAPER_TOP - rgb))

    def down(img):
        return img.reshape(size, ss, size, ss, *img.shape[2:]).mean(axis=(1, 3))

    if "snap" in tier:
        # Hinted: each pixel mostly ink or mostly paper, so a few ridges stay lines and not a pink haze.
        lo, hi = tier["snap"]
        a = np.clip((down(alpha) - lo) / (hi - lo), 0, 1)
        a = a * a * (3 - 2 * a)
        out = down(rgb) * (1 - a[..., None]) + colour * a[..., None]
    else:
        out = down(rgb * (1 - alpha[..., None]) + pasted * alpha[..., None])
    plate_a = down(plate)

    # The plate's shadow, as Apple's grid draws it: soft, a little below.
    sh = Image.fromarray((plate_a * 255).astype(np.uint8))
    k = size / 1024
    soft = np.asarray(sh.filter(ImageFilter.GaussianBlur(max(14 * k, 0.6)))) / 255
    soft = np.roll(soft, max(int(round(10 * k)), 1 if size >= 32 else 0), axis=0)
    tight = np.asarray(sh.filter(ImageFilter.GaussianBlur(max(2 * k, 0.4)))) / 255
    tight = np.roll(tight, max(int(round(2 * k)), 0), axis=0)
    shadow = np.clip(0.34 * soft + 0.18 * tight, 0, 1)

    a_out = plate_a + shadow * (1 - plate_a)
    rgb_out = (out * plate_a[..., None]) / np.maximum(a_out[..., None], 1e-6)
    img = np.dstack([np.clip(rgb_out, 0, 1), a_out])
    return Image.fromarray((img * 255 + 0.5).astype(np.uint8), "RGBA")


ICONSET = [(16, 1), (16, 2), (32, 1), (32, 2), (128, 1), (128, 2), (256, 1), (256, 2), (512, 1), (512, 2)]


def sheet(images, out):
    """Sizes side by side, at 1:1 pixels, on a light and a dark ground."""
    sizes = [16, 32, 64, 128, 256]
    pad = 24
    w = sum(sizes) + pad * (len(sizes) + 1)
    h = 256 + 2 * pad
    canvas = Image.new("RGB", (w, h * 2))
    for row, ground in enumerate(((0xEC, 0xEC, 0xEC), (0x1E, 0x1E, 0x1E))):
        band = Image.new("RGB", (w, h), ground)
        x = pad
        for s in sizes:
            band.paste(images[s], (x, pad + (256 - s) // 2), images[s])
            x += s + pad
        canvas.paste(band, (0, row * h))
    canvas.save(out)


def main():
    preview = "--preview" in sys.argv
    build = ROOT / "build"
    iconset = build / "Inkan.iconset"
    iconset.mkdir(parents=True, exist_ok=True)
    images = {s: draw(s) for s in TIERS}
    for base, scale in ICONSET:
        name = f"icon_{base}x{base}{'' if scale == 1 else '@2x'}.png"
        images[base * scale].save(iconset / name)
    (ROOT / "Resources").mkdir(exist_ok=True)
    subprocess.run(["iconutil", "-c", "icns", str(iconset), "-o", str(ROOT / "Resources" / "Inkan.icns")], check=True)
    if preview:
        pv = build / "icon-preview"
        pv.mkdir(parents=True, exist_ok=True)
        for s, im in images.items():
            im.save(pv / f"inkan-{s}.png")
        sheet(images, pv / "sheet.png")
        for s in (16, 32):
            big = images[s].resize((s * 16, s * 16), Image.NEAREST)
            big.save(pv / f"inkan-{s}-zoomed.png")
        print(pv)


if __name__ == "__main__":
    main()
