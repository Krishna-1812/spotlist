"""Turn a shared link (reel, video, Maps link, article) into a list of places.

1. read the link: Google Maps links are parsed directly; social posts and web
   pages are read for their caption / text (oEmbed or Open Graph tags);
2. Claude reads that text and lists the places it mentions;
3. each place is matched to a real location (see places.py).
"""
import html
import json
import os
import re
from dataclasses import dataclass
from typing import Literal
from urllib.parse import parse_qs, parse_qsl, unquote_plus, urlencode, urlparse, urlunparse

import anthropic
import httpx
from pydantic import BaseModel

MODEL = os.environ.get("SPOTLIST_MODEL", "claude-opus-5-5")
EFFORT = os.environ.get("SPOTLIST_EFFORT", "low")
BROWSER_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
APP_UA = "Spotlist/0.1 (personal place saver)"
PREVIEW_UA = "facebookexternalhit/1.1 (+http://www.facebook.com/externalhit_uatext.php)"
MAX_PAGE_CHARS = 60_000  # page text sent to the model; captions are far shorter

PlaceType = Literal["restaurant", "cafe", "bar", "food", "attraction", "nature", "shopping",
                    "accommodation", "event", "activity", "other"]


class ExtractError(Exception):
    """A failure the user should see, worded for them."""


# ---------------------------------------------------------------- link kinds
def classify(url: str) -> str:
    host = (urlparse(url).hostname or "").lower().removeprefix("www.").removeprefix("m.")
    if host in ("maps.app.goo.gl", "goo.gl") or host.startswith("maps.google.") or (
        host.startswith("google.") and urlparse(url).path.startswith("/maps")):
        return "google_maps"
    if host.endswith("instagram.com") or host == "instagr.am":
        return "instagram"
    if host.endswith("tiktok.com"):
        return "tiktok"
    if host in ("youtube.com", "youtu.be") or host.endswith(".youtube.com"):
        return "youtube"
    return "web"


URL_RE = re.compile(r"https?://[^\s<>\"']+")


# Share-tracking parameters apps add to links; they change per share, so the same post looks like a new link.
_TRACKING_PARAMS = {"igsh", "igshid", "si", "fbclid", "gclid", "feature", "_r", "_t", "is_from_webapp",
                    "sender_device", "share_app_id", "share_link_id", "ref_src", "mibextid"}


def normalize_url(url: str) -> str:
    """The same post shared twice should give the same URL: drop tracking parameters and the fragment, and use
    Instagram's canonical post URL (https://www.instagram.com/reel/ABC/)."""
    if classify(url) == "instagram":
        m = re.search(r"instagram\.com/(?:[A-Za-z0-9_.]+/)?(reels?|p|tv)/([A-Za-z0-9_-]+)", url)
        if m:
            kind = "reel" if m.group(1).startswith("reel") else m.group(1)
            return f"https://www.instagram.com/{kind}/{m.group(2)}/"
    u = urlparse(url)
    keep = [(k, v) for k, v in parse_qsl(u.query, keep_blank_values=True)
            if k.lower() not in _TRACKING_PARAMS and not k.lower().startswith("utm_")]
    if classify(url) == "youtube":
        # The app shares youtu.be/ID or youtube.com/shorts/ID, a browser www. or m.youtube.com/watch?v=ID: one video.
        vid = dict(keep).get("v") if u.path == "/watch" else None
        m = re.fullmatch(r"/(shorts|live|embed)/([A-Za-z0-9_-]{6,})/?", u.path)
        if (u.hostname or "").lower() == "youtu.be":
            vid = u.path.strip("/") or None
        elif m:
            vid = m.group(2)
        if vid and re.fullmatch(r"[A-Za-z0-9_-]{6,}", vid):
            rest = [(k, v) for k, v in keep if k != "v"]
            if m and m.group(1) == "shorts":
                return urlunparse(("https", "www.youtube.com", f"/shorts/{vid}", "", urlencode(rest), ""))
            return urlunparse(("https", "www.youtube.com", "/watch", "", urlencode([("v", vid), *rest]), ""))
    return urlunparse(u._replace(query=urlencode(keep), fragment=""))


def first_url(text: str) -> str | None:
    m = URL_RE.search(text or "")
    return m.group(0).rstrip(").,;!?") if m else None


# ---------------------------------------------------------------- google maps
@dataclass
class MapsPin:
    name: str
    lat: float | None
    lng: float | None
    final_url: str


