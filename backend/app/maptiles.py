"""Where the app's map tiles come from. The app picks them up at launch and after signing in, so the map can move
to another provider without an app update.

Google Maps (Map Tiles API), when GOOGLE_MAPS_TILES_KEY is set:
GOOGLE_MAPS_TILES_KEY       an API key allowed only the Map Tiles API. It travels in every tile's URL, so it
                            reaches every phone that shows a map: give it nothing else, and cap its daily tiles in
                            the Cloud console. Only signed-in people are given it.
SPOTLIST_MAP_REGION         the country whose view of borders and names the map shows (two letters, default IN).
The server asks Google for a session per theme (light and dark, each styled to the app's palette), keeps it in the
database so a deploy doesn't throw away every phone's tile cache, and renews it a few days before it expires.

Any other provider:
SPOTLIST_TILES_URL          a tile URL template with {z}, {x} and {y}, plus {r} where the provider has sharp tiles
                            for high-density screens ("@2x"), e.g.
                            https://api.maptiler.com/maps/dataviz/{z}/{x}/{y}{r}.png?key=...
SPOTLIST_TILES_URL_DARK     the provider's dark style, for the app's dark mode. Without it, dark mode darkens the
                            light style itself.
SPOTLIST_TILES_ATTRIBUTION  the credit the provider asks for, e.g. "© MapTiler © OpenStreetMap contributors"

Without any of these the app uses OpenStreetMap's own tiles, recoloured to its palette.
"""

import hashlib
import json
import logging
import os
import re
import threading
import time
from urllib.parse import urlencode, urlparse

import httpx

from . import db

log = logging.getLogger("spotlist.maptiles")

OSM = "https://tile.openstreetmap.org/{z}/{x}/{y}.png"
OSM_CREDIT = "© OpenStreetMap contributors"

GOOGLE = "https://tile.googleapis.com"
GOOGLE_CREDIT = "© Google"  # until the app has asked Google for the data credit of the map in view
_RENEW_BEFORE = 3 * 86400  # sessions last about two weeks; the app may keep a URL for days
_RETRY_AFTER = 300  # after Google refused or was down, wait this long before asking again


def _style(fill: str, water: str, road: str, highway: str, park: str, text: str, halo: str, line: str) -> list:
    """A quiet base map: the saves' stamps carry the colour. Kept short (Google ignores an overlong style)."""
    def s(feature, element, **stylers):
        return {"featureType": feature, "elementType": element, "stylers": [{k: v} for k, v in stylers.items()]}
    return [
        s("all", "geometry", color=fill),
        s("all", "labels.text.fill", color=text),
        s("all", "labels.text.stroke", color=halo),
        s("administrative", "geometry.stroke", color=line),
        s("poi", "labels.icon", visibility="off"),
        s("poi.business", "all", visibility="off"),
        s("poi.park", "geometry", color=park),
        s("road", "geometry", color=road),
        s("road.highway", "geometry", color=highway),
        s("road", "labels.icon", visibility="off"),
        s("transit", "all", visibility="simplified"),
        s("water", "geometry", color=water),
    ]


# Day: the app's paper and mint. Night: its midnight ink, roads a step lighter, water a deep teal.
STYLES = {
    "light": _style(fill="#eef5f1", water="#c6e3e6", road="#ffffff", highway="#f7ead2", park="#d5eedf",
                    text="#5f6f69", halo="#f7fbf9", line="#b9c9c2"),
    "dark": _style(fill="#14171c", water="#0b2129", road="#232830", highway="#2c3139", park="#14261f",
                   text="#8d979e", halo="#0d0e12", line="#3a424b"),
}

_lock = threading.Lock()
_failed: dict[str, float] = {}


def _google_key() -> str:
    return os.environ.get("GOOGLE_MAPS_TILES_KEY", "").strip()


def _region() -> str:
    r = os.environ.get("SPOTLIST_MAP_REGION", "").strip().upper()
    return r if re.fullmatch(r"[A-Z]{2}", r) else "IN"


