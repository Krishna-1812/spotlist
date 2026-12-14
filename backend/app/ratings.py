"""Rating the places you've been to, and the year recap built from them.

Rating is two steps, so a score means something without anyone typing a number:
  1. a verdict: loved / fine / meh, which sets the score band (loved 7-10, fine 4-6.9, meh 0-3.9)
  2. where it sits among the others with the same verdict, found by a few "which did you like more?" picks
     (a binary search the app runs). `rank` keeps that order: higher is better.

A score is worked out from the order whenever it's needed, never stored, so it moves as more places are rated.
The app works out the same numbers with the same formula (see Place.score in models.dart).
"""
from __future__ import annotations

import calendar
import io
import math
from collections import Counter
from datetime import datetime, timedelta, timezone

from . import db

VERDICTS = ("loved", "fine", "meh")
BANDS = {"loved": (7.0, 10.0), "fine": (4.0, 6.9), "meh": (0.0, 3.9)}


def tier(c, uid: int, verdict: str, exclude: int | None = None) -> list:
    """The places with this verdict, best first."""
    return c.execute(
        "SELECT * FROM places WHERE user_id = ? AND verdict = ? AND id IS NOT ? ORDER BY rank DESC, id",
        (uid, verdict, exclude)).fetchall()


def band_score(verdict: str, i: int, n: int) -> float:
    """The i-th best (0-based) of n places in a band: the best gets the top of the band, the rest step down."""
    lo, hi = BANDS[verdict]
    # half-up to one decimal, written out so the app (Dart) gets the very same number
    return math.floor((lo + (hi - lo) * (n - i) / n) * 10 + 0.5) / 10


def scores(c, uid: int) -> dict[int, float]:
    out = {}
    for v in VERDICTS:
        rows = tier(c, uid, v)
        for i, r in enumerate(rows):
            out[r["id"]] = band_score(v, i, len(rows))
    return out


def rate(c, uid: int, pid: int, verdict: str, position: int) -> None:
    """Put the place at `position` (0 = best) among the others with this verdict; it counts as visited."""
    others = [r["id"] for r in tier(c, uid, verdict, exclude=pid)]
    position = max(0, min(position, len(others)))
    order = others[:position] + [pid] + others[position:]
    for i, place_id in enumerate(order):
        c.execute("UPDATE places SET rank = ? WHERE id = ?", (float(len(order) - i), place_id))
    c.execute("UPDATE places SET verdict = ?, visited = 1, visited_at = COALESCE(visited_at, ?) WHERE id = ?",
              (verdict, db.now(), pid))


def clear(c, pid: int) -> None:
    c.execute("UPDATE places SET verdict = NULL, rank = NULL WHERE id = ?", (pid,))


# ---------------------------------------------------------------- the year recap
TYPE_PERSONA = {
    "cafe": ("Café hopper", "☕"), "bar": ("Night owl", "🍸"), "restaurant": ("Foodie", "🍽️"),
    "food": ("Street food hunter", "🥐"), "nature": ("Fresh-air seeker", "🌿"), "attraction": ("Sightseer", "🏛️"),
    "shopping": ("Shopaholic", "🛍️"), "accommodation": ("Jet-setter", "🛏️"), "event": ("Scene maker", "🎟️"),
    "activity": ("Thrill seeker", "🎯"), "other": ("Explorer", "📍"),
}


def _year_range(year: int, tz_minutes: int) -> tuple[float, float]:
    tz = timezone(timedelta(minutes=tz_minutes))
    return (datetime(year, 1, 1, tzinfo=tz).timestamp(), datetime(year + 1, 1, 1, tzinfo=tz).timestamp())


