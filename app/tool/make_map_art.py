"""Makes what Spotlist's map is drawn with, into app/assets/map/:

  letters/<font>/<range>.pbf   our own fonts as map letters (signed distance fields, the format map engines read)
  day@2x.png + .json, night@2x.png + .json   the little drawings: trees, waves, stations, peaks

Run it after changing a font or a drawing:   python3 app/tool/make_map_art.py   (--drawings: only the drawings)
Needs Pillow and numpy.
"""
from __future__ import annotations

import hashlib
import json
import shutil
import struct
import sys
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import numpy as np
from PIL import Image, ImageChops, ImageDraw, ImageFont

APP = Path(__file__).resolve().parents[1]
FONTS = APP / "assets/google_fonts"
OUT = APP / "assets/map"

# ------------------------------------------------------------------------------------------------ letters
# the name the map style uses -> the font file
LETTERS = {
    "city": "BricolageGrotesque-Bold.ttf",
    "place": "PlusJakartaSans-SemiBold.ttf",
    "street": "PlusJakartaSans-Medium.ttf",
    "water": "PlusJakartaSans-Italic.ttf",
}
# Latin with every accent (Vietnamese too), the marks that join on, and dashes, quotes and dots
RANGES = [0, 256, 512, 768, 7680, 8192]
SIZE, EDGE, REACH, CUT = 24, 3, 8, 0.25  # what map engines expect: 24 px letters, 3 px of room, 8 px of fade
FINE = 8  # drawn this much larger, then measured


def characters(path: Path) -> set[int]:
    """Which characters a font can write (its cmap table)."""
    b = path.read_bytes()
    n = struct.unpack(">H", b[4:6])[0]
    cmap = next(struct.unpack(">I", b[12 + i * 16 + 8:12 + i * 16 + 12])[0] for i in range(n)
                if b[12 + i * 16:12 + i * 16 + 4] == b"cmap")
    out: set[int] = set()
    for i in range(struct.unpack(">H", b[cmap + 2:cmap + 4])[0]):
        at = cmap + struct.unpack(">I", b[cmap + 8 + i * 8:cmap + 12 + i * 8])[0]
        kind = struct.unpack(">H", b[at:at + 2])[0]
        if kind == 12:
            for g in range(struct.unpack(">I", b[at + 12:at + 16])[0]):
                a, z, _ = struct.unpack(">III", b[at + 16 + g * 12:at + 28 + g * 12])
                out.update(range(a, z + 1))
        elif kind == 4:
            segs = struct.unpack(">H", b[at + 6:at + 8])[0] // 2
            ends = struct.unpack(f">{segs}H", b[at + 14:at + 14 + segs * 2])
            starts = struct.unpack(f">{segs}H", b[at + 16 + segs * 2:at + 16 + segs * 4])
            for s, e in zip(starts, ends):
                if s != 0xFFFF:
                    out.update(range(s, e + 1))
    return out


def distance(shape: np.ndarray, rows: np.ndarray, cols: np.ndarray) -> np.ndarray:
    """How far each asked point is from the nearest True cell, exactly."""
    h, w = shape.shape
    far = float(h + w)
    # along each row first, then down the columns
    x = np.arange(w, dtype=np.float64)
    along = np.full((h, len(cols)), far)
    for y in range(h):
        on = np.flatnonzero(shape[y])
        if len(on):
            along[y] = np.abs(x[on][None, :] + 0.5 - cols[:, None]).min(axis=1)
    y = np.arange(h, dtype=np.float64) + 0.5
    return np.sqrt(((y[None, :, None] - rows[:, None, None]) ** 2 + along[None] ** 2).min(axis=1))


def letter(font: ImageFont.FreeTypeFont, char: int) -> dict | None:
    text = chr(char)
    left, top, right, bottom = font.getbbox(text, anchor="ls")
    advance = round(font.getlength(text) / FINE)
    if right <= left or bottom <= top:
        return {"id": char, "width": 0, "height": 0, "left": 0, "top": 0, "advance": advance, "bitmap": b""}
    # whole pixels at the small size, on the baseline's grid
    l, t = int(np.floor(left / FINE)), int(np.floor(top / FINE))
    r, b = int(np.ceil(right / FINE)), int(np.ceil(bottom / FINE))
    w, h = r - l, b - t
    pad = (EDGE + 1) * FINE
    img = Image.new("L", (w * FINE + 2 * pad, h * FINE + 2 * pad), 0)
    ImageDraw.Draw(img).text((pad - l * FINE, pad - t * FINE), text, font=font, fill=255, anchor="ls")
    ink = np.asarray(img) >= 128
    rows = pad + (np.arange(-EDGE, h + EDGE) + 0.5) * FINE
    cols = pad + (np.arange(-EDGE, w + EDGE) + 0.5) * FINE
    away = distance(ink, rows, cols) / FINE
    within = distance(~ink, rows, cols) / FINE
    d = np.where(away * FINE > 0.75, away, -within)  # a point on the ink is within a cell's half diagonal of it
    v = np.clip(np.round(255 - 255 * (d / REACH + CUT)), 0, 255).astype(np.uint8)
    # "top" is measured from the line's top, which engines take to be 26 px above the baseline at this size
    return {"id": char, "width": w, "height": h, "left": l, "top": -t - 26, "advance": advance, "bitmap": v.tobytes()}


def _var(n: int) -> bytes:
    out = b""
    while True:
        n, low = n >> 7, n & 0x7F
        out += bytes([low | (0x80 if n else 0)])
        if not n:
            return out


def _num(field: int, n: int) -> bytes:
    return _var(field << 3) + _var(n)


def _sig(field: int, n: int) -> bytes:
    return _num(field, (n << 1) ^ (n >> 31))


def _bytes(field: int, b: bytes) -> bytes:
    return _var(field << 3 | 2) + _var(len(b)) + b


def packed(name: str, start: int, letters: list[dict]) -> bytes:
    stack = _bytes(1, name.encode()) + _bytes(2, f"{start}-{start + 255}".encode())
    for g in letters:
        m = _num(1, g["id"])
        if g["bitmap"]:
            m += _bytes(2, g["bitmap"])
        m += _num(3, g["width"]) + _num(4, g["height"]) + _sig(5, g["left"]) + _sig(6, g["top"]) + _num(7, g["advance"])
        stack += _bytes(3, m)
    return _bytes(1, stack)


def one_range(job: tuple[str, str, int]) -> str:
    name, file, start = job
    font = ImageFont.truetype(str(FONTS / file), SIZE * FINE, layout_engine=ImageFont.Layout.BASIC)
    has = characters(FONTS / file)
    made = [letter(font, c) for c in range(start, start + 256) if c in has and c >= 32]
    out = OUT / "letters" / name / f"{start}-{start + 255}.pbf"
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(packed(name, start, made))
    return f"{name} {start}: {len(made)} letters, {out.stat().st_size // 1024} KB"


# ------------------------------------------------------------------------------------------------ drawings
SHARP = 3   # pixels a point: sharp on every phone
SMOOTH = 4  # and drawn larger still, for clean edges


