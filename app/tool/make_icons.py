"""Draws Spotlist's app icon, launch image and Android icon layers: a white pin on flat mint. No gradients.

Run from the app folder:  python3 tool/make_icons.py
"""
from pathlib import Path

from PIL import Image, ImageDraw

MINT = (0x12, 0xB8, 0x86)
WHITE = (255, 255, 255)
SS = 4  # draw big, then shrink, for smooth edges
APP = Path(__file__).resolve().parent.parent


def bezier(p0, p1, p2, p3, n=40):
    out = []
    for i in range(1, n + 1):
        t = i / n
        u = 1 - t
        out.append((
            u**3 * p0[0] + 3 * u * u * t * p1[0] + 3 * u * t * t * p2[0] + t**3 * p3[0],
            u**3 * p0[1] + 3 * u * u * t * p1[1] + 3 * u * t * t * p2[1] + t**3 * p3[1],
        ))
    return out


# The same pin as res/drawable/ic_launcher_foreground.xml, on a 24-unit grid.
PIN = [(12, 2)]
PIN += bezier((12, 2), (8.13, 2), (5, 5.13), (5, 9))
PIN += bezier((5, 9), (5, 14.25), (12, 22), (12, 22))
PIN += bezier((12, 22), (12, 22), (19, 14.25), (19, 9))
PIN += bezier((19, 9), (19, 5.13), (15.87, 2), (12, 2))


def tile(size, *, bg=MINT, radius=0.0, pin_width=0.34, transparent=False):
    """A square of `size` px: flat background (rounded by `radius` x size), pin `pin_width` x size wide."""
    S = size * SS
    img = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    if not transparent:
        if radius:
            d.rounded_rectangle([0, 0, S - 1, S - 1], radius=radius * S, fill=bg + (255,))
        else:
            d.rectangle([0, 0, S, S], fill=bg + (255,))
    k = S * pin_width / 14  # the pin is 14 units wide
    pts = [(S / 2 + (x - 12) * k, S / 2 + (y - 12) * k) for x, y in PIN]
    d.polygon(pts, fill=WHITE + (255,))
    cx, cy, r = S / 2, S / 2 + (9 - 12) * k, 2.7 * k
    hole = bg + (255,) if not transparent else (0, 0, 0, 0)
    d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=hole)
    return img.resize((size, size), Image.LANCZOS)


def save(img, path, rgb=False):
    path = APP / path
    (img.convert("RGB") if rgb else img).save(path)
    print("wrote", path.relative_to(APP), img.size)


ios = APP / "ios/Runner/Assets.xcassets/AppIcon.appiconset"
for f in sorted(ios.glob("Icon-App-*.png")):
    n = Image.open(f).size[0]
    save(tile(n), f.relative_to(APP), rgb=True)  # iOS masks the corners itself; no alpha allowed

launch = APP / "ios/Runner/Assets.xcassets/LaunchImage.imageset"
for f in sorted(launch.glob("LaunchImage*.png")):
    n = Image.open(f).size[0]
    save(tile(n, radius=0.225, pin_width=0.4), f.relative_to(APP))

res = APP / "android/app/src/main/res"
for dpi in sorted(res.glob("mipmap-*dpi")):
    for name in ("ic_launcher.png", "ic_launcher_background.png", "ic_launcher_foreground.png", "launch_image.png"):
        f = dpi / name
        if not f.exists():
            continue
        n = Image.open(f).size[0]
        if name == "ic_launcher.png":
            img = tile(n, radius=0.225, pin_width=0.4)
        elif name == "ic_launcher_background.png":
            save(Image.new("RGB", (n, n), MINT), f.relative_to(APP))
            continue
        elif name == "ic_launcher_foreground.png":
            # the adaptive icon's safe zone is the middle 66%; match the vector (2.2 x 14 / 108 wide)
            img = tile(n, pin_width=2.2 * 14 / 108, transparent=True)
        else:
            img = tile(n, radius=0.225, pin_width=0.4)
        save(img, f.relative_to(APP))
