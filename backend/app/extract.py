"""Turn a shared link (reel, video, Maps link, article) into a list of places.

1. read the link: Google Maps links are parsed directly; social posts and web
   pages are read for their caption / text (oEmbed or Open Graph tags);
2. Claude reads that text and lists the places it mentions;
3. each place is matched to a real location (see places.py).
"""
import html
import json
import logging
import math
import os
import re
import threading
import time
from dataclasses import dataclass, field
from typing import Literal
from urllib.parse import parse_qs, parse_qsl, unquote_plus, urlencode, urlparse, urlunparse

import anthropic
import httpx
from pydantic import BaseModel

from . import netguard, places

MODEL = os.environ.get("SPOTLIST_MODEL", "claude-opus-5-5")
EFFORT = os.environ.get("SPOTLIST_EFFORT", "low")
BROWSER_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
APP_UA = "Spotlist/0.1 (personal place saver)"
PREVIEW_UA = "facebookexternalhit/1.1 (+http://www.facebook.com/externalhit_uatext.php)"
MAX_PAGE_CHARS = 60_000  # page text sent to the model; captions are far shorter
MAX_PAGE_BYTES = 3_000_000   # what we download of any page; the rest isn't needed (a YouTube page is about 1.5 MB)
MAX_IMAGE_BYTES = 5_000_000
PAGE_SECONDS = 25            # a page that trickles in slower than this is given up on

log = logging.getLogger("spotlist")


def official_only() -> bool:
    """SPOTLIST_READING=official: read posts only in ways their sites offer to apps. TikTok and YouTube then give the
    caption or title through their public embed service, other pages are opened under Spotlist's own name, and Instagram
    posts aren't opened at all (it offers apps no way to read them): people paste the caption or share a screenshot.
    Unset, Spotlist opens the post's public page the way a link preview does and finds far more."""
    return os.environ.get("SPOTLIST_READING", "").strip().lower() == "official"


INSTAGRAM_CLOSED = "Instagram doesn't let apps open its posts. Paste the caption or share a screenshot, and we'll find the place."

PlaceType = Literal["restaurant", "cafe", "bar", "food", "attraction", "nature", "shopping",
                    "accommodation", "event", "activity", "other"]


class ExtractError(Exception):
    """A failure the user should see, worded for them."""


WAIT_MESSAGE = ("Spotlist can't read links right now. We've kept this one and will pin it as soon as we can. "
                "Google Maps links still work.")


class TryLater(ExtractError):
    """Nothing wrong with the post: reading is down or busy, so the link is kept and read again later (reader.py).
    outage: it won't work for any other link either until someone puts it right."""

    def __init__(self, message: str = WAIT_MESSAGE, *, outage: bool = False):
        super().__init__(message)
        self.outage = outage


class SiteDown(TryLater):
    """The post's own site didn't answer."""


_SITES = {"instagram": "Instagram", "tiktok": "TikTok", "youtube": "YouTube"}


# ---------------------------------------------------------------- is reading working?
_problem: str | None = None   # "credit" (the account ran out) | "auth" (the key is refused) | None
_problem_lock = threading.Lock()


def problem_with(e: Exception) -> str | None:
    """Does this failure mean every request will fail until someone tops up the account or fixes the key?"""
    status = getattr(e, "status_code", None)
    text = str(e).lower()
    if status == 402 or (status in (400, 403, 429) and ("credit balance is too low" in text or "usage limits" in text)):
        return "credit"
    return "auth" if status in (401, 403) else None


def note_failure(e: Exception) -> str | None:
    """Remember an outage, so /api/health can report it. Logged once when it starts, never with the key."""
    global _problem
    p = problem_with(e)
    if p:
        with _problem_lock:
            changed, _problem = _problem != p, p
        if changed:
            log.error("Reading is down: %s", "the Anthropic account is out of credit" if p == "credit"
                      else f"the Anthropic key was refused ({getattr(e, 'status_code', '')})")
    return p