def recap(c, uid: int, year: int, tz_minutes: int = 0) -> dict:
    start, end = _year_range(year, tz_minutes)
    tz = timezone(timedelta(minutes=tz_minutes))
    # a place marked "been" before we kept the date counts from when it was saved
    went = c.execute(
        "SELECT * FROM places WHERE user_id = ? AND visited = 1 AND COALESCE(visited_at, created_at) >= ? "
        "AND COALESCE(visited_at, created_at) < ? ORDER BY COALESCE(visited_at, created_at)",
        (uid, start, end)).fetchall()
    saved = c.execute("SELECT COUNT(*) n FROM places WHERE user_id = ? AND created_at >= ? AND created_at < ?",
                      (uid, start, end)).fetchone()["n"]
    sc = scores(c, uid)

    cities = Counter((r["city"] or "", r["country"] or "") for r in went if r["city"])
    countries = {r["country_code"] or r["country"] for r in went if (r["country_code"] or r["country"])}
    types = Counter(r["type"] for r in went)
    months = [0] * 12
    for r in went:
        months[datetime.fromtimestamp(r["visited_at"] or r["created_at"], tz).month - 1] += 1
    busiest = max(range(12), key=lambda m: months[m]) if went else None

    def card(r):
        return {"id": r["id"], "name": r["name"], "type": r["type"], "city": r["city"] or "",
                "verdict": r["verdict"], "score": sc.get(r["id"])}

    # best first: rated places by score, then unrated loved (liked) ones, then the rest by date
    ranked = sorted(went, key=lambda r: (-(sc.get(r["id"]) if r["id"] in sc else -1), -int(r["liked"])))
    top_type = types.most_common(1)[0][0] if types else None
    persona, persona_emoji = TYPE_PERSONA.get(top_type or "other", TYPE_PERSONA["other"])
    decided = c.execute(
        "SELECT COUNT(*) n FROM polls WHERE owner_id = ? AND closed_at IS NOT NULL AND winner IS NOT NULL "
        "AND created_at >= ? AND created_at < ?",
        (uid, start, end)).fetchone()["n"]
    first = went[0] if went else None
    return {
        "year": year,
        "visited": len(went),
        "saved": saved,
        "rated": sum(1 for r in went if r["id"] in sc),
        "loved": sum(1 for r in went if r["verdict"] == "loved"),
        "cities": [{"city": k[0], "country": k[1], "count": n} for k, n in cities.most_common(6)],
        "city_count": len(cities),
        "country_count": len(countries),
        "types": [{"type": t, "count": n} for t, n in types.most_common()],
        "persona": {"type": top_type, "title": persona, "emoji": persona_emoji,
                    "share": round(100 * types[top_type] / len(went)) if went else 0},
        "months": months,
        "busiest_month": busiest,
        "busiest_name": calendar.month_name[busiest + 1] if busiest is not None else "",
        "top": [card(r) for r in ranked[:5]],
        "first": ({**card(first), "at": first["visited_at"] or first["created_at"]} if first else None),
        "votes_decided": decided,
    }


