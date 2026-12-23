"""Draws the pictures for the Google Play listing: the icon, the banner and the captioned screenshots. Flat colour only.

Run from the repository's root, with the raw screenshots (1440 x 2560, from the app itself) in one folder:
    backend/.venv/bin/python app/tool/make_store_art.py <folder with raw1.png ... raw8.png>
Needs Google Chrome, which does the drawing. Everything lands in play-store/.
"""
import base64
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
OUT = ROOT / "play-store"
CHROME = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
ICONS = ROOT / ".toolchain/flutter/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf"

PAPER, INK, MINT, DEEP = "#F4FAF7", "#17151A", "#0BA37B", "#087A5F"

# file, words above the picture, background, colour of the words
SHOTS = [
    ("raw1", "Every place you mean to go, on one map", PAPER, INK),
    ("raw7", "Save spots from reels, videos and links", DEEP, "#FFFFFF"),
    ("raw3", "A list for every trip, craving and date night", "#F1E4EA", INK),
    ("raw4", "Plan it together with friends", "#DCEFE8", INK),
    ("raw5", "Can't decide? Let everyone vote", "#E0E9F2", INK),
    ("raw6", "Ask your own map what to do", PAPER, INK),
    ("raw2", "Remember why you saved it", "#F8E6E0", INK),
    ("raw8", "Just as good after dark", "#181A20", "#FFFFFF"),
]


def data(path: Path, mime: str) -> str:
    return f"data:{mime};base64,{base64.b64encode(path.read_bytes()).decode()}"


def css() -> str:
    fonts = ROOT / "app/assets/google_fonts"
    return f"""
@font-face{{font-family:Head;src:url({data(fonts / 'BricolageGrotesque-ExtraBold.ttf', 'font/ttf')})}}
@font-face{{font-family:Body;src:url({data(fonts / 'PlusJakartaSans-SemiBold.ttf', 'font/ttf')})}}
@font-face{{font-family:Icons;src:url({data(ICONS, 'font/otf')})}}
*{{margin:0;box-sizing:border-box}} html,body{{overflow:hidden}}"""


def draw(html: str, size: tuple[int, int], out: Path) -> None:
    with tempfile.TemporaryDirectory() as tmp:
        page = Path(tmp) / "page.html"
        page.write_text(f"<!doctype html><meta charset=utf-8><style>{css()}</style>{html}")
        shot = Path(tmp) / "shot.png"
        subprocess.run([CHROME, "--headless=new", f"--user-data-dir={tmp}/profile", "--hide-scrollbars",
                        "--force-device-scale-factor=1", "--allow-file-access-from-files", "--no-first-run",
                        "--disable-extensions", "--virtual-time-budget=3000",
                        f"--window-size={size[0]},{size[1] + 200}", f"--screenshot={shot}", page.as_uri()],
                       check=True, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=60)
        out.parent.mkdir(parents=True, exist_ok=True)
        Image.open(shot).convert("RGB").crop((0, 0, *size)).save(out, optimize=True)  # 24-bit, no transparency
    print(out.relative_to(ROOT), size, f"{out.stat().st_size // 1024} KB")


def stamp(x: float, y: float, w: float, turn: float, tone: str, glyph: int) -> str:
    """A postage stamp with a perforated edge, as the app draws its places."""
    h = w * 1.14
    n, m = 9, 10
    r = w / n / 2 * 0.62
    holes = [(w * (i + 0.5) / n, e) for i in range(n) for e in (0, h)]
    holes += [(e, h * (i + 0.5) / m) for i in range(m) for e in (0, w)]
    dots = "".join(f'<circle cx="{a:.1f}" cy="{b:.1f}" r="{r:.1f}"/>' for a, b in holes)
    pad = w * 0.095
    key = f"m{int(x)}{int(y)}"
    return f"""<g transform="translate({x} {y}) rotate({turn} {w / 2} {h / 2})">
<mask id="{key}"><rect width="{w}" height="{h}" fill="#fff"/><g fill="#000">{dots}</g></mask>
<rect width="{w}" height="{h}" fill="#04513F" mask="url(#{key})" transform="translate(5 7)"/>
<g mask="url(#{key})"><rect width="{w}" height="{h}" fill="#FCF8F0"/>
<rect x="{pad}" y="{pad}" width="{w - 2 * pad}" height="{h - 2 * pad}" fill="{tone}"/></g>
<text x="{w / 2}" y="{h / 2}" font-family="Icons" font-size="{w * 0.46}" fill="#fff" text-anchor="middle"
 dominant-baseline="central">&#{glyph};</text></g>"""