def note_success() -> None:
    global _problem
    if _problem:
        with _problem_lock:
            was, _problem = _problem, None
        if was:
            log.warning("Reading works again")


def ai_problem() -> str | None:
    return _problem


def check_again() -> bool:
    """One tiny request to see whether an outage is over, for when no link is waiting to find out."""
    if not ai_available():
        return False
    try:
        anthropic.Anthropic().messages.create(model=MODEL, max_tokens=1, messages=[{"role": "user", "content": "Hi"}])
    except anthropic.APIStatusError as e:
        return not note_failure(e) and _problem is None
    except anthropic.APIError:
        return False
    note_success()
    return True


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
        m = re.search(r"instagram\.com/share/((?:[a-z]+/)?[A-Za-z0-9_-]+)", url)
        if m:  # its code isn't the post's own: only opening the link tells which post it is (see read_link)
            return f"https://www.instagram.com/share/{m.group(1)}/"
        m = re.search(r"instagram\.com/(?:[A-Za-z0-9_.]+/)?(reels?|p|tv)/([A-Za-z0-9_-]+)", url)
        if m:
            kind = "reel" if m.group(1).startswith("reel") else m.group(1)
            return f"https://www.instagram.com/{kind}/{m.group(2)}/"
    if classify(url) == "tiktok":
        m = re.search(r"tiktok\.com/(@[^/?#]+)/(video|photo)/(\d+)", url)
        if m:
            return f"https://www.tiktok.com/{m.group(1)}/{m.group(2)}/{m.group(3)}"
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


# ---------------------------------------------------------------- fetching
@dataclass
class Page:
    status: int
    text: str
    url: str  # where we ended up after redirects


def fetch(client: httpx.Client, url: str, headers: dict | None = None, *, max_bytes: int = MAX_PAGE_BYTES,
          seconds: float = PAGE_SECONDS) -> tuple[int, bytes, httpx.Headers, str]:
    """GET a page without ever holding more than max_bytes of it or waiting longer than `seconds` in all.
    Returns (status, first max_bytes of the body, headers, final address)."""
    deadline = time.monotonic() + seconds
    got, size = [], 0
    with client.stream("GET", url, headers=headers or {}, follow_redirects=True) as r:
        for chunk in r.iter_bytes():
            got.append(chunk[:max_bytes - size])
            size += len(got[-1])
            if size >= max_bytes:
                break
            if time.monotonic() > deadline:
                raise httpx.ReadTimeout("the page took too long", request=r.request)
        return r.status_code, b"".join(got), r.headers, str(r.url)


def _get_page(client: httpx.Client, url: str, ua: str) -> Page:
    headers = {"User-Agent": ua, "Accept-Language": "en"}
    if not hasattr(client, "stream"):  # a stand-in client in the tests
        r = client.get(url, headers=headers, follow_redirects=True)
        return Page(r.status_code, r.text, str(getattr(r, "url", url)))
    status, body, h, final = fetch(client, url, headers)
    if h.get("content-type", "").lower().startswith(("image/", "video/", "audio/", "font/", "application/pdf",
                                                     "application/zip", "application/octet-stream")):
        return Page(status, "", final)  # a file, not a page
    m = re.search(r"charset=[\"']?([\w-]+)", h.get("content-type", ""), re.I) or re.search(
        rb"<meta[^>]+charset=[\"']?([\w-]+)", body[:3000], re.I)
    enc = m.group(1) if m else "utf-8"
    try:
        return Page(status, body.decode(enc if isinstance(enc, str) else enc.decode("ascii"), "replace"), final)
    except LookupError:
        return Page(status, body.decode("utf-8", "replace"), final)


def fetch_image(client: httpx.Client, url: str) -> tuple[str, bytes] | None:
    """(type, bytes) of a picture on the web, or None when it isn't one, is too big or can't be had."""
    if not url.startswith(("http://", "https://")):
        return None
    try:
        status, data, h, _ = fetch(client, url, max_bytes=MAX_IMAGE_BYTES + 1)
    except (httpx.HTTPError, httpx.InvalidURL):
        return None
    mime = h.get("content-type", "").split(";")[0].strip().lower()
    if status != 200 or len(data) > MAX_IMAGE_BYTES or mime not in ("image/jpeg", "image/png", "image/webp", "image/gif"):
        return None
    return mime, data