def _new_session(key: str, theme: str) -> tuple[str, float]:
    r = httpx.post(f"{GOOGLE}/v1/createSession", params={"key": key}, timeout=10, json={
        "mapType": "roadmap", "language": "en-GB", "region": _region(), "imageFormat": "png",
        "scale": "scaleFactor2x", "highDpi": True,  # 512-pixel tiles of the usual area: sharp on phones
        "styles": STYLES[theme],
    })
    r.raise_for_status()
    j = r.json()
    token, expiry = j["session"], float(j["expiry"])
    if not isinstance(token, str) or not re.fullmatch(r"[A-Za-z0-9_\-.]{8,4000}", token):
        raise ValueError("unexpected session token")
    return token, expiry


def _session(key: str, theme: str) -> str | None:
    """A Google session for the theme, from the database while it has days left, else a new one."""
    now = time.time()
    name = f"map_session_{theme}"
    with db.session() as c:
        row = c.execute("SELECT value FROM meta WHERE key = ?", (name,)).fetchone()
    kept = None
    if row:
        try:
            v = json.loads(row["value"])
            # a different key or region needs a session of its own
            if v.get("key_tail") == key[-6:] and v.get("region") == _region() and v.get("style") == _style_tag(theme):
                kept = (v["token"], float(v["expiry"]))
        except (ValueError, KeyError, TypeError):
            kept = None
    if kept and kept[1] - now > _RENEW_BEFORE:
        return kept[0]
    with _lock:
        if now - _failed.get(theme, 0) < _RETRY_AFTER:
            return kept[0] if kept and kept[1] - now > 3600 else None
    try:
        token, expiry = _new_session(key, theme)
    except (httpx.HTTPError, KeyError, ValueError, TypeError) as e:
        log.warning("Google map session (%s) failed: %s", theme, type(e).__name__)
        with _lock:
            _failed[theme] = now
        return kept[0] if kept and kept[1] - now > 3600 else None
    with db.session() as c:
        c.execute("INSERT INTO meta (key, value) VALUES (?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                  (name, json.dumps({"token": token, "expiry": expiry, "key_tail": key[-6:], "region": _region(),
                                     "style": _style_tag(theme)})))
    return token


def _style_tag(theme: str) -> str:
    """Changes when the style above does, so an edited style gets a fresh session."""
    return hashlib.sha256(json.dumps(STYLES[theme], sort_keys=True).encode()).hexdigest()[:12]


def _google(key: str) -> dict | None:
    light, dark = _session(key, "light"), _session(key, "dark")
    if not light:
        return None
    dark = dark or light

    def tile(s):
        return f"{GOOGLE}/v1/2dtiles/{{z}}/{{x}}/{{y}}?" + urlencode({"session": s, "key": key})

    def viewport(s):
        return f"{GOOGLE}/tile/v1/viewport?" + urlencode({"session": s, "key": key})

    return {"url": tile(light), "url_dark": tile(dark), "attribution": GOOGLE_CREDIT, "styled": True,
            "styled_dark": True, "provider": "google", "viewport": viewport(light), "viewport_dark": viewport(dark)}


def _template(raw: str) -> str | None:
    """A usable https tile template, or None."""
    url = raw.strip()
    u = urlparse(url)
    if u.scheme != "https" or not u.netloc or not all(p in url for p in ("{z}", "{x}", "{y}")):
        return None
    return url


def tiles(signed_in: bool = True) -> dict:
    """The tiles for each theme, and whether each is the provider's own style (which the app leaves alone)."""
    key = _google_key()
    if key and signed_in:
        g = _google(key)
        if g:
            return g
    light = _template(os.environ.get("SPOTLIST_TILES_URL", ""))
    if light is None:
        return {"url": OSM, "url_dark": OSM, "attribution": OSM_CREDIT, "styled": False, "styled_dark": False}
    dark = _template(os.environ.get("SPOTLIST_TILES_URL_DARK", ""))
    credit = os.environ.get("SPOTLIST_TILES_ATTRIBUTION", "").strip()[:160] or OSM_CREDIT
    return {"url": light, "url_dark": dark or light, "attribution": credit, "styled": True,
            "styled_dark": dark is not None}