def postmark(x: float, y: float, r: float, colour: str) -> str:
    waves = "".join(
        f'<path d="M{x + r + 6} {y + d} ' + " ".join(f"q9 {-9 if i % 2 else 9} 18 0" for i in range(6)) + '"/>'
        for d in (-22, -4, 14))
    return f"""<g fill="none" stroke="{colour}" stroke-width="4" stroke-linecap="round" transform="rotate(-10 {x} {y})">
<circle cx="{x}" cy="{y}" r="{r}"/><circle cx="{x}" cy="{y}" r="{r - 9}" stroke-width="2.5"/>{waves}
<text x="{x}" y="{y + 1}" font-family="Head" font-size="{r * 0.42}" fill="{colour}" stroke="none" text-anchor="middle"
 dominant-baseline="central">SAVED</text></g>"""


def banner() -> None:
    pin = "M12 2C8.13 2 5 5.13 5 9c0 5.25 7 13 7 13s7-7.75 7-13c0-3.87-3.13-7-7-7zm0 9.5a2.5 2.5 0 1 1 0-5 2.5 2.5 0 0 1 0 5z"
    draw(f"""<svg width="1024" height="500" viewBox="0 0 1024 500" xmlns="http://www.w3.org/2000/svg">
<rect width="1024" height="500" fill="{DEEP}"/>
<g fill="none" stroke="#0B8A6C" stroke-width="16" stroke-linecap="round">
<path d="M-20 420 C 180 330 300 500 520 400 S 860 440 1050 330"/><path d="M620 -20 C 560 120 760 180 700 330 S 860 470 840 520"/>
<path d="M-20 90 C 120 130 260 20 430 70 S 600 20 640 -20"/></g>
{stamp(612, 56, 142, -9, "#B9738B", 0xF866)}
{stamp(806, 40, 142, 8, "#5B9A63", 0xF004E)}
{stamp(698, 236, 156, 4, "#D7735A", 0xF0108)}
{stamp(868, 236, 124, -7, "#5B8DB8", 0xF5B3)}
<g transform="translate(72 130)"><rect width="74" height="74" rx="20" fill="{MINT}"/>
<path transform="translate(13 13) scale(2)" d="{pin}" fill="#fff" fill-rule="evenodd"/></g>
<text x="164" y="190" font-family="Head" font-size="74" letter-spacing="-2" fill="#fff">Spotlist</text>
<text x="72" y="284" font-family="Head" font-size="45" letter-spacing="-.8" fill="#fff">Every place</text>
<text x="72" y="336" font-family="Head" font-size="45" letter-spacing="-.8" fill="#9FE3CC">you mean to go.</text>
{postmark(506, 292, 48, "#9FE3CC")}
</svg>""", (1024, 500), OUT / "feature-graphic.png")


def screenshots(raw: Path) -> None:
    def one(i: int, name: str, words: str, paper: str, ink: str) -> None:
        src = raw / f"{name}.png"
        assert Image.open(src).size == (1440, 2560), src
        # 1080 x 1920: the words in the top sixth, the app's own screen below at five sixths of its size
        draw(f"""<body style="width:1080px;height:1920px;background:{paper};position:relative">
<div style="position:absolute;left:70px;right:70px;top:0;height:320px;display:flex;align-items:center;justify-content:center">
<h1 style="font:400 66px/1.12 Head;letter-spacing:-1.6px;color:{ink};text-align:center;text-wrap:balance">{words}</h1></div>
<div style="position:absolute;left:90px;top:320px;width:900px;height:1600px;border-radius:44px 44px 0 0;overflow:hidden;
box-shadow:0 0 0 2px rgba(23,21,26,.10)"><img src="{data(src, 'image/png')}" style="width:900px;display:block"></div></body>""",
             (1080, 1920), OUT / "screenshots" / f"{i}.png")

    with ThreadPoolExecutor(4) as pool:
        list(pool.map(lambda x: one(x[0], *x[1]), enumerate(SHOTS, 1)))


def icon() -> None:
    big = Image.open(ROOT / "app/ios/Runner/Assets.xcassets/AppIcon.appiconset/Icon-App-1024x1024@1x.png")
    out = OUT / "icon-512.png"
    big.convert("RGBA").resize((512, 512), Image.LANCZOS).save(out, optimize=True)  # 32-bit; Google rounds the corners
    print(out.relative_to(ROOT), f"{out.stat().st_size // 1024} KB")


if __name__ == "__main__":
    OUT.mkdir(exist_ok=True)
    icon()
    banner()
    if len(sys.argv) > 1:
        screenshots(Path(sys.argv[1]))