def parse_google_maps(url: str, client: httpx.Client) -> MapsPin:
    final = url
    if classify(url) == "google_maps" and urlparse(url).hostname in ("maps.app.goo.gl", "goo.gl"):
        r = client.get(url, follow_redirects=True)
        final = str(r.url)
    p = urlparse(final)
    name, lat, lng = "", None, None
    m = re.search(r"/maps/place/([^/@]+)", p.path)
    if m:
        name = unquote_plus(m.group(1))
    m = re.search(r"!3d(-?\d+\.\d+)!4d(-?\d+\.\d+)", final) or re.search(r"@(-?\d+\.\d+),(-?\d+\.\d+)", final)
    if m:
        lat, lng = float(m.group(1)), float(m.group(2))
    q = parse_qs(p.query)
    for key in ("q", "query", "destination"):
        if not name and q.get(key):
            val = q[key][0]
            mm = re.fullmatch(r"\s*(-?\d+\.\d+)\s*,\s*(-?\d+\.\d+)\s*", val)
            if mm:
                lat, lng = float(mm.group(1)), float(mm.group(2))
            else:
                name = val
    if not name:
        m = re.search(r"/maps/search/([^/@]+)", p.path)
        if m:
            name = unquote_plus(m.group(1))
    if not name and lat is None:
        raise ExtractError("That Google Maps link doesn't point at a place. Open the place in Maps and share it again.")
    return MapsPin(name=name, lat=lat, lng=lng, final_url=final)


# ---------------------------------------------------------------- page reading
@dataclass
class Content:
    title: str = ""
    caption: str = ""
    author: str = ""
    thumbnail_url: str = ""
    body: str = ""


def _meta(page: str, prop: str) -> str:
    m = re.search(
        r'<meta[^>]+(?:property|name)=["\']%s["\'][^>]*content=["\']([^"\']*)["\']' % re.escape(prop), page, re.I
    ) or re.search(
        r'<meta[^>]+content=["\']([^"\']*)["\'][^>]*(?:property|name)=["\']%s["\']' % re.escape(prop), page, re.I)
    return html.unescape(m.group(1)).strip() if m else ""


def _visible_text(page: str) -> str:
    page = re.sub(r"(?is)<(script|style|noscript|svg|nav|footer|header)[^>]*>.*?</\1>", " ", page)
    text = html.unescape(re.sub(r"(?s)<[^>]+>", " ", page))
    return re.sub(r"\s+", " ", text).strip()


def _oembed(client: httpx.Client, endpoint: str, url: str) -> dict:
    try:
        r = client.get(endpoint, params={"url": url, "format": "json"})
        return r.json() if r.status_code == 200 else {}
    except (httpx.HTTPError, ValueError):
        return {}


_HIDDEN_LOCATION = re.compile(
    r"(comment|dm|message|reply)\W{0,4}(me\W{0,3})?(for\W{0,3}(the\W{0,3})?)?[\"'“”‘’]?\s*"
    r"(loc|location|address|place|name|link|details)\b"
    r"|location\s+(in|on)\s+(bio|comments?|pinned|dm)",
    re.I,
)


def hides_location(text: str) -> bool:
    """True when a creator withholds the place ("Comment 'loc'", "DM for location", "location in bio")."""
    return bool(_HIDDEN_LOCATION.search(text or ""))


def read_link(url: str, kind: str, client: httpx.Client) -> Content:
    c = Content()
    if kind == "tiktok":
        o = _oembed(client, "https://www.tiktok.com/oembed", url)
        c.caption, c.author, c.thumbnail_url = o.get("title", ""), o.get("author_name", ""), o.get("thumbnail_url", "")
    elif kind == "youtube":
        o = _oembed(client, "https://www.youtube.com/oembed", url)
        c.title, c.author, c.thumbnail_url = o.get("title", ""), o.get("author_name", ""), o.get("thumbnail_url", "")
    # Sites disagree: some refuse anything that isn't a browser, others (Wikipedia) refuse a
    # browser name that isn't really one. Try the likely one first, then the other.
    uas = [PREVIEW_UA] if kind == "instagram" else [BROWSER_UA, APP_UA]
    page = ""
    for ua in uas:
        try:
            r = client.get(url, headers={"User-Agent": ua, "Accept-Language": "en"}, follow_redirects=True)
            page = r.text if r.status_code == 200 else ""
        except httpx.HTTPError:
            page = ""
        if page:
            break
    if page:
        c.title = c.title or _meta(page, "og:title") or _meta(page, "twitter:title")
        desc = _meta(page, "og:description") or _meta(page, "description")
        if kind == "instagram":
            # og:description looks like: 1,234 likes, 56 comments - user on May 1, 2026: "caption..."
            m = re.search(r':\s*"(.*)"\s*\.?\s*$', desc, re.S)
            c.caption = m.group(1) if m else desc
            m = re.search(r"-\s*([A-Za-z0-9_.]+)\s+on\s", desc)
            c.author = c.author or (m.group(1) if m else "")
        else:
            c.caption = c.caption or desc
        c.thumbnail_url = c.thumbnail_url or _meta(page, "og:image")
        if kind == "web":
            c.body = _visible_text(page)[:MAX_PAGE_CHARS]
    if not (c.caption or c.title or c.body):
        if kind == "instagram":
            raise ExtractError("Instagram didn't let us read this post. Paste the caption and try again.")
        raise ExtractError("We couldn't read anything from that link.")
    return c