class Sheet:
    """Draws in points; keeps each drawing, then lays them all out in one picture."""

    def __init__(self) -> None:
        self.done: dict[str, Image.Image] = {}

    def add(self, name: str, w: float, h: float, draw) -> None:
        k = SHARP * SMOOTH
        img = Image.new("RGBA", (round(w * k), round(h * k)), (0, 0, 0, 0))
        draw(Pen(img, k, w, h))
        self.done[name] = shrink(img, SMOOTH)

    def sticker(self, name: str, w: float, h: float, draw, paint, edge: str, fold: float | None = None, rim=1.15) -> None:
        """A drawing cut out of paper: a rim all round, and the half beyond the fold a shade darker."""
        k = SHARP * SMOOTH
        img = Image.new("RGBA", (round(w * k), round(h * k)), (0, 0, 0, 0))
        draw(Pen(img, k, w, h, paint))
        if fold is not None:
            a = np.asarray(img).copy()
            a[:, round(fold * k):, :3] = (a[:, round(fold * k):, :3] * 0.87).astype(np.uint8)
            img = Image.fromarray(a)
        if not rim:
            self.done[name] = shrink(img, SMOOTH)
            return
        shape, wide = img.getchannel("A"), None
        for i in range(32):
            dx, dy = round(rim * k * np.cos(i * np.pi / 16)), round(rim * k * np.sin(i * np.pi / 16))
            moved = Image.new("L", shape.size, 0)
            moved.paste(shape, (dx, dy))
            wide = moved if wide is None else ImageChops.lighter(wide, moved)
        out = Image.new("RGBA", img.size, (0, 0, 0, 0))
        out.paste(Image.new("RGBA", img.size, edge), (0, 0), wide)
        out.alpha_composite(img)
        self.done[name] = shrink(out, SMOOTH)

    def save(self, stem: str) -> None:
        room, x, y, tall, place = 2, 0, 0, 0, {}
        width = 1024
        for name, img in sorted(self.done.items(), key=lambda e: -e[1].height):
            if x + img.width > width:
                x, y, tall = 0, y + tall + room, 0
            place[name] = (x, y)
            x, tall = x + img.width + room, max(tall, img.height)
        sheet = Image.new("RGBA", (width, y + tall), (0, 0, 0, 0))
        for name, at in place.items():
            sheet.paste(self.done[name], at)
        sheet.save(OUT / f"{stem}@2x.png", optimize=True)
        (OUT / f"{stem}@2x.json").write_text(json.dumps({
            n: {"x": place[n][0], "y": place[n][1], "width": i.width, "height": i.height, "pixelRatio": SHARP}
            for n, i in sorted(self.done.items())}, separators=(",", ":")))


def shrink(img: Image.Image, by: int) -> Image.Image:
    """Smaller with clean see-through edges: no dark fringe where colour meets nothing."""
    a = np.asarray(img, dtype=np.float64)
    h, w = a.shape[0] // by, a.shape[1] // by
    a = a[:h * by, :w * by].reshape(h, by, w, by, 4)
    alpha = a[..., 3:].mean(axis=(1, 3))
    rgb = (a[..., :3] * a[..., 3:]).mean(axis=(1, 3)) / np.maximum(alpha, 1e-9)
    return Image.fromarray(np.dstack([rgb, alpha]).round().clip(0, 255).astype(np.uint8))


class Pen:
    def __init__(self, img: Image.Image, k: float, w: float, h: float, paint=None) -> None:
        self.d, self.k, self.w, self.h = ImageDraw.Draw(img), k, w, h
        self.paint = paint or (lambda c: c)

    def _wrap(self, x: float, y: float, reach: float):
        """A drawing that crosses the edge of a repeating pattern comes back in on the other side."""
        for dx in (-self.w, 0, self.w):
            for dy in (-self.h, 0, self.h):
                if -reach < x + dx < self.w + reach and -reach < y + dy < self.h + reach:
                    yield x + dx, y + dy

    def disc(self, x, y, r, fill, tile=False):
        for x, y in (self._wrap(x, y, r) if tile else [(x, y)]):
            self.d.ellipse([(x - r) * self.k, (y - r) * self.k, (x + r) * self.k, (y + r) * self.k], fill=fill)

    def box(self, x0, y0, x1, y1, fill, r=0.0):
        self.d.rounded_rectangle([x0 * self.k, y0 * self.k, x1 * self.k, y1 * self.k], r * self.k, fill=fill)

    def shape(self, pts, fill):
        self.d.polygon([(x * self.k, y * self.k) for x, y in pts], fill=fill)

    def line(self, pts, fill, width):
        p = [(x * self.k, y * self.k) for x, y in pts]
        self.d.line(p, fill=fill, width=round(width * self.k), joint="curve")
        r = width * self.k / 2
        for x, y in (p[0], p[-1]):
            self.d.ellipse([x - r, y - r, x + r, y + r], fill=fill)

    def dome(self, x, y, r, fill, tall=1.0, point=0.0):
        """Half a circle standing on y; a point on top makes it an onion."""
        self.d.pieslice([(x - r) * self.k, (y - r * tall) * self.k, (x + r) * self.k, (y + r * tall) * self.k], 180, 360, fill=fill)
        if point:
            self.shape([(x - r * 0.45, y - r * tall * 0.86), (x, y - r * tall - point), (x + r * 0.45, y - r * tall * 0.86)], fill)

    def arch(self, x, y, r, tall, fill=(0, 0, 0, 0)):
        """A doorway standing on y, cut right through unless it has a colour."""
        self.box(x - r, y - tall + r, x + r, y, fill)
        self.dome(x, y - tall + r + 0.02, r, fill)

    def bend(self, *corners, fill, steps=14):
        """A shape with curved sides: each corner is (x, y) or (bend x, bend y, x, y)."""
        pts = [corners[0]]
        for c in corners[1:]:
            if len(c) == 2:
                pts.append(c)
                continue
            (x0, y0), (cx, cy, x1, y1) = pts[-1], c
            for i in range(1, steps + 1):
                t = i / steps
                pts.append(((1 - t) ** 2 * x0 + 2 * t * (1 - t) * cx + t * t * x1, (1 - t) ** 2 * y0 + 2 * t * (1 - t) * cy + t * t * y1))
        self.shape(pts, fill)

    # -- the drawings themselves
    def tree(self, x, y, s, crown, shade, tile=True):
        """A round tree seen from above and a little to the side: a crown with its darker, flat side."""
        for x, y in self._wrap(x, y, s * 2) if tile else [(x, y)]:
            self.disc(x + s * 0.22, y + s * 0.30, s, shade)
            self.disc(x, y, s, crown)

    def fir(self, x, y, s, crown, shade, tile=True):
        for x, y in self._wrap(x, y, s * 2) if tile else [(x, y)]:
            self.shape([(x, y - s * 1.5), (x + s, y + s), (x - s, y + s)], crown)
            self.shape([(x, y - s * 1.5), (x + s, y + s), (x + s * 0.1, y + s)], shade)

    def wave(self, x, y, s, fill, width):
        for x, y in self._wrap(x, y, s * 3):
            pts = [(x + s * (i / 12 - 1) * 1.6, y - abs(np.sin(i / 24 * 2 * np.pi)) * s * 0.42) for i in range(25)]
            self.line(pts, fill, width)


