"""The page an invite link opens, and the preview card WhatsApp, iMessage and others show for it.

GET /i/{code}          a small web page: the list, its places (each opens in a map), its days when it is planned as a
                       trip, and an "Open in Spotlist" button
GET /i/{code}/card.jpg the 1200x630 preview image named in the page's Open Graph tags

The invite code is the secret: anyone holding the link may see what the list holds (they could join it anyway).
"""
import functools
import html
import io
import math
import os
import re
from urllib.parse import quote

from PIL import Image, ImageDraw, ImageFont

from . import db, plans

ASSETS = os.path.join(os.path.dirname(__file__), "assets")
W, H = 1200, 630

# The same muted colours, in the same order, as nameColor() in the app's theme.dart. Flat, never a gradient.
TONES = ["#B8563D", "#94691F", "#6765A8", "#2B7F6B", "#A35874", "#3F7199", "#4F7A3F", "#77665A"]
SHOWN = 100  # places on the page
DESIGN = "3"  # raise it when a preview picture is drawn differently, so chat apps fetch it again
TYPE_EMOJI = {
    # same as the app's placeEmoji, so a place looks the same on a card, a vote page and in the app
    "restaurant": "🍽️", "cafe": "☕", "bar": "🍸", "food": "🥐", "attraction": "🏛️", "nature": "🌿",
    "shopping": "🛍️", "accommodation": "🛏️", "event": "🎟️", "activity": "🎯",
}


def name_tone(seed: str) -> str:
    """nameColor(): a hash over UTF-16 code units, like Dart's String.codeUnits."""
    h = 7
    data = seed.encode("utf-16-le")
    for i in range(0, len(data), 2):
        h = (h * 31 + int.from_bytes(data[i:i + 2], "little")) & 0x7FFFFFFF
    return TONES[h % len(TONES)]


def load(code: str) -> dict | None:
    with db.session() as c:
        col = c.execute("SELECT * FROM collections WHERE invite_code = ?", (code,)).fetchone()
        if not col:
            return None
        owner = c.execute("SELECT display_name, suspended_at FROM users WHERE id = ?", (col["owner_id"],)).fetchone()
        if owner and owner["suspended_at"]:
            return None
        items = c.execute(
            "SELECT p.name, p.type, p.address, p.city, p.country, p.lat, p.lng, p.provider, s.day FROM collection_items ci "
            "JOIN places p ON p.id = ci.place_id LEFT JOIN plan_stops s ON s.collection_id = ci.collection_id "
            "AND s.place_id = ci.place_id WHERE ci.collection_id = ? ORDER BY ci.created_at DESC", (col["id"],)).fetchall()
        planned = c.execute(
            "SELECT p.name, p.type, p.address, p.city, p.country, p.lat, p.lng, p.provider, s.day FROM plan_stops s "
            "JOIN places p ON p.id = s.place_id WHERE s.collection_id = ? ORDER BY s.day, s.pos", (col["id"],)).fetchall()
        cities = [r[0] for r in c.execute(
            "SELECT p.city FROM collection_items ci JOIN places p ON p.id = ci.place_id WHERE ci.collection_id = ? "
            "AND p.city != '' GROUP BY p.city ORDER BY COUNT(*) DESC LIMIT 3", (col["id"],))]
    return {
        "id": col["id"], "title": col["title"], "emoji": col["emoji"] or "🗺️", "code": code,
        "owner": owner["display_name"] if owner else "A friend", "count": len(items), "cities": cities,
        "tone": col["tone"] or 0,  # the same colour as its card in the app
        "places": [dict(r) for r in items],
        "plan": [dict(r) for r in planned], "days": col["plan_days"], "start": col["plan_start"],
    }


def summary_line(d: dict) -> str:
    n = d["count"]
    parts = [f"{n} place" + ("" if n == 1 else "s")]
    if d["cities"]:
        parts.append(", ".join(d["cities"]))
    return " · ".join(parts)


# ---------------------------------------------------------------- the card image
@functools.lru_cache(maxsize=8)
def _font(name: str, size: int) -> ImageFont.FreeTypeFont:
    return ImageFont.truetype(os.path.join(ASSETS, name), size)