# ---------------------------------------------------------------- Claude
class ExtractedPlace(BaseModel):
    name: str
    type: PlaceType
    city: str
    country: str
    address_hint: str
    why: str
    recommended: list[str]
    price_hint: str


class Extraction(BaseModel):
    summary: str
    places: list[ExtractedPlace]
    # True when the content clearly features one specific real place (a stall, cafe, shop...) but never names it,
    # e.g. "Comment 'loc' for the address". This is what makes it worth checking comments and the web.
    unnamed_place: bool = False


SYSTEM = """You read travel and food content (social media captions, video titles, articles) and list the real-world places it recommends or features.

Rules:
- Only include specific, findable places: a named restaurant, cafe, bar, hotel, museum, park, beach, viewpoint, market, shop or event venue. Skip generic mentions ("a cute cafe", "the beach") and skip the creator's own name or brand.
- name: the place's own name as it is written on its signage and on maps, with its usual spelling and punctuation (for example "Brahmin's Coffee Bar" even if the text says "brahmins coffee bar"). If you are not sure of the official spelling, keep the text's.
- city and country: from the text, or your best inference from context. Use "" when you can't tell.
- address_hint: street, neighbourhood or landmark from the text that helps find the place; "" if none.
- why: one short sentence on why the content recommends it, in plain words.
- recommended: dishes, drinks or things to do there that the content mentions; empty if none.
- price_hint: any price or cost the content gives for this place, else "".
- summary: one sentence describing what the content is about.
- If the content names no places, return an empty places list.
- unnamed_place: true only when the content is clearly about one specific real place (a particular stall, restaurant, cafe, shop, stay or spot) that it doesn't name, for example a food reel that says "comment for location". False for general content, memes, recipes, or when the places are named."""


def ai_available() -> bool:
    return bool(os.environ.get("ANTHROPIC_API_KEY") or os.environ.get("ANTHROPIC_AUTH_TOKEN"))


def ask_claude(system: str, content, output_format, *, tools: list | None = None, effort: str = EFFORT,
               max_tokens: int = 16000):
    """One structured Claude call with the app's error messages. Returns (parsed, response)."""
    if not ai_available():
        raise ExtractError("Reading posts is switched off right now. Google Maps links still work.")
    client = anthropic.Anthropic()
    extra = {"tools": tools} if tools else {}
    try:
        resp = client.beta.messages.parse(
            model=MODEL,
            max_tokens=max_tokens,
            system=system,
            messages=[{"role": "user", "content": content}],
            output_format=output_format,
            output_config={"effort": effort},
            betas=["server-side-fallback-2026-07-01"],
            fallbacks="default",
            **extra,
        )
    except anthropic.RateLimitError:
        raise ExtractError("Lots of people are saving right now. Try again in a minute.")
    except anthropic.APIConnectionError:
        raise ExtractError("We couldn't read this one just now. Try again in a moment.")
    except anthropic.APIStatusError as e:
        raise ExtractError("We couldn't read this one just now. Try again in a moment.")
    if resp.stop_reason == "refusal" or resp.parsed_output is None:
        raise ExtractError("We couldn't pick out places from this post.")
    return resp.parsed_output, resp


def extract_places(text: str) -> Extraction:
    parsed, _ = ask_claude(SYSTEM, f"<content>\n{text}\n</content>", Extraction)
    return parsed


def content_to_prompt(kind: str, url: str, c: Content, pasted: str = "") -> str:
    parts = [f"Source: {kind} ({url})"]
    if c.author:
        parts.append(f"Creator: {c.author}")
    if c.title:
        parts.append(f"Title: {c.title}")
    if c.caption:
        parts.append(f"Caption: {c.caption}")
    if pasted:
        parts.append(f"Text the user pasted: {pasted}")
    if c.body:
        parts.append(f"Page text: {c.body}")
    return "\n".join(parts)


def dumps(o) -> str:
    return json.dumps(o, ensure_ascii=False)