# ---------------------------------------------------------------- google maps
@dataclass
class MapsPin:
    name: str
    lat: float | None
    lng: float | None
    final_url: str
    exact: bool = True   # False: only the middle of the map when it was shared, or a rough area
    rough_km: float = 0  # how far off an inexact position can be
    address: str = ""    # when the link has the whole "Toit, 298, 100 Feet Rd, Indiranagar, Bengaluru"


def _cell_centre(cell: int) -> tuple[float, float] | None:
    """The middle of an S2 cell. The first half of a Google place id (0x3bae...:0x...) is the cell the place is
    filed under: usually a few hundred metres off, at worst a few km, which is enough to look for the name nearby."""
    face = cell >> 61
    if face > 5 or not cell & ((1 << 61) - 1):
        return None
    level = 30 - ((cell & -cell).bit_length() - 1) // 2
    if level < 10:
        return None
    turns = ((0, 1, 3, 2), (0, 2, 3, 1), (3, 2, 0, 1), (3, 1, 0, 2))
    o, i, j = face & 1, 0, 0
    for k in range(level):
        pos = (cell >> (59 - 2 * k)) & 3
        ij = turns[o][pos]
        i, j = (i << 1) | (ij >> 1), (j << 1) | (ij & 1)
        o ^= (1, 0, 0, 3)[pos]

    def uv(a: int) -> float:
        t = (a + 0.5) / (1 << level)
        return (4 * t * t - 1) / 3 if t >= 0.5 else (1 - 4 * (1 - t) ** 2) / 3
    u, v = uv(i), uv(j)
    x, y, z = ((1, u, v), (-u, 1, v), (-u, -v, 1), (-1, -v, -u), (v, -1, -u), (v, u, -1))[face]
    return math.degrees(math.atan2(z, math.hypot(x, y))), math.degrees(math.atan2(y, x))


def _in_range(lat: float, lng: float) -> bool:
    return -90 <= lat <= 90 and -180 <= lng <= 180 and (lat, lng) != (0.0, 0.0)


_LATLNG = re.compile(r"\s*(?:loc:)?\s*(-?\d{1,3}(?:\.\d+)?)\s*,\s*(-?\d{1,3}(?:\.\d+)?)\s*")