# ---------------------------------------------------------------- the shareable story card (1080 x 1920)
def render_card(d: dict, name: str) -> bytes:
    from PIL import Image, ImageDraw, ImageFilter

    from .invite import TYPE_EMOJI, _ellipsize, _emoji, _font, _rgb, _text_only

    W, H = 1080, 1920
    top, bottom = _rgb("#10B981"), _rgb("#2563EB")
    grad = Image.new("RGB", (1, 2))
    grad.putdata([top, bottom])
    img = grad.resize((W, H), Image.BILINEAR).convert("RGBA")
    glow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    g = ImageDraw.Draw(glow)
    g.ellipse((-260, -320, 760, 560), fill=(255, 255, 255, 60))
    g.ellipse((520, 1180, 1500, 2160), fill=(167, 139, 250, 90))
    img = Image.alpha_composite(img, glow.filter(ImageFilter.GaussianBlur(120)))
    layer = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    dr = ImageDraw.Draw(layer)
    white = (255, 255, 255, 255)
    soft = (255, 255, 255, 215)
    X = 84

    # header: logo + whose year
    dr.ellipse((X, 96, X + 44, 140), fill="white")
    dr.ellipse((X + 14, 110, X + 30, 126), fill=bottom)
    dr.text((X + 60, 118), "Spotlist", font=_font("BricolageGrotesque-ExtraBold.ttf", 44), fill=white, anchor="lm")
    first = (_text_only(name) or "My").split()[0]
    kicker = f"{first}'s {d['year']}" if first != "My" else f"My {d['year']}"
    fk = _font("PlusJakartaSans-Bold.ttf", 40)
    kw = int(dr.textlength(kicker, font=fk)) + 52
    dr.rounded_rectangle((W - X - kw, 92, W - X, 144), radius=26, fill=(255, 255, 255, 56))
    dr.text((W - X - kw // 2, 118), kicker, font=fk, fill=white, anchor="mm")

    # the big number
    big = _font("BricolageGrotesque-ExtraBold.ttf", 330)
    dr.text((X - 10, 200), str(d["visited"]), font=big, fill=white)
    noun = "place I went to" if d["visited"] == 1 else "places I went to"
    dr.text((X, 560), noun, font=_font("BricolageGrotesque-ExtraBold.ttf", 76), fill=white)

    # stat chips
    chips = [f"{d['city_count']} {'city' if d['city_count'] == 1 else 'cities'}"]
    if d["country_count"] > 1:
        chips.append(f"{d['country_count']} countries")
    if d["loved"]:
        chips.append(f"{d['loved']} loved")
    elif d["saved"]:
        chips.append(f"{d['saved']} saved")
    fc = _font("PlusJakartaSans-Bold.ttf", 40)
    x = X
    for ch in chips:
        w = int(dr.textlength(ch, font=fc)) + 56
        dr.rounded_rectangle((x, 680, x + w, 752), radius=36, fill=(255, 255, 255, 60))
        dr.text((x + w // 2, 716), ch, font=fc, fill=white, anchor="mm")
        x += w + 16

    # my number one: a white card
    y = 820
    best = d["top"][0] if d["top"] else None
    if best:
        card_h = 300
        sh = Image.new("RGBA", (W, H), (0, 0, 0, 0))
        ImageDraw.Draw(sh).rounded_rectangle((X + 10, y + 26, W - X - 10, y + card_h + 22), radius=56,
                                             fill=(0, 0, 0, 60))
        layer.alpha_composite(sh.filter(ImageFilter.GaussianBlur(28)))
        dr.rounded_rectangle((X, y, W - X, y + card_h), radius=56, fill=(255, 255, 255, 250))
        tile_c = _rgb("#F1F5F9")
        dr.rounded_rectangle((X + 36, y + 70, X + 196, y + 230), radius=44, fill=tile_c)
        em = _emoji(TYPE_EMOJI.get(best["type"], "📍"), 100)
        layer.alpha_composite(em, (X + 116 - em.width // 2, y + 150 - em.height // 2))
        dr.text((X + 230, y + 64), "MY #1 SPOT", font=_font("PlusJakartaSans-Bold.ttf", 34), fill=top)
        has_score = best["score"] is not None
        name_w = (W - X - 36) - (X + 230) - (190 if has_score else 0)
        for size in (64, 54, 46):  # a long name gets a smaller font before it gets cut
            fn = _font("BricolageGrotesque-ExtraBold.ttf", size)
            if dr.textlength(best["name"], font=fn) <= name_w:
                break
        dr.text((X + 230, y + 140), _ellipsize(dr, best["name"], fn, name_w), font=fn, fill=(15, 23, 42),
                anchor="lm")
        if best["city"]:
            dr.text((X + 230, y + 196), _ellipsize(dr, best["city"], fc, name_w), font=fc, fill=(100, 116, 139))
        if has_score:
            cx, cy = W - X - 120, y + card_h // 2
            dr.ellipse((cx - 86, cy - 86, cx + 86, cy + 86), fill=top)
            dr.text((cx, cy - 8), f"{best['score']:.1f}", font=_font("BricolageGrotesque-ExtraBold.ttf", 64),
                    fill=white, anchor="mm")
            dr.text((cx, cy + 44), "/ 10", font=_font("PlusJakartaSans-Bold.ttf", 26), fill=soft, anchor="mm")
        y += card_h + 56

    # the runners-up
    fr = _font("PlusJakartaSans-Bold.ttf", 44)
    for i, r in enumerate(d["top"][1:4], start=2):  # three at most: the month chart sits below
        dr.text((X, y + 34), f"{i}", font=_font("BricolageGrotesque-ExtraBold.ttf", 54), fill=soft, anchor="lm")
        em = _emoji(TYPE_EMOJI.get(r["type"], "📍"), 50)
        layer.alpha_composite(em, (X + 70, y + 34 - em.height // 2))
        right = f"{r['score']:.1f}" if r["score"] is not None else ""
        rw = int(dr.textlength(right, font=fr)) if right else 0
        dr.text((X + 140, y + 34), _ellipsize(dr, r["name"], fr, W - 2 * X - 160 - rw), font=fr, fill=white,
                anchor="lm")
        if right:
            dr.text((W - X, y + 34), right, font=fr, fill=white, anchor="rm")
        y += 84

    # months: twelve little bars, the busiest one bright
    by = 1690
    months = d["months"]
    peak = max(months) or 1
    bw, gap = 58, 20
    for m in range(12):
        h = 12 + int(120 * months[m] / peak)
        x0 = X + m * (bw + gap)
        on = m == d["busiest_month"] and months[m] > 0
        dr.rounded_rectangle((x0, by - h, x0 + bw, by), radius=14, fill=(255, 255, 255, 250 if on else 70))
        dr.text((x0 + bw // 2, by + 30), "JFMAMJJASOND"[m], font=_font("PlusJakartaSans-Bold.ttf", 28),
                fill=white if on else soft, anchor="mm")
    if d["busiest_name"]:
        dr.text((X, by - 200), f"Busiest month: {d['busiest_name']}", font=_font("PlusJakartaSans-Bold.ttf", 40),
                fill=white)

    # footer
    ff = _font("PlusJakartaSans-Bold.ttf", 36)
    foot = "Save places from any link · Spotlist"
    dr.text((W // 2, 1820), foot, font=ff, fill=soft, anchor="mm")

    img = Image.alpha_composite(img, layer).convert("RGB")
    buf = io.BytesIO()
    img.save(buf, "JPEG", quality=90, optimize=True, progressive=True)
    return buf.getvalue()