def _rgb(hex_: str) -> tuple[int, int, int]:
    return tuple(int(hex_[i:i + 2], 16) for i in (1, 3, 5))


def _text_only(s: str) -> str:
    """Drop characters the text fonts can't draw (emoji, symbols, scripts they lack)."""
    s = "".join(ch for ch in s if ord(ch) < 0x2190 and ch not in "️‍")
    return re.sub(r"\s+", " ", s).strip()


@functools.lru_cache(maxsize=64)
def _emoji(e: str, size: int) -> Image.Image:
    """An emoji drawn by the colour font (bitmaps at 109px), scaled to size."""
    f = _font("NotoColorEmoji.ttf", 109)
    im = Image.new("RGBA", (300, 300), (0, 0, 0, 0))  # roomy: colour bitmaps don't always sit where anchors say
    ImageDraw.Draw(im).text((80, 80), e, font=f, embedded_color=True)
    box = im.getbbox() or (0, 0, 300, 300)
    im = im.crop(box)
    scale = size / max(im.size)
    return im.resize((max(1, round(im.width * scale)), max(1, round(im.height * scale))), Image.LANCZOS)


def _flat(a: str) -> Image.Image:
    """The card's background: one flat colour, like the app."""
    return Image.new("RGB", (W, H), _rgb(a))


def _wrap(draw, text: str, font, width: int, max_lines: int) -> list[str] | None:
    words, lines, cur = text.split(), [], ""
    for w in words:
        t = f"{cur} {w}".strip()
        if draw.textlength(t, font=font) <= width:
            cur = t
        elif cur:
            lines.append(cur)
            cur = w
        else:
            return None  # a single word too wide
    if cur:
        lines.append(cur)
    return lines if len(lines) <= max_lines else None


def _ellipsize(draw, text: str, font, width: int) -> str:
    if draw.textlength(text, font=font) <= width:
        return text
    while text and draw.textlength(text + "…", font=font) > width:
        text = text[:-1]
    return text.rstrip() + "…"