def drawings(stem: str, k: dict[str, str]) -> None:
    s = Sheet()

    def woods(p: Pen):
        for x, y, r, kind in ((9, 11, 3.1, 0), (27, 7, 2.5, 0), (45, 15, 3.3, 1), (18, 27, 2.7, 1), (37, 31, 3.0, 0),
                              (55, 34, 2.6, 0), (7, 43, 2.8, 0), (26, 46, 3.3, 1), (46, 50, 2.8, 0), (13, 58, 2.4, 1),
                              (34, 61, 2.6, 0), (58, 60, 3.0, 1), (60, 5, 2.4, 1)):
            (p.fir if kind else p.tree)(x, y, r, k["crown"], k["shade"])
    s.add("woods", 64, 64, woods)

    def lawn(p: Pen):
        for x, y, r in ((14, 15, 2.7), (22, 20, 2.1), (58, 34, 2.9), (31, 60, 2.6), (70, 72, 2.4), (62, 77, 2.0), (76, 8, 2.2)):
            p.tree(x, y, r, k["crown"], k["shade"])
    s.add("lawn", 84, 84, lawn)

    def sea(p: Pen):
        for x, y, r in ((22, 24, 4.6), (78, 60, 5.2), (34, 92, 4.2), (104, 14, 4.2)):
            p.wave(x, y, r, k["wave"], 1.15)
    s.add("sea", 120, 120, sea)

    def shingle(p: Pen):
        rnd = np.random.default_rng(4)
        for i in range(22):
            x, y = (i % 5) * 9 + rnd.uniform(0, 7), (i // 5) * 9 + rnd.uniform(0, 7)
            p.disc(x, y, 0.62, k["grain"], tile=True)
    s.add("sand", 45, 45, shingle)

    def badge(paint):
        def draw(p: Pen):
            c = p.w / 2
            p.disc(c, c, c, k["badge_edge"])
            p.disc(c, c, c - 1.3, k["badge"])
            paint(p, c)
        return draw

    def train(p: Pen, c: float):
        p.box(c - 3.1, c - 4.2, c + 3.1, c + 2.3, k["sign"], 1.5)
        p.box(c - 2.0, c - 3.0, c + 2.0, c - 0.6, k["badge"], 0.6)
        p.disc(c - 1.5, c + 0.9, 0.62, k["badge"])
        p.disc(c + 1.5, c + 0.9, 0.62, k["badge"])
        p.line([(c - 1.7, c + 3.0), (c - 2.7, c + 4.5)], k["sign"], 0.95)
        p.line([(c + 1.7, c + 3.0), (c + 2.7, c + 4.5)], k["sign"], 0.95)
    s.add("train", 17, 17, badge(train))

    def plane(p: Pen, c: float):
        q = [(0, -5.4), (0.95, -4.0), (0.95, -1.5), (5.2, 1.5), (5.2, 2.8), (0.95, 1.5), (0.75, 3.7), (2.3, 4.9), (2.3, 5.8),
             (0, 5.1)]
        p.shape([(c + x, c + y) for x, y in q] + [(c - x, c + y) for x, y in reversed(q)], k["sign"])
    s.add("plane", 20, 20, badge(plane))

    def boat(p: Pen, c: float):
        p.shape([(c - 4.4, c + 1.0), (c + 4.4, c + 1.0), (c + 2.7, c + 4.0), (c - 2.7, c + 4.0)], k["sign"])
        p.shape([(c - 0.4, c - 4.8), (c - 0.4, c + 0.1), (c - 3.7, c + 0.1)], k["sign"])
        p.shape([(c + 0.5, c - 3.3), (c + 0.5, c + 0.1), (c + 3.0, c + 0.1)], k["sign"])
    s.add("boat", 17, 17, badge(boat))

    def columns(p: Pen, c: float):  # museums, theatres, galleries
        p.shape([(c, c - 4.9), (c + 4.4, c - 1.9), (c - 4.4, c - 1.9)], k["sign"])
        for dx in (-2.8, 0, 2.8):
            p.box(c + dx - 0.68, c - 1.3, c + dx + 0.68, c + 2.4, k["sign"])
        p.box(c - 4.2, c + 2.9, c + 4.2, c + 4.2, k["sign"], 0.4)
    s.add("columns", 17, 17, badge(columns))

    def fort(p: Pen, c: float):  # castles, forts, monuments
        p.box(c - 3.9, c - 1.6, c + 3.9, c + 4.0, k["sign"])
        for dx in (-3.9, -1.0, 1.9):
            p.box(c + dx, c - 3.9, c + dx + 2.0, c - 1.0, k["sign"])
        p.box(c - 1.05, c + 1.1, c + 1.05, c + 4.0, k["badge"], 0.9)
    s.add("fort", 17, 17, badge(fort))

    def star(p: Pen, c: float):  # sights
        pts = []
        for i in range(10):
            r, a = (5.0 if i % 2 == 0 else 2.25), np.pi * i / 5
            pts.append((c + r * np.sin(a), c + 0.3 - r * np.cos(a)))
        p.shape(pts, k["sign"])
    s.add("star", 17, 17, badge(star))

    def garden(p: Pen, c: float):
        p.box(c - 0.65, c + 0.5, c + 0.65, c + 4.6, k["leaf"], 0.5)
        p.disc(c, c - 1.6, 3.2, k["leaf"])
    s.add("garden", 17, 17, badge(garden))

    def peak(p: Pen):
        p.shape([(8, 1), (15.2, 13), (0.8, 13)], k["rock"])
        p.shape([(8, 1), (15.2, 13), (8.6, 13), (7.2, 8.4)], k["rock_shade"])
        p.shape([(8, 1), (10.7, 5.5), (9.1, 4.9), (8.0, 6.5), (6.9, 5.0), (5.3, 5.5)], k["snow"])
    s.add("peak", 16, 14, peak)

    def town(p: Pen):
        p.disc(4, 4, 4, k["dot_edge"])
        p.disc(4, 4, 2.5, k["dot"])
    s.add("town-dot", 8, 8, town)

    def capital(p: Pen):
        p.disc(6, 6, 6, k["dot_edge"])
        p.disc(6, 6, 4.6, k["dot"])
        p.disc(6, 6, 3.0, k["dot_edge"])
        p.disc(6, 6, 1.7, k["dot"])
    s.add("capital-dot", 12, 12, capital)

    for name, (fold, draw) in LANDMARKS.items():
        s.sticker(f"at-{name}", 34, 33, draw, k["tone"], k["rim"], fold)
    for name, draw in AT_SEA.items():
        s.sticker(f"sea-{name}", 34, 34, draw, k["sea_tone"], k["sea_rim"], None, rim=0.0)
    s.save(stem)


# ------------------------------------------------------------------------------------------------ landmarks
# Each stands on y = 31 in a 34 point square, middle x = 17. The number is where the paper is folded.
STONE, SAND, ROSE, BRICK, IRON = "#F1E2C6", "#E8C795", "#EFA79B", "#DE7F66", "#B98B6A"
WHITE, GREY, STEEL, SLATE, DARK = "#F0EFF3", "#C9D0DD", "#A9B6CB", "#7F8CA6", "#5C6680"
GOLD, LEAF, FERN, TEAL, SKY = "#F0BE58", "#7CC08A", "#5DA572", "#69B8AC", "#A5D3E8"
NONE = (0, 0, 0, 0)


def _eiffel(p):
    c = p.paint(IRON)
    p.bend((16.5, 3), (17.5, 3), (17.8, 14.5, 25, 31), (9, 31), (16.2, 14.5, 16.5, 3), fill=c)
    p.arch(17, 31.1, 3.4, 4.6)
    p.box(13.2, 21.4, 20.8, 22.7, p.paint(DARK), 0.3)
    p.box(14.9, 14.3, 19.1, 15.4, p.paint(DARK), 0.3)


def _clock(p):
    p.box(13.4, 11, 20.6, 31, p.paint(SAND))
    p.box(12.6, 9.6, 21.4, 18, p.paint(STONE), 0.4)
    p.shape([(13, 9.6), (17, 1.8), (21, 9.6)], p.paint(TEAL))
    p.disc(17, 13.8, 2.7, p.paint(WHITE))
    p.line([(17, 13.8), (17, 12.2)], p.paint(DARK), 0.6)
    p.line([(17, 13.8), (18.1, 14.3)], p.paint(DARK), 0.6)
    for x in (15, 17, 19):
        p.box(x - 0.35, 19.6, x + 0.35, 29.5, p.paint(IRON))


def _taj(p):
    w, d = p.paint(WHITE), p.paint(STEEL)
    for x in (4.6, 29.4):
        p.box(x - 0.9, 14, x + 0.9, 29, w)
        p.dome(x, 14, 1.2, w, 1.1, 0.8)
    p.box(9, 19, 25, 29, w)
    p.box(14.6, 16.4, 19.4, 19, w)
    p.disc(17, 13.6, 4.5, w)
    p.shape([(13.4, 11), (17, 4.4), (20.6, 11)], w)
    p.line([(17, 5), (17, 3)], p.paint(GOLD), 0.8)
    for x in (11.2, 22.8):
        p.dome(x, 19, 1.8, w, 1.2, 0.9)
        p.arch(x, 28.8, 1.1, 5, d)
    p.arch(17, 29, 2.7, 8.4, d)
    p.box(3, 28.8, 31, 31, p.paint(STONE), 0.4)


def _charminar(p):
    c = p.paint(STONE)
    p.box(9, 15.5, 25, 31, c)
    p.box(8.2, 13.6, 25.8, 15.6, p.paint(SAND), 0.4)
    p.arch(17, 31.1, 3.9, 12)
    for x in (8.2, 25.8):
        p.box(x - 1.5, 7, x + 1.5, 31, c)
        for y in (11, 17, 23):
            p.box(x - 2.1, y, x + 2.1, y + 1.1, p.paint(SAND), 0.4)
        p.dome(x, 7.1, 1.9, p.paint(TEAL), 1.2, 1.2)


def _gateway(p):
    c = p.paint(SAND)
    p.box(6, 14.5, 28, 31, c)
    p.box(5.2, 13.2, 28.8, 15, p.paint(IRON), 0.3)
    p.box(11.6, 11, 22.4, 13.4, c)
    p.dome(17, 11.1, 3.4, c, 0.9, 0.8)
    for x in (7.4, 12.4, 21.6, 26.6):
        p.box(x - 0.9, 9.6, x + 0.9, 13.4, c)
        p.dome(x, 9.7, 1.2, p.paint(BRICK), 1.2, 0.8)
    p.arch(17, 31.1, 3.4, 12.6)
    p.arch(9, 31.1, 1.4, 7.4)
    p.arch(25, 31.1, 1.4, 7.4)


def _india_gate(p):
    c = p.paint(SAND)
    p.box(9, 9, 25, 31, c)
    p.box(7.8, 11, 26.2, 12.8, p.paint(IRON), 0.3)
    p.box(11, 6.4, 23, 9.2, c)
    p.dome(17, 6.6, 2.6, p.paint(BRICK), 0.8)
    p.arch(17, 31.1, 4, 14.8)


def _jaipur(p):
    r, w = p.paint(ROSE), p.paint(WHITE)
    for x0, x1, y in ((4, 30, 23), (7, 27, 17.6), (10.4, 23.6, 12.4), (13.8, 20.2, 7.8)):
        p.box(x0, y, x1, 31, r)
        n = round((x1 - x0) / 3.3)
        for i in range(n):
            x = x0 + (i + 0.5) * (x1 - x0) / n
            p.dome(x, y + 0.1, (x1 - x0) / n * 0.46, r, 1.1)
            p.arch(x, y + 4.4, 0.85, 3.1, w)
    p.arch(17, 31.1, 1.8, 4.2, p.paint(BRICK))


def _golden_temple(p):
    g = p.paint(GOLD)
    p.box(7.6, 15.6, 26.4, 28, g)
    p.box(6.8, 14.2, 27.2, 16, p.paint(SAND), 0.3)
    p.dome(17, 14.3, 4.2, g, 1.15, 2)
    for x in (8.8, 25.2):
        p.dome(x, 14.3, 1.7, g, 1.2, 1)
    for x in (11.2, 17, 22.8):
        p.arch(x, 28, 1.7, 7.4, p.paint(BRICK))
    p.box(3, 28, 31, 31, p.paint(SKY), 0.6)


def _gopuram(p):
    tones = (BRICK, GOLD, TEAL, ROSE, SAND)
    for i, t in enumerate(tones):
        y, half = 25 - i * 4.3, 10 - i * 1.55
        p.shape([(17 - half, y + 0.1), (17 - half + 1.1, y - 4.3), (17 + half - 1.1, y - 4.3), (17 + half, y + 0.1)], p.paint(t))
        for j in range(5 - i // 2):
            n = 5 - i // 2
            p.box(17 - half + 2 + (j + 0.5) * (2 * half - 4) / n - 0.55, y - 3, 17 - half + 2 + (j + 0.5) * (2 * half - 4) / n + 0.55, y - 0.9, p.paint(WHITE), 0.4)
    p.box(13, 1.6, 21, 3.8, p.paint(GOLD), 1.1)
    p.box(6, 25, 28, 31, p.paint(STONE))
    p.arch(17, 31.1, 2.4, 5)


def _soudha(p):
    c = p.paint(WHITE)
    p.box(4, 17, 30, 28, c)
    p.box(3.4, 15.6, 30.6, 17.4, p.paint(GREY), 0.3)
    p.box(11.4, 12.4, 22.6, 28, c)
    p.dome(17, 12.6, 4.2, p.paint(TEAL), 1.1, 1.8)
    for x in (5.8, 28.2):
        p.dome(x, 15.7, 1.7, p.paint(TEAL), 1.1, 0.8)
    for x in (6.4, 9.2, 13.4, 15.8, 18.2, 20.6, 24.8, 27.6):
        p.box(x - 0.6, 18.6, x + 0.6, 28, p.paint(STEEL), 0.5)
    p.box(5, 27.8, 29, 29.4, p.paint(GREY))
    p.box(2.6, 29.3, 31.4, 31, p.paint(STONE))


def _bridge(p):
    c = p.paint(STEEL)
    for a, b in (((1.5, 23), (9, 9)), ((9, 9), (17, 17.6)), ((17, 17.6), (25, 9)), ((25, 9), (32.5, 23))):
        p.line([a, b], c, 1.3)
    for x in (5.2, 9, 13, 17, 21, 25, 28.8):
        top = 23 - abs(23 - 9) * (1 - abs(((x - 9) if x < 17 else (x - 25)) / 7.6)) if x not in (13, 17, 21) else (13.2 if x != 17 else 17.6)
        p.line([(x, top), (x, 23.4)], c, 0.7)
    p.box(1, 22.6, 33, 24.6, p.paint(SLATE), 0.4)
    for x in (9, 25):
        p.box(x - 1.1, 8, x + 1.1, 30, c, 0.4)
        p.box(x - 2, 28.6, x + 2, 31, p.paint(SAND), 0.4)


def _palm(p):
    p.bend((3, 31), (17, 25.6, 31, 31), fill=p.paint(SAND))
    p.bend((15.2, 29.5), (15.6, 20, 18.6, 12.4), (20.2, 13), (18.2, 21, 18.2, 29.5), fill=p.paint(IRON))
    a, b = p.paint(LEAF), p.paint(FERN)
    p.bend((19.4, 12), (12, 5, 5.4, 11.6), (12.6, 10.4, 19.4, 13.6), fill=b)
    p.bend((19.4, 12), (27, 5.4, 32, 13), (26, 10.6, 19.4, 13.6), fill=b)
    p.bend((19.2, 12.4), (11, 11.6, 9, 20), (14, 14.6, 19.8, 14), fill=a)
    p.bend((19.2, 12.4), (27.6, 13, 28, 21), (24, 15.6, 18.8, 14), fill=a)
    p.bend((18.4, 13), (15.4, 5, 19.6, 2.4), (22.4, 7, 20.6, 13), fill=a)
    p.disc(18.6, 14.4, 1.1, p.paint(BRICK))
    p.disc(20.8, 14.6, 1.1, p.paint(BRICK))


def _houseboat(p):
    p.bend((1.6, 21.4), (6, 28.4, 10, 29), (24, 29), (28.4, 28.4, 32.4, 21), (27, 24.6, 24, 24.6), (10, 24.6), (6, 24.6, 1.6, 21.4), fill=p.paint(IRON))
    p.bend((7, 24.8), (6.6, 14, 14, 13.4), (21, 13.4), (27.6, 14, 27, 24.8), fill=p.paint(SAND))
    for x in (11, 16.6, 22.2):
        p.arch(x, 24.8, 1.7, 6, p.paint(DARK))
    p.line([(3, 30.6), (31, 30.6)], p.paint(SKY), 1.1)


def _pyramids(p):
    for x, y, h in ((25.4, 31, 9), (8, 31, 11.5), (17, 31, 20)):
        p.shape([(x, y - h), (x + h * 0.78, y), (x - h * 0.78, y)], p.paint(SAND))
        p.shape([(x, y - h), (x + h * 0.78, y), (x + h * 0.2, y)], p.paint("#CFA871"))


def _colosseum(p):
    p.bend((3, 31), (3, 14), (10, 9.8, 17, 9.8), (20, 9.8, 22, 10.4), (22.8, 16), (27, 17), (31, 18.4), (31, 31), fill=p.paint(SAND))
    for y, xs in ((29.6, (6, 10.4, 14.8, 19.2, 23.6, 28)), (23.2, (6, 10.4, 14.8, 19.2, 23.6, 28)), (16.6, (6.2, 10.6, 15, 19.4))):
        for x in xs:
            p.arch(x, y, 1.25, 4.4, p.paint(IRON))


def _skyscraper(p):
    c = p.paint(GREY)
    for x0, y, x1 in ((9.6, 20, 24.4), (11.6, 13, 22.4), (13.6, 8.4, 20.4)):
        p.box(x0, y, x1, 31, c)
    p.shape([(15, 8.6), (16.6, 1.6), (17.4, 1.6), (19, 8.6)], p.paint(STEEL))
    for x in (12.4, 14.7, 17, 19.3, 21.6):
        p.box(x - 0.45, 14.6 if 13 < x < 21 else 21.6, x + 0.45, 29.6, p.paint(SLATE))


def _golden_gate(p):
    c = p.paint(BRICK)
    pts = [(10 + 14 * i / 20, 9 + 12.4 * (1 - (2 * i / 20 - 1) ** 2)) for i in range(21)]
    p.line(pts, c, 0.9)
    p.line([(10, 9), (1.6, 22)], c, 0.9)
    p.line([(24, 9), (32.4, 22)], c, 0.9)
    for x, y in pts[2:-1:2]:
        p.line([(x, y), (x, 23)], c, 0.4)
    for x in (10, 24):
        p.box(x - 1.3, 6.4, x + 1.3, 30, c, 0.3)
        for y in (9.4, 14.4):
            p.box(x - 0.45, y, x + 0.45, y + 2.8, p.paint(WHITE))
    p.box(1, 22, 33, 24, c, 0.3)
    p.bend((1, 31), (9, 27.6, 17, 29.4), (25, 31, 33, 28.6), (33, 31), fill=p.paint(SKY))


def _opera(p):
    w, d = p.paint(WHITE), p.paint(GREY)
    for x, h, r in ((25, 12, 7), (19, 17, 8.4), (11.6, 20, 9.4)):
        p.bend((x - r * 0.62, 27), (x - r * 0.6, 27 - h * 0.7, x + r * 0.34, 27 - h), (x + r * 0.62, 27 - h * 0.4, x + r * 0.44, 27), fill=w)
        p.bend((x + r * 0.34, 27 - h), (x + r * 0.62, 27 - h * 0.4, x + r * 0.44, 27), (x + r * 0.04, 27), (x + r * 0.2, 27 - h * 0.5, x + r * 0.34, 27 - h), fill=d)
    p.box(2.4, 26.6, 31.6, 29.4, p.paint(SAND), 0.4)
    p.box(2.4, 29.2, 31.6, 31, p.paint(SKY), 0.4)


def _torii(p):
    c = p.paint(BRICK)
    p.shape([(9.4, 11), (12, 11), (11.4, 31), (8, 31)], c)
    p.shape([(24.6, 11), (22, 11), (22.6, 31), (26, 31)], c)
    p.box(6.4, 14.4, 27.6, 16.6, c, 0.2)
    p.box(16, 10, 18, 15, c)
    p.bend((3.4, 6), (17, 10.4, 30.6, 6), (29.6, 10), (17, 12.6, 4.4, 10), fill=c)
    p.bend((3, 4.8), (17, 9, 31, 4.8), (30.6, 6.6), (17, 10.8, 3.4, 6.6), fill=p.paint(DARK))


def _fuji(p):
    p.bend((1.6, 31), (11, 24, 13.6, 11), (20.4, 11), (23, 24, 32.4, 31), fill=p.paint(SLATE))
    p.bend((11.7, 18), (13, 14.6, 13.6, 11), (20.4, 11), (21, 14.6, 22.3, 18), (20, 20.4), (18.4, 17.6), (16.6, 21), (14.6, 17.8), fill=p.paint(WHITE))


def _burj(p):
    c = p.paint(STEEL)
    p.shape([(16.5, 7), (17, 0.9), (17.5, 7)], c)
    for x0, y, x1 in ((16, 6.4, 18), (15, 10.4, 18.8), (14.2, 14.4, 19.8), (13.2, 18.4, 20.8), (12, 22.6, 22), (10.6, 26.6, 23.4)):
        p.box(x0, y, x1, 31, c, 0.5)
    for x in (15.4, 17, 18.6):
        p.box(x - 0.3, 19.6, x + 0.3, 30, p.paint(SKY))


def _petronas(p):
    for x in (10.6, 23.4):
        p.shape([(x - 0.5, 6), (x, 1), (x + 0.5, 6)], p.paint(STEEL))
        for r, y in ((1.5, 5.6), (2.6, 8.6), (3.6, 12.6), (4.4, 17.4)):
            p.box(x - r, y, x + r, 31, p.paint(GREY), 0.6)
        for y in (14.6, 18.6, 22.6, 26.6):
            p.box(x - 3.2, y, x + 3.2, y + 1, p.paint(SLATE), 0.3)
    p.box(13, 19.4, 21, 21, p.paint(SLATE), 0.2)


def _marina(p):
    for x in (7.4, 17, 26.6):
        p.shape([(x - 2, 10.6), (x + 2, 10.6), (x + 3.4, 31), (x - 3.4, 31)], p.paint(GREY))
        p.shape([(x, 12), (x + 0.4, 12), (x + 0.9, 30), (x - 0.9, 30)], p.paint(STEEL))
    p.bend((1.6, 7), (17, 9, 33, 5.4), (31, 11, 26, 11), (6, 11), (3, 11, 1.6, 7), fill=p.paint(SAND))
    for x in (9, 14, 19, 24):
        p.disc(x, 6.6, 1.3, p.paint(LEAF))


def _wat(p):
    c = p.paint(GOLD)
    for x, h, r in ((7.4, 12, 3.6), (26.6, 12, 3.6), (17, 25, 6)):
        p.bend((x - r, 29), (x - r * 0.55, 29 - h * 0.45, x - r * 0.3, 29 - h * 0.6), (x, 29 - h * 0.76, x, 29 - h - 1.6), (x, 29 - h * 0.76, x + r * 0.3, 29 - h * 0.6),
               (x + r * 0.55, 29 - h * 0.45, x + r, 29), fill=c)
        for t in (0.16, 0.34, 0.52):
            half = r * (1 - t * 1.16)
            p.box(x - half, 29 - h * t - 0.6, x + half, 29 - h * t + 0.5, p.paint(BRICK), 0.4)
    p.box(3, 28.6, 31, 31, p.paint(STONE), 0.4)


def _bali(p):
    for m in (-1, 1):
        steps = ((1.8, 4.6), (4.2, 9), (6.4, 14), (8.6, 19.4), (11, 24.6), (13.2, 28.4))
        x0 = 17 + m * 1.8
        pts, last = [(x0, 31), (x0, 2.6)], 2.6
        for w, y in steps:
            pts += [(17 + m * w + m * 1.2, last + 2), (17 + m * w + m * 1.2, y)] if w > 1.8 else [(17 + m * 3, y)]
            last = y - 2
        pts += [(17 + m * 14.4, 31)]
        p.shape(pts, p.paint(BRICK))
        for w, y in steps[1:]:
            a, b = sorted((x0, 17 + m * (w + 2)))
            p.box(a, y, b, y + 1.1, p.paint(STONE), 0.2)


def _sagrada(p):
    c = p.paint(SAND)
    for x, top, r in ((8, 11, 2.2), (26, 11, 2.2), (13.2, 5, 2.5), (20.8, 5, 2.5)):
        p.bend((x - r, 31), (x - r, 18, x - 0.3, top), (x + 0.3, top), (x + r, 18, x + r, 31), fill=c)
        p.disc(x, top - 0.4, 0.95, p.paint(BRICK))
        for y in (17, 20.4, 23.8):
            p.box(x - 0.45, y, x + 0.45, y + 2, p.paint(IRON), 0.4)
    p.shape([(9.6, 31), (17, 20), (24.4, 31)], p.paint(STONE))
    p.arch(17, 31.1, 1.7, 4.6, p.paint(IRON))


def _sophia(p):
    c = p.paint(ROSE)
    for x in (4.4, 29.6):
        p.box(x - 0.8, 9, x + 0.8, 31, p.paint(STONE))
        p.shape([(x - 1, 9.2), (x, 3.4), (x + 1, 9.2)], p.paint(SLATE))
        p.box(x - 1.3, 14, x + 1.3, 15, p.paint(STONE))
    p.box(7.4, 20, 26.6, 31, c)
    p.dome(9.8, 20.2, 3, p.paint(STEEL), 0.9)
    p.dome(24.2, 20.2, 3, p.paint(STEEL), 0.9)
    p.box(10.8, 15.4, 23.2, 21, c)
    p.dome(17, 15.6, 6.2, p.paint(STEEL), 0.95)
    p.line([(17, 9.8), (17, 7)], p.paint(GOLD), 0.8)
    for x in (12.4, 14.7, 17, 19.3, 21.6):
        p.arch(x, 19, 0.6, 2.2, p.paint(WHITE))
    for x in (11, 17, 23):
        p.arch(x, 31.1, 1.6, 6, p.paint(BRICK))


def _rio(p):
    w = p.paint(WHITE)
    p.bend((3, 31), (9, 20.4, 17, 20.4), (25, 20.4, 31, 31), fill=p.paint(LEAF))
    p.box(14.6, 19.4, 19.4, 22.4, p.paint(GREY))
    p.bend((14.8, 19.8), (15.4, 13, 15, 9), (19, 9), (18.6, 13, 19.2, 19.8), fill=w)
    p.shape([(4.6, 8.2), (15, 7.4), (19, 7.4), (29.4, 8.2), (29.4, 9.6), (19.4, 11.6), (14.6, 11.6), (4.6, 9.6)], w)
    p.disc(17, 5.2, 1.7, w)


def _brandenburg(p):
    c = p.paint(STONE)
    p.box(4.4, 13, 29.6, 17, c)
    p.box(3.6, 16, 30.4, 17.6, p.paint(SAND), 0.3)
    for x in (5.9, 10.4, 14.6, 19.4, 23.6, 28.1):
        p.box(x - 1.1, 17.4, x + 1.1, 29.4, c)
    p.box(3.6, 29, 30.4, 31, p.paint(SAND), 0.3)
    p.box(12, 10.6, 22, 13.2, c)
    for x in (13.4, 15.8, 18.2, 20.6):
        p.dome(x, 10.8, 1.1, p.paint(TEAL), 2.2)


def _windmill(p):
    p.shape([(13, 13), (21, 13), (23.6, 31), (10.4, 31)], p.paint(BRICK))
    p.dome(17, 13.2, 4.2, p.paint(DARK), 0.95)
    p.arch(17, 31.1, 1.6, 4.4, p.paint(WHITE))
    p.box(9.4, 21.6, 24.6, 22.8, p.paint(WHITE), 0.3)
    for a in range(4):
        t = np.pi / 4 + a * np.pi / 2
        ux, uy = np.cos(t), np.sin(t)
        q = [(1.6, -0.3), (12.4, -0.3), (12.4, 2.3), (3.2, 2.3)]
        p.shape([(17 + ux * a1 - uy * b1, 12.4 + uy * a1 + ux * b1) for a1, b1 in q], p.paint(STONE))
        p.line([(17, 12.4), (17 + ux * 12.6, 12.4 + uy * 12.6)], p.paint(IRON), 0.8)
    p.disc(17, 12.4, 1.2, p.paint(DARK))


def _parthenon(p):
    c = p.paint(WHITE)
    p.shape([(17, 7), (30.4, 13.4), (3.6, 13.4)], c)
    p.shape([(17, 9), (25.6, 13), (8.4, 13)], p.paint(STEEL))
    p.box(4, 13.4, 30, 16, c)
    for x in (5.8, 10.3, 14.8, 19.2, 23.7, 28.2):
        p.box(x - 1.2, 15.8, x + 1.2, 28, c)
    p.box(3.4, 27.8, 30.6, 29.4, p.paint(GREY))
    p.box(2.2, 29.2, 31.8, 31, p.paint(STONE))


def _great_wall(p):
    p.bend((1, 31), (1, 25), (9, 20, 17, 25), (25, 30, 33, 21), (33, 31), fill=p.paint(LEAF))
    p.bend((1, 26), (1, 21), (9, 16.6, 13, 19), (13, 24.6), (8, 22.6, 1, 26), fill=p.paint(SAND))
    p.bend((21, 26.6), (21, 21.6), (27, 23, 33, 15.6), (33, 21), (27, 28.6, 21, 26.6), fill=p.paint(SAND))
    p.box(11, 11, 23, 28, p.paint(STONE))
    for x in (10.4, 13.9, 17.4, 20.9):
        p.box(x, 8, x + 2.3, 11.2, p.paint(STONE))
    p.box(10.4, 10.8, 23.2, 12.4, p.paint(SAND))
    for x in (13.8, 17, 20.2):
        p.arch(x, 19, 1.05, 3.8, p.paint(DARK))
    p.arch(17, 28, 1.7, 5, p.paint(DARK))


def _acacia(p):
    p.bend((2, 31), (17, 27.4, 32, 31), fill=p.paint(SAND))
    p.bend((16, 30), (16.8, 22, 11, 15.6), (12.6, 15), (17, 19, 17.4, 22), (18, 18, 23, 14.6), (24.4, 15.4), (18.6, 21, 18.8, 30), fill=p.paint(IRON))
    p.bend((2.6, 15.6), (8, 6.4, 18, 7), (28, 6.6, 31.6, 14.6), (24, 17.4, 17, 15.4), (10, 17.6, 2.6, 15.6), fill=p.paint(FERN))
    p.bend((6, 12), (12, 7, 20, 8.6), (16, 12.6, 6, 12), fill=p.paint(LEAF))


def _pagoda(p):
    for y, w in ((25.6, 11), (19.6, 9.2), (13.8, 7.4), (8.2, 5.6)):
        p.box(17 - w * 0.62, y, 17 + w * 0.62, y + 5.4, p.paint(STONE))
        p.box(16, y + 1.6, 18, y + 5, p.paint(BRICK), 0.3)
        p.bend((17 - w - 1.6, y - 0.4), (17 - w * 0.6, y - 0.6, 17 - w * 0.5, y - 3), (17 + w * 0.5, y - 3), (17 + w * 0.6, y - 0.6, 17 + w + 1.6, y - 0.4), (17 + w, y + 1), (17 - w, y + 1),
               fill=p.paint(DARK if y > 10 else BRICK))
    p.line([(17, 5.6), (17, 1.8)], p.paint(GOLD), 1)


def _tower(p):
    p.shape([(16.4, 9), (17, 0.9), (17.6, 9)], p.paint(STEEL))
    p.bend((15.9, 9), (18.1, 9), (18.2, 24, 21.4, 31), (12.6, 31), (15.8, 24, 15.9, 9), fill=p.paint(GREY))
    p.bend((12.2, 11.6), (14, 8.6, 17, 8.6), (20, 8.6, 21.8, 11.6), (20.4, 14.6), (13.6, 14.6), fill=p.paint(BRICK))
    p.box(12.8, 11, 21.2, 12.2, p.paint(WHITE))


def _step_pyramid(p):
    for i in range(6):
        half = 14 - i * 1.95
        p.box(17 - half, 28 - i * 3, 17 + half, 31, p.paint(STONE if i % 2 else SAND))
    p.box(13, 8.4, 21, 14, p.paint(STONE))
    p.arch(17, 13.4, 1.4, 3.8, p.paint(DARK))
    p.shape([(15.4, 13.2), (18.6, 13.2), (20, 31), (14, 31)], p.paint(IRON))


def _table_mountain(p):
    p.bend((1.4, 31), (4.6, 24, 6.4, 15), (9, 13), (25.6, 13), (28, 15.4), (29.6, 24, 32.6, 31), fill=p.paint(SLATE))
    p.bend((1.4, 31), (4, 27, 5, 23), (17, 26.6, 29.6, 24), (30.6, 28, 32.6, 31), fill=p.paint(LEAF))
    p.bend((8, 12.6), (12, 9.6, 17, 11.4), (23, 8.4, 26.6, 12.6), (24, 15, 17, 14.2), (11, 15.4, 8, 12.6), fill=p.paint(WHITE))


def _stupa(p):
    p.box(3, 27.4, 31, 31, p.paint(STONE), 0.4)
    p.dome(17, 27.6, 11.4, p.paint(WHITE), 0.9)
    p.box(13, 13.6, 21, 18.6, p.paint(GOLD), 0.4)
    p.disc(15, 15.9, 0.8, p.paint(DARK))
    p.disc(19, 15.9, 0.8, p.paint(DARK))
    p.shape([(13.8, 13.8), (17, 3.4), (20.2, 13.8)], p.paint(GOLD))
    for y, half in ((11.4, 2.5), (9, 1.8)):
        p.box(17 - half, y, 17 + half, y + 0.7, p.paint(IRON))
    p.box(5.8, 24.6, 28.2, 25.8, p.paint(GOLD))


def _basil(p):
    for x, top, r, body, cap in ((7.4, 15, 2.8, ROSE, TEAL), (26.6, 15, 2.8, ROSE, GOLD), (12, 11.6, 2.8, STONE, LEAF), (22, 11.6, 2.8, STONE, BRICK), (17, 8, 3.1, BRICK, SKY)):
        p.box(x - r * 0.74, top, x + r * 0.74, 31, p.paint(body))
        p.disc(x, top - 1, r, p.paint(cap))
        p.shape([(x - r * 0.8, top - 2.4), (x, top - r * 2.1), (x + r * 0.8, top - 2.4)], p.paint(cap))
    p.box(5, 25, 29, 31, p.paint(BRICK))
    for x in (9, 14.4, 19.6, 25):
        p.arch(x, 31.1, 1.5, 4.2, p.paint(WHITE))


def _minaret(p):
    p.box(12, 12, 22, 31, p.paint(ROSE))
    p.box(11.2, 10.4, 22.8, 12.4, p.paint(SAND), 0.3)
    p.box(14.4, 6.6, 19.6, 10.6, p.paint(ROSE))
    p.dome(17, 6.8, 2.2, p.paint(SAND), 1.0)
    p.line([(17, 4.8), (17, 2)], p.paint(GOLD), 0.9)
    for x in (14.6, 19.4):
        p.arch(x, 20, 1.3, 5, p.paint(BRICK))
    p.arch(17, 31.1, 2, 6.6, p.paint(TEAL))


def _obelisk(p):
    p.shape([(14.8, 7.4), (17, 3), (19.2, 7.4), (20.6, 28), (13.4, 28)], p.paint(WHITE))
    p.box(10.6, 27.6, 23.4, 31, p.paint(STONE), 0.3)
    p.box(16.3, 9.6, 17.7, 11.4, p.paint(DARK), 0.4)


LANDMARKS = {
    "eiffel": (17, _eiffel), "clock": (17, _clock), "taj": (17, _taj), "charminar": (17, _charminar), "gateway": (17, _gateway),
    "india-gate": (17, _india_gate), "jaipur": (17, _jaipur), "golden-temple": (17, _golden_temple), "gopuram": (17, _gopuram),
    "soudha": (17, _soudha), "bridge": (None, _bridge), "palm": (None, _palm), "houseboat": (None, _houseboat),
    "pyramids": (None, _pyramids), "colosseum": (17, _colosseum), "skyscraper": (17, _skyscraper), "golden-gate": (None, _golden_gate),
    "opera": (None, _opera), "torii": (17, _torii), "fuji": (17, _fuji), "burj": (17, _burj), "petronas": (None, _petronas),
    "marina": (None, _marina), "wat": (17, _wat), "bali": (17, _bali), "sagrada": (17, _sagrada), "sophia": (17, _sophia),
    "rio": (17, _rio), "brandenburg": (17, _brandenburg), "windmill": (None, _windmill), "parthenon": (17, _parthenon),
    "great-wall": (None, _great_wall), "acacia": (None, _acacia), "pagoda": (17, _pagoda), "tower": (17, _tower),
    "step-pyramid": (17, _step_pyramid), "table-mountain": (None, _table_mountain), "stupa": (17, _stupa), "basil": (None, _basil),
    "minaret": (17, _minaret), "obelisk": (17, _obelisk),
}


# out at sea: only two tones, so they stay part of the water
def _whale(p):
    b, d = p.paint("a"), p.paint("b")
    p.bend((3.4, 19), (4, 11.6, 13, 11.6), (22, 11.6, 25.4, 18), (26.6, 16.4, 26.4, 13.4), (22.6, 12.6, 22.6, 8.6), (26, 8.4, 27.6, 11), (29, 8.2, 32.6, 8.4), (32.8, 12.4, 29.2, 13.6),
           (29.6, 22.4, 21, 24), (6.4, 25, 3.4, 19), fill=b)
    p.bend((3.6, 20), (10, 22.6, 17, 21.4), (14, 24.6, 9, 23.8), (4.6, 22.8, 3.6, 20), fill=d)
    p.disc(8.6, 17.4, 0.85, d)
    p.line([(12, 10), (12, 6.6)], b, 0.9)
    p.line([(12, 7), (9.8, 5)], b, 0.9)
    p.line([(12, 7), (14.2, 5)], b, 0.9)


def _sail(p):
    b, d = p.paint("a"), p.paint("b")
    p.bend((16.2, 4), (16.2, 21), (5.6, 21), (13, 14, 16.2, 4), fill=d)
    p.bend((17.8, 7), (26, 13, 27, 21), (17.8, 21), fill=b)
    p.bend((4.6, 22.6), (29.6, 22.6), (27.4, 28, 24, 28), (10.4, 28), (6.4, 27.4, 4.6, 22.6), fill=d)
    p.line([(3, 30.4), (10, 30.4)], b, 1)
    p.line([(14, 31.2), (24, 31.2)], b, 1)


def _compass(p):
    b, d = p.paint("a"), p.paint("b")
    for r in (13.4, 12.6):
        p.disc(17, 17, r, b if r > 13 else NONE)
    for i, reach in enumerate((15.4, 8.6) * 4):
        t = i * np.pi / 4
        tip = (17 + reach * np.sin(t), 17 - reach * np.cos(t))
        for side, c in ((-1, d), (1, b)):
            u = t + side * np.pi / 8
            p.shape([(17, 17), tip, (17 + 3.6 * np.sin(u), 17 - 3.6 * np.cos(u))], c)


AT_SEA = {"whale": _whale, "sail": _sail, "compass": _compass}


def _after_dark(c):
    """The same paper by lamplight: darker and bluer."""
    if not isinstance(c, str):
        return c
    r, g, b = (int(c[i:i + 2], 16) for i in (1, 3, 5))
    return "#%02X%02X%02X" % (round(r * 0.70 + 8), round(g * 0.70 + 10), round(b * 0.70 + 20))


DAY = dict(crown="#8ECB9B", shade="#74B685", wave="#74C1CE", grain="#E3CD93", badge="#FFFFFF", badge_edge="#CBD1DB",
           sign="#6A7389", leaf="#4FA56C", rock="#B4B9C9", rock_shade="#979EB3", snow="#FFFFFF", dot="#22242E", dot_edge="#FFFFFF",
           tone=lambda c: c, rim="#FFFFFF", sea_tone=lambda c: {"a": "#7FC8D4", "b": "#62B3C2"}[c], sea_rim="#FFFFFF")
NIGHT = dict(crown="#24504A", shade="#1B403B", wave="#1F5366", grain="#4B4738", badge="#262C3A", badge_edge="#10131B",
             sign="#AAB4C6", leaf="#7FC79A", rock="#4A5468", rock_shade="#384154", snow="#CBD5E2", dot="#F3EFE6", dot_edge="#10131B",
             tone=_after_dark, rim="#0F1219", sea_tone=lambda c: {"a": "#1B4A5D", "b": "#276077"}[c], sea_rim="#0F1219")

if __name__ == "__main__":
    if "--drawings" not in sys.argv:  # the letters take the time and hardly ever change
        shutil.rmtree(OUT / "letters", ignore_errors=True)
        with ThreadPoolExecutor() as pool:
            for line in pool.map(one_range, [(n, f, r) for n, f in LETTERS.items() for r in RANGES]):
                print(line)
    drawings("day", DAY)
    drawings("night", NIGHT)
    # the app copies all this out once; the stamp tells it when there is something new
    mark = hashlib.sha1()
    for f in sorted(OUT.rglob("*")):
        if f.is_file() and f.name != "stamp.txt":
            mark.update(f.relative_to(OUT).as_posix().encode() + f.read_bytes())
    (OUT / "stamp.txt").write_text(mark.hexdigest()[:12])
    print("drawings", sum(f.stat().st_size for f in OUT.glob("*@2x*")) // 1024, "KB; all", sum(
        f.stat().st_size for f in OUT.rglob("*") if f.is_file()) // 1024, "KB")