def parse_google_maps(url: str, client: httpx.Client) -> MapsPin:
    final = url
    if classify(url) == "google_maps" and urlparse(url).hostname in ("maps.app.goo.gl", "goo.gl"):
        if hasattr(client, "stream"):
            with client.stream("GET", url, follow_redirects=True) as r:  # only where it leads, not the page
                final = str(r.url)
        else:
            final = str(client.get(url, follow_redirects=True).url)
    p = urlparse(final)
    if (p.hostname or "").startswith("consent.") and parse_qs(p.query).get("continue"):
        final = parse_qs(p.query)["continue"][0]
        p = urlparse(final)
    name, lat, lng, exact, rough = "", None, None, True, 0.0
    m = re.search(r"/maps/place/([^/@]+)", p.path)
    if m:
        name = unquote_plus(m.group(1))
    # The last pair is the place itself: an earlier one is what was searched for on the way there.
    pairs = re.findall(r"!3d(-?\d+(?:\.\d+)?)!4d(-?\d+(?:\.\d+)?)", final)
    if pairs:
        lat, lng = float(pairs[-1][0]), float(pairs[-1][1])
    q = parse_qs(p.query)
    typed = [q[key][0] for key in ("q", "query", "destination") if q.get(key)]
    for val in [name] + typed if name else typed:
        mm = _LATLNG.fullmatch(val)
        if mm and lat is None:
            lat, lng = float(mm.group(1)), float(mm.group(2))
        if mm and val == name:
            name = ""
        elif not mm and not name:
            name = val
    if not name:
        m = re.search(r"/maps/search/([^/@]+)", p.path)
        if m:
            name = unquote_plus(m.group(1))
            mm = _LATLNG.fullmatch(name)
            if mm:
                name = ""
                if lat is None:
                    lat, lng = float(mm.group(1)), float(mm.group(2))
    if lat is None:  # no pin: the middle of the map on their screen, or the area hidden in the place's id
        m = re.search(r"@(-?\d+\.\d+),(-?\d+\.\d+)", final)
        cell = re.search(r"(?<![0-9a-f])0x([0-9a-f]{8,16}):0x[0-9a-f]+", unquote_plus(final), re.I)
        centre = _cell_centre(int(cell.group(1), 16)) if cell else None
        if m:
            lat, lng, exact, rough = float(m.group(1)), float(m.group(2)), False, 3.0
        elif centre:
            (lat, lng), exact, rough = centre, False, 5.0
    if lat is not None and not _in_range(lat, lng):
        lat = lng = None
        exact, rough = True, 0.0
    if not name and (lat is None or not exact and rough > 3):
        raise ExtractError("That Google Maps link doesn't point at a place. Open the place in Maps and share it again.")
    address = ""
    if "," in name:  # links shared from a phone carry the address after the name
        first, rest = (x.strip() for x in name.split(",", 1))
        if rest and re.search(r"[^\W\d_]{2}", first) and not places.names_a_spot(first):
            name, address = first, rest
    return MapsPin(name=name, lat=lat, lng=lng, final_url=final, exact=exact, rough_km=rough, address=address)


# ---------------------------------------------------------------- page reading
@dataclass
class Content:
    title: str = ""
    caption: str = ""
    author: str = ""
    thumbnail_url: str = ""
    body: str = ""
    url: str = ""                                     # the post's own address, when a short link led to it
    extra: list[str] = field(default_factory=list)    # more of the post: text on screen, tagged place, what is said


def _meta(page: str, prop: str) -> str:
    tag = r'<meta\b(?=[^>]*\b(?:property|name)=["\']%s["\'])' % re.escape(prop)
    m = re.search(tag + r'[^>]*?\bcontent=(?:"([^"]*)"|\'([^\']*)\')', page, re.I)
    return html.unescape(m.group(1) if m.group(1) is not None else m.group(2)).strip() if m else ""


def _visible_text(page: str) -> str:
    page = re.sub(r"(?is)<(script|style|noscript|svg|nav|footer|header)[^>]*>.*?</\1>", " ", page)
    text = html.unescape(re.sub(r"(?s)<[^>]+>", " ", page))
    return re.sub(r"\s+", " ", text).strip()


def _oembed(client: httpx.Client, endpoint: str, url: str) -> dict:
    try:
        r = client.get(endpoint, params={"url": url, "format": "json"})
        d = r.json() if r.status_code == 200 else {}
        return d if isinstance(d, dict) else {}
    except (httpx.HTTPError, ValueError):
        return {}


def youtube_description(page: str) -> str:
    """The whole description. The page's own tags hold only its first line or two, and food videos list their places
    further down. "" when YouTube lays its pages out differently one day."""
    key = '"shortDescription":'
    at = page.find(key)
    if at < 0:
        return ""
    try:
        text, _ = json.JSONDecoder().raw_decode(page[at + len(key):].lstrip())
    except ValueError:
        return ""
    return text.strip() if isinstance(text, str) else ""


def _tiktok_item(page: str) -> dict:
    """The post's own data inside a TikTok page, or {} when it isn't there."""
    m = re.search(r'<script[^>]+id="__UNIVERSAL_DATA_FOR_REHYDRATION__"[^>]*>(.*?)</script>', page, re.S)
    if not m:
        return {}
    try:
        item = json.loads(m.group(1))["__DEFAULT_SCOPE__"]["webapp.video-detail"]["itemInfo"]["itemStruct"]
    except (ValueError, KeyError, TypeError):
        return {}
    return item if isinstance(item, dict) else {}