def stamp(emoji: str, size: int, ink: str, tilt: float = -6) -> Image.Image:
    """A paper postage stamp with the emoji on it, tilted as if stuck on by hand. The same one as in the app."""
    k, n = 3, 9  # drawn three times larger, then shrunk, for smooth edges
    px = size * k
    mask = Image.new("L", (px, px), 255)
    m = ImageDraw.Draw(mask)
    step = px / n
    r = step * 0.28
    for i in range(n):
        c = step * (i + 0.5)
        for x, y in ((c, 0), (c, px), (0, c), (px, c)):
            m.ellipse((x - r, y - r, x + r, y + r), fill=0)
    paper = Image.new("RGBA", (px, px), (251, 248, 242, 255))
    pad = px * 0.12
    ImageDraw.Draw(paper).rectangle((pad, pad, px - pad, px - pad), outline=(*_rgb(ink), 150), width=2 * k)
    paper.putalpha(mask)
    paper = paper.resize((size, size), Image.LANCZOS)
    e = _emoji(emoji, int(size * 0.5))
    paper.alpha_composite(e, ((size - e.width) // 2, (size - e.height) // 2))
    return paper.rotate(tilt, expand=True, resample=Image.BICUBIC)


def frank(img: Image.Image, box: tuple[int, int, int, int]) -> None:
    """The wavy lines a post office leaves across an envelope."""
    x0, y0, x1, y1 = box
    lines = Image.new("RGBA", img.size, (0, 0, 0, 0))
    d = ImageDraw.Draw(lines)
    for i in range(5):
        y = y0 + i * (y1 - y0) / 4
        d.line([(x, y + 7 * math.sin(x / 62 * 2 * math.pi)) for x in range(x0, x1, 4)],
               fill=(255, 255, 255, 70), width=5, joint="curve")
    img.alpha_composite(lines)


@functools.lru_cache(maxsize=128)
def render_card(tone: int, title: str, emoji: str, line: str, names: tuple[str, ...], more: int) -> bytes:
    a = b = TONES[tone % len(TONES)]
    img = _flat(a).convert("RGBA")
    layer = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)

    # a postcard: the list's stamp in the corner, franked, and what this is
    frank(img, (560, 78, W - 190, 208))
    st = stamp(emoji, 176, a)
    img.alpha_composite(st, (W - 58 - st.width, 34))
    d.text((74, 92), "YOU'RE INVITED", font=_font("PlusJakartaSans-Bold.ttf", 28), fill=(255, 255, 255, 235))

    # title: as large as fits in two lines
    text = _text_only(title) or "A Spotlist list"
    y = 236
    for size in (96, 86, 76, 66, 58, 50):
        f = _font("BricolageGrotesque-ExtraBold.ttf", size)
        lines = _wrap(d, text, f, 1010, 2)
        if lines and len(lines) * int(size * 1.08) <= 180:  # room for the count and the place names below
            break
    else:
        f = _font("BricolageGrotesque-ExtraBold.ttf", 50)
        lines = [_ellipsize(d, text, f, 1010)]
    for ln in lines:
        d.text((72, y), ln, font=f, fill="white")
        y += int(f.size * 1.08)

    # count and cities
    f2 = _font("PlusJakartaSans-SemiBold.ttf", 34)
    d.text((74, y + 14), _ellipsize(d, line, f2, 1050), font=f2, fill=(255, 255, 255, 235))

    # a row of place names
    f3 = _font("PlusJakartaSans-Bold.ttf", 27)
    x, cy = 72, 482
    chips = [_ellipsize(d, _text_only(n) or "Place", f3, 300) for n in names]
    if more:
        chips.append(f"+{more} more")
    for ch in chips:
        w = int(d.textlength(ch, font=f3)) + 44
        if x + w > W - 72:
            break
        d.rounded_rectangle((x, cy, x + w, cy + 54), radius=27, fill=(255, 255, 255, 56))
        d.text((x + 22, cy + 27), ch, font=f3, fill="white", anchor="lm")
        x += w + 12

    # footer: wordmark and call to action
    f4 = _font("BricolageGrotesque-ExtraBold.ttf", 34)
    d.ellipse((72, 566, 72 + 30, 566 + 30), fill="white")
    d.ellipse((72 + 10, 566 + 10, 72 + 20, 566 + 20), fill=_rgb(b))
    d.text((114, 581), "Spotlist", font=f4, fill="white", anchor="lm")
    f5 = _font("PlusJakartaSans-Bold.ttf", 28)
    cta = "Tap to join the list"
    cw = int(d.textlength(cta, font=f5)) + 48
    d.rounded_rectangle((W - 72 - cw, 556, W - 72, 606), radius=25, fill="white")
    d.text((W - 72 - cw // 2, 581), cta, font=f5, fill=_rgb(b), anchor="mm")

    img = Image.alpha_composite(img, layer).convert("RGB")
    out = io.BytesIO()
    img.save(out, "JPEG", quality=88, optimize=True, progressive=True)
    return out.getvalue()


def card_for(d: dict) -> bytes:
    names = tuple(p["name"] for p in d["places"][:3])
    return render_card(d["tone"], d["title"], d["emoji"], summary_line(d), names,
                       max(0, d["count"] - len(names)))


def card_version(d: dict) -> str:
    """Changes whenever the card would look different, so chat apps don't show an old cached picture."""
    key = f'{DESIGN}|{d["title"]}|{d["emoji"]}|{d["count"]}|{"|".join(p["name"] for p in d["places"][:3])}|{",".join(d["cities"])}'
    h = 0
    for ch in key:
        h = (h * 131 + ord(ch)) & 0xFFFFFFFF
    return format(h, "x")


# ---------------------------------------------------------------- the page
def page(d: dict | None, base: str) -> str:
    e = lambda s: html.escape(str(s), quote=True)  # noqa: E731 - list titles and place names are user text
    if d is None:
        return _shell("Invite not found · Spotlist", "", "#34C3A0", "#1F8FD8", """
<main><div class="tile">🔗</div><h1>This invite isn't valid anymore</h1>
<p class="sub">The list may have been deleted, or the link was copied wrong. Ask your friend to send it again.</p></main>""")
    a = b = TONES[d["tone"] % len(TONES)]
    url = f'{base}/i/{d["code"]}'
    img = f'{base}/i/{d["code"]}/card.jpg?v={card_version(d)}'
    title = f'{d["title"]} {d["emoji"]}'
    desc = f'{d["owner"]} invited you to their list on Spotlist · {summary_line(d)}'
    meta = f"""
<meta property="og:type" content="website">
<meta property="og:site_name" content="Spotlist">
<meta property="og:title" content="{e(title)}">
<meta property="og:description" content="{e(desc)}">
<meta property="og:url" content="{e(url)}">
<meta property="og:image" content="{e(img)}">
<meta property="og:image:secure_url" content="{e(img)}">
<meta property="og:image:type" content="image/jpeg">
<meta property="og:image:width" content="{W}">
<meta property="og:image:height" content="{H}">
<meta property="og:image:alt" content="{e(title)}">
<meta name="twitter:card" content="summary_large_image">
<meta name="description" content="{e(desc)}">"""
    def row(p: dict, n: int = 0) -> str:
        return (f'<li><a href="{e(map_link(p))}" target="_blank" rel="noopener nofollow">'
                f'<span class="pe">{TYPE_EMOJI.get(p["type"], "📍")}{f"<i>{n}</i>" if n else ""}</span><span><b>{e(p["name"])}</b>'
                f'<small>{e(", ".join(x for x in (p["city"], p["country"]) if x))}</small></span>'
                '<span class="go">Map</span></a></li>')

    places, parts = d["places"][:SHOWN], []
    if d.get("days"):
        for day in range(1, d["days"] + 1):
            on = [p for p in d["plan"] if p["day"] == day]
            parts.append(f'<h2>{e(plans.day_name(d["start"], day))}</h2>' + (
                f'<ul>{"".join(row(p, i) for i, p in enumerate(on, 1))}</ul>' if on else '<p class="hint">Nothing planned yet.</p>'))
        places = [p for p in places if not p["day"]]
        if places:
            parts.append("<h2>Not on a day yet</h2>")
    if places:
        parts.append(f'<ul>{"".join(map(row, places))}</ul>')
    rows = "".join(parts)
    extra = f'<p class="more">and {d["count"] - SHOWN} more</p>' if d["count"] > SHOWN and not d.get("days") else ""
    body = f"""
<main>
  <div class="tile">{e(d["emoji"])}</div>
  <p class="kicker">{e(d["owner"])} invited you to a list</p>
  <h1>{e(d["title"])}</h1>
  <p class="sub">{e(summary_line(d))}</p>
  <a class="btn" href="spotlist://join/{e(d["code"])}">Open in Spotlist</a>
  <p class="hint">Already have Spotlist? The button opens the list and adds you to it.<br>
  Or in the app: Lists, then Join, and enter <code id="code">{e(d["code"])}</code>
  <button id="copy" type="button">Copy</button></p>
  {f'{rows}{extra}' if rows else '<p class="hint">No places yet: you can add some once you join.</p>'}
  {get_app(d["owner"])}
  {report_link("i", d["code"])}
</main>
<script>
document.getElementById('copy').onclick = async function () {{
  try {{ await navigator.clipboard.writeText(document.getElementById('code').textContent); this.textContent = 'Copied'; }}
  catch (_) {{ this.textContent = 'Select it'; }}
}};
</script>"""
    return _shell(f"{title} · Spotlist", meta, a, b, body)


def map_link(p: dict) -> str:
    """Opens the place in the map on whatever phone or computer this is. The same search the app uses."""
    where = p["address"] or ", ".join(x for x in (p["city"], p["country"]) if x)
    q = f'{p["lat"]},{p["lng"]}' if p["provider"] == "own" else f'{p["name"]}, {where}'  # their own pin has no page there
    return f"https://www.google.com/maps/search/?api=1&query={quote(q, safe='')}"


def get_app(who: str) -> str:
    """How to get Spotlist: from the store once SPOTLIST_PLAY_URL is set (it's only made of our own app's id)."""
    url = os.environ.get("SPOTLIST_PLAY_URL", "").strip()
    if url.startswith("https://play.google.com/store/apps/details?id="):
        return (f'<p class="foot">Don\'t have Spotlist yet? <a href="{html.escape(url, quote=True)}">Get it on Google Play</a>, '
                "then open this link again.</p>")
    return (f'<p class="foot">Don\'t have Spotlist yet? It\'s invite-only for now: ask {html.escape(who, quote=True)} '
            "to send you the app.</p>")


def report_link(what: str, code: str) -> str:
    return (f'<p class="foot small"><a href="/report/{what}/{html.escape(code, quote=True)}" rel="nofollow">Report this page</a>'
            '<a href="/terms">Terms</a><a href="/privacy">Privacy</a></p>')


def _shell(title: str, meta: str, a: str, b: str, body: str) -> str:
    return f"""<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<title>{html.escape(title)}</title>{meta}
<meta name="theme-color" content="{a}">
<style>
:root {{ color-scheme: light; }}
* {{ box-sizing: border-box; }}
body {{ margin: 0; min-height: 100vh; font: 16px/1.45 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
  color: #fff; background: {a}; }}
main {{ max-width: 520px; margin: 0 auto; padding: 48px 22px 40px; }}
.tile {{ width: 84px; height: 84px; border-radius: 26px; background: rgba(255,255,255,.28); display: grid;
  place-items: center; font-size: 46px; }}
.kicker {{ margin: 22px 0 4px; font-weight: 700; opacity: .9; }}
h1 {{ margin: 0; font-size: 40px; line-height: 1.05; font-weight: 850; letter-spacing: -.02em; overflow-wrap: anywhere; }}
.sub {{ margin: 8px 0 0; font-weight: 600; opacity: .92; }}
.btn {{ display: block; margin: 26px 0 12px; padding: 17px; border-radius: 18px; background: #fff; color: {b};
  text-align: center; font-weight: 800; font-size: 18px; text-decoration: none;
  box-shadow: 0 10px 30px rgba(0,0,0,.18); }}
.hint {{ margin: 0 0 22px; font-size: 14px; opacity: .9; }}
code {{ background: rgba(255,255,255,.25); padding: 2px 7px; border-radius: 7px; font-weight: 700; }}
button {{ margin-left: 6px; border: 0; border-radius: 8px; padding: 3px 10px; font-weight: 700; color: {b};
  background: #fff; cursor: pointer; }}
ul {{ list-style: none; margin: 0; padding: 6px; border-radius: 22px; background: rgba(255,255,255,.16); }}
li a {{ display: flex; gap: 12px; align-items: center; padding: 10px; min-height: 60px; color: inherit; text-decoration: none; }}
li a > span:nth-child(2) {{ flex: 1; min-width: 0; overflow-wrap: anywhere; }}
.go {{ flex: none; padding: 5px 13px; border-radius: 14px; font-size: 14px; font-weight: 700; background: rgba(255,255,255,.2); }}
h2 {{ margin: 26px 0 10px; font-size: 20px; line-height: 1.2; }}
li + li {{ border-top: 1px solid rgba(255,255,255,.18); }}
.pe i {{ position: absolute; top: -6px; left: -6px; min-width: 20px; height: 20px; padding: 0 5px; border-radius: 10px;
  font-size: 12px; line-height: 20px; font-weight: 800; font-style: normal; text-align: center; color: #fff; background: {b}; border: 0; }}
.pe {{ position: relative; width: 40px; height: 40px; flex: none; display: grid; place-items: center; border-radius: 12px;
  background: rgba(255,255,255,.9); font-size: 21px; }}
li b {{ display: block; }}
li small {{ opacity: .85; }}
.more, .foot {{ font-size: 14px; opacity: .85; margin-top: 16px; }}
.foot a {{ color: inherit; font-weight: 700; }}
.small a {{ margin-right: 16px; font-weight: 600; }}
</style></head><body>{body}</body></html>"""


# ---------------------------------------------------------------- add-me links: /f/<code>
TYPE_WORDS = {
    "restaurant": ("restaurant", "restaurants"), "cafe": ("café", "cafés"), "bar": ("bar", "bars"),
    "food": ("food spot", "food spots"), "attraction": ("sight", "sights"), "nature": ("outdoor spot", "outdoor spots"),
    "shopping": ("shop", "shops"), "accommodation": ("stay", "stays"), "event": ("event", "events"),
    "activity": ("thing to do", "things to do"),
}


def load_person(c, code: str) -> dict | None:
    """What an add-me link shows: only counts, cities and kinds of places, never the places themselves."""
    from . import friends
    u = friends.by_code(c, code)
    if not u:
        return None
    shared = {"all": "1", "lists": """EXISTS (SELECT 1 FROM collection_items ci JOIN collections col
                ON col.id = ci.collection_id WHERE ci.place_id = p.id AND col.owner_id = p.user_id
                AND col.friends_visible = 1)""", "none": "0"}[u["share_mode"] or "all"]
    rows = c.execute(f"SELECT p.type, p.city FROM places p WHERE p.user_id = ? AND {shared}", (u["id"],)).fetchall()
    cities: dict[str, int] = {}
    types: dict[str, int] = {}
    for r in rows:
        if r["city"]:
            cities[r["city"]] = cities.get(r["city"], 0) + 1
        types[r["type"]] = types.get(r["type"], 0) + 1
    return {"id": u["id"], "code": code, "name": u["display_name"], "count": len(rows),
            "cities": [k for k, _ in sorted(cities.items(), key=lambda kv: -kv[1])][:3],
            "types": [(k, n) for k, n in sorted(types.items(), key=lambda kv: -kv[1]) if k in TYPE_WORDS][:3]}


def person_line(d: dict) -> str:
    if not d["count"]:
        return "Just getting started"
    n = d["count"]
    bits = [f"{n} saved {'spot' if n == 1 else 'spots'}"]
    if d["cities"]:
        bits.append(", ".join(d["cities"]))
    return " · ".join(bits)


def _first(name: str) -> str:
    t = _text_only(name).split()
    return t[0] if t else "them"


@functools.lru_cache(maxsize=128)
def render_person_card(seed: str, name: str, line: str, chips: tuple[str, ...]) -> bytes:
    a = b = name_tone(seed)
    img = _flat(a).convert("RGBA")
    st = stamp("🗺️", 190, a)
    img.alpha_composite(st, (W - 58 - st.width, 318))
    layer = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)

    # avatar: a white ring with the initial
    cx, cy, R = 72 + 92, 64 + 92, 92
    d.ellipse((cx - R, cy - R, cx + R, cy + R), fill=(255, 255, 255, 70))
    d.ellipse((cx - R + 10, cy - R + 10, cx + R - 10, cy + R - 10), fill="white")
    initial = (_text_only(name)[:1] or "S").upper()
    fi = _font("BricolageGrotesque-ExtraBold.ttf", 104)
    d.text((cx, cy + 4), initial, font=fi, fill=_rgb(b), anchor="mm")

    fk = _font("PlusJakartaSans-Bold.ttf", 32)
    d.text((300, 92), "Let's swap maps on Spotlist", font=fk, fill=(255, 255, 255, 235))
    text = f"{_text_only(name) or 'A friend'}'s map"
    for size in (84, 74, 64, 56, 48):
        f = _font("BricolageGrotesque-ExtraBold.ttf", size)
        lines = _wrap(d, text, f, 830, 2)
        if lines:
            break
    else:
        f = _font("BricolageGrotesque-ExtraBold.ttf", 48)
        lines = [_ellipsize(d, text, f, 830)]
    y = 138
    for ln in lines:
        d.text((298, y), ln, font=f, fill="white")
        y += int(f.size * 1.06)
    f2 = _font("PlusJakartaSans-SemiBold.ttf", 34)
    d.text((74, max(y + 40, 300)), _ellipsize(d, line, f2, 820), font=f2, fill=(255, 255, 255, 235))

    f3 = _font("PlusJakartaSans-Bold.ttf", 28)
    x, cy2 = 72, 470
    for ch in chips:
        label = _ellipsize(d, ch, f3, 330)
        em, rest = (label.split(" ", 1) + [""])[:2] if label and not label[0].isalnum() else ("", label)
        tile = _emoji(em, 30) if em else None
        w = int(d.textlength(rest, font=f3)) + 44 + (40 if tile else 0)
        if x + w > W - 72:
            break
        d.rounded_rectangle((x, cy2, x + w, cy2 + 58), radius=29, fill=(255, 255, 255, 56))
        tx = x + 22
        if tile:
            layer.alpha_composite(tile, (tx, cy2 + (58 - tile.height) // 2))
            tx += 40
        d.text((tx, cy2 + 29), rest, font=f3, fill="white", anchor="lm")
        x += w + 12

    f4 = _font("BricolageGrotesque-ExtraBold.ttf", 34)
    d.ellipse((72, 566, 102, 596), fill="white")
    d.ellipse((82, 576, 92, 586), fill=_rgb(b))
    d.text((114, 581), "Spotlist", font=f4, fill="white", anchor="lm")
    f5 = _font("PlusJakartaSans-Bold.ttf", 28)
    cta = _ellipsize(d, f"Tap to add {_first(name)}", f5, 520)
    cw = int(d.textlength(cta, font=f5)) + 48
    d.rounded_rectangle((W - 72 - cw, 556, W - 72, 606), radius=25, fill="white")
    d.text((W - 72 - cw // 2, 581), cta, font=f5, fill=_rgb(b), anchor="mm")

    img = Image.alpha_composite(img, layer).convert("RGB")
    out = io.BytesIO()
    img.save(out, "JPEG", quality=88, optimize=True, progressive=True)
    return out.getvalue()


def _person_chips(d: dict) -> tuple[str, ...]:
    out = []
    for t, n in d["types"]:
        one, many = TYPE_WORDS[t]
        out.append(f"{TYPE_EMOJI.get(t, '📍')} {n} {one if n == 1 else many}")
    return tuple(out)


def person_card_for(d: dict) -> bytes:
    return render_person_card(f'{d["id"]}{d["name"]}', d["name"], person_line(d), _person_chips(d))


def person_version(d: dict) -> str:
    key = f'{d["name"]}|{person_line(d)}|{"|".join(_person_chips(d))}'
    h = 0
    for ch in key:
        h = (h * 131 + ord(ch)) & 0xFFFFFFFF
    return format(h, "x")


def person_page(d: dict | None, base: str) -> str:
    e = lambda s: html.escape(str(s), quote=True)  # noqa: E731 - names are user text
    if d is None:
        return _shell("Link not found · Spotlist", "", "#34C3A0", "#1F8FD8", """
<main><div class="tile">🔗</div><h1>This link isn't valid anymore</h1>
<p class="sub">Your friend may have made a new one. Ask them to send it again.</p></main>""")
    a = b = name_tone(f'{d["id"]}{d["name"]}')
    url = f'{base}/f/{d["code"]}'
    img = f'{base}/f/{d["code"]}/card.jpg?v={person_version(d)}'
    title = f'{d["name"]}\'s map on Spotlist'
    desc = f'{d["name"]} wants to swap saved places with you · {person_line(d)}'
    meta = f"""
<meta property="og:type" content="website">
<meta property="og:site_name" content="Spotlist">
<meta property="og:title" content="{e(title)}">
<meta property="og:description" content="{e(desc)}">
<meta property="og:url" content="{e(url)}">
<meta property="og:image" content="{e(img)}">
<meta property="og:image:secure_url" content="{e(img)}">
<meta property="og:image:type" content="image/jpeg">
<meta property="og:image:width" content="{W}">
<meta property="og:image:height" content="{H}">
<meta property="og:image:alt" content="{e(title)}">
<meta name="twitter:card" content="summary_large_image">
<meta name="description" content="{e(desc)}">"""
    chips = "".join(f'<li><span class="pe">{e(c.split(" ", 1)[0])}</span><b>{e(c.split(" ", 1)[1])}</b></li>'
                    for c in _person_chips(d))
    first = _first(d["name"])
    body = f"""
<main>
  <div class="tile av">{e((_text_only(d["name"])[:1] or "S").upper())}</div>
  <p class="kicker">Let's swap maps</p>
  <h1>{e(d["name"])}'s map</h1>
  <p class="sub">{e(person_line(d))}</p>
  <a class="btn" href="spotlist://friend/{e(d["code"])}">Add {e(first)} on Spotlist</a>
  <p class="hint">Friends see the places each other saved, where they've been and what they loved.
  Notes stay private.</p>
  {f'<ul>{chips}</ul>' if chips else ''}
  {get_app(first)}
  {report_link("f", d["code"])}
</main>
<style>.av {{ background: #fff; color: {b}; font-weight: 850; font-size: 44px; border-radius: 50%; }}
li b {{ display: inline; }}</style>"""
    return _shell(f"{title}", meta, a, b, body)