def _vtt_text(vtt: str) -> str:
    lines: list[str] = []
    for ln in vtt.splitlines():
        ln = re.sub(r"<[^>]+>", "", ln).strip()
        if ln and "-->" not in ln and not ln.isdigit() and not ln.startswith(("WEBVTT", "NOTE")) and (
                not lines or lines[-1] != ln):
            lines.append(ln)
    return " ".join(lines)


def read_tiktok(page: str, c: Content, client: httpx.Client) -> None:
    """What TikTok's page says beyond the caption: words on the video, the tagged place, what is said in it.
    Each part is optional, and anything that looks different from what we expect is skipped."""
    item = _tiktok_item(page)

    def dig(o, *path):
        for k in path:
            o = o.get(k) if isinstance(o, dict) else o[k] if isinstance(o, list) and isinstance(k, int) and len(o) > k else None
        return o

    def text(o) -> str:
        return o.strip() if isinstance(o, str) else ""

    c.caption = text(dig(item, "desc")) or c.caption
    c.author = c.author or text(dig(item, "author", "uniqueId")) or text(dig(item, "author", "nickname"))
    c.thumbnail_url = c.thumbnail_url or text(dig(item, "video", "originCover")) or text(dig(item, "video", "cover")) \
        or text(dig(item, "imagePost", "cover", "imageURL", "urlList", 0))
    title = text(dig(item, "imagePost", "title"))
    if title and title not in c.caption:
        c.extra.append(f"Title on the post: {title}")
    words = [text(t) for s in (dig(item, "stickersOnItem") or []) if isinstance(s, dict)
             for t in (s.get("stickerText") or []) if text(t)]
    if words:
        c.extra.append("Text on the video: " + " / ".join(dict.fromkeys(words))[:3000])
    poi = dig(item, "poi")
    if isinstance(poi, dict) and text(poi.get("name")):
        where = [text(poi.get(k)) for k in ("name", "address", "city", "province", "country")]
        c.extra.append("Tagged place: " + ", ".join(dict.fromkeys(x for x in where if x)))
    subs = [s for s in (dig(item, "video", "subtitleInfos") or []) if isinstance(s, dict) and text(s.get("Url"))
            and text(s.get("Format")).lower() in ("", "webvtt")]
    # What was really said first ("ASR"), before TikTok's translations of it.
    subs.sort(key=lambda s: (s.get("Source") != "ASR", not text(s.get("LanguageCodeName")).startswith("eng")))
    if subs:
        try:
            p = _get_page(client, text(subs[0]["Url"]), BROWSER_UA)
            said = _vtt_text(p.text) if p.status == 200 else ""
        except (httpx.HTTPError, httpx.InvalidURL):
            said = ""
        if said:
            c.extra.append(f"Said in the video: {said[:6000]}")


_HIDDEN_LOCATION = re.compile(
    r"(comment|dm|message|reply)\W{0,4}(me\W{0,3})?(for\W{0,3}(the\W{0,3})?)?[\"'“”‘’]?\s*"
    r"(loc|location|address|place|name|link|details)\b"
    r"|location\s+(in|on)\s+(bio|comments?|pinned|dm)",
    re.I,
)


def hides_location(text: str) -> bool:
    """True when a creator withholds the place ("Comment 'loc'", "DM for location", "location in bio")."""
    return bool(_HIDDEN_LOCATION.search(text or ""))


def _own_address(url: str, kind: str, page: str, final: str) -> str:
    """Where a share link really leads: "https://www.instagram.com/share/reel/BAx/" -> ".../reel/ABC/". "" if the
    link already was the post's own address, or if we can't tell."""
    own = re.compile(r"/(?:reel|p|tv)/[A-Za-z0-9_-]+/$" if kind == "instagram" else r"/(?:video|photo)/\d+$")
    canon = re.search(r'<link[^>]+rel="canonical"[^>]+href="([^"]+)"', page)
    for found in (final, _meta(page, "og:url"), html.unescape(canon.group(1)) if canon else ""):
        if found and classify(found) == kind:
            n = normalize_url(found)
            if own.search(n) and "/share/" not in n:
                return n if n != normalize_url(url) else ""
    return ""


def read_link(url: str, kind: str, client: httpx.Client) -> Content:
    c = Content()
    # Sites disagree: some refuse anything that isn't a browser, others (Wikipedia) refuse a
    # browser name that isn't really one. Try the likely one first, then the other.
    uas = [PREVIEW_UA] if kind == "instagram" else [BROWSER_UA, APP_UA]
    if official_only():
        if kind == "instagram":
            raise ExtractError(INSTAGRAM_CLOSED)
        uas = [] if kind in ("tiktok", "youtube") else [APP_UA]
    page = ""
    down = False  # the site itself didn't answer: worth another try later
    unreachable = False  # we couldn't even connect to it
    for ua in uas:
        try:
            r = _get_page(client, url, ua)
            page = r.text if r.status == 200 else ""
            down = r.status in (408, 429) or r.status >= 500
            if kind in ("instagram", "tiktok") and not c.url:
                c.url = _own_address(url, kind, page, r.url)
        except netguard.BlockedURL:
            page, down = "", False
        except httpx.InvalidURL:
            raise ExtractError("We couldn't read anything from that link.") from None
        except (httpx.ConnectTimeout, httpx.ConnectError):
            page, down, unreachable = "", True, True
            break  # nobody is home: asking under another name, or for the preview, would only wait as long again
        except httpx.HTTPError:
            page, down = "", True
        if page:
            break
    if kind == "tiktok":
        o = {} if unreachable else _oembed(client, "https://www.tiktok.com/oembed", c.url or url)
        c.caption, c.author, c.thumbnail_url = o.get("title") or "", o.get("author_name") or "", o.get("thumbnail_url") or ""
        try:
            read_tiktok(page, c, client)
        except (AttributeError, KeyError, TypeError, ValueError, IndexError):
            log.warning("TikTok's page has a new layout: read only the caption")
    elif kind == "youtube":
        o = _oembed(client, "https://www.youtube.com/oembed", url)
        c.title, c.author, c.thumbnail_url = o.get("title") or "", o.get("author_name") or "", o.get("thumbnail_url") or ""
        c.caption = youtube_description(page)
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
        if c.thumbnail_url and not c.thumbnail_url.startswith("http"):  # "/covers/1.jpg"
            try:
                c.thumbnail_url = str(httpx.URL(url).join(c.thumbnail_url))
            except (httpx.InvalidURL, ValueError):
                c.thumbnail_url = ""
        if kind == "web":
            c.body = _visible_text(page)[:MAX_PAGE_CHARS]
    if not (c.caption or c.title or c.body or c.extra):
        if kind == "instagram" and not down:
            raise ExtractError("Instagram didn't let us read this post. Paste the caption and try again.")
        if down:
            raise SiteDown(f"{_SITES.get(kind, 'That page')} isn't answering right now. "
                           "We've kept this link and will try again soon.")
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
        raise TryLater(outage=True)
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
    except anthropic.APIConnectionError as e:
        log.warning("reading failed: %s", type(e).__name__)
        raise TryLater() from None
    except anthropic.APIStatusError as e:
        if note_failure(e):
            raise TryLater(outage=True) from None
        log.warning("reading failed: %s %s", e.status_code, type(e).__name__)
        if e.status_code in (400, 413, 422):  # it's this post it can't take, and that won't change
            raise ExtractError("We couldn't read this one. Paste the place's name or caption and try again.") from None
        raise TryLater() from None
    note_success()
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
    parts += c.extra
    if pasted:
        parts.append(f"Text the user pasted: {pasted}")
    if c.body:
        parts.append(f"Page text: {c.body}")
    return "\n".join(parts)


def dumps(o) -> str:
    return json.dumps(o, ensure_ascii=False)
