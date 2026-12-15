"""Match a place name to a real place with coordinates.

Google Places (New) when GOOGLE_PLACES_API_KEY is set (ratings, hours and website fetched live; see live_details).
Otherwise OpenStreetMap Nominatim (free, no key, max 1 request/second).
"""
import math
import re
import os
import threading
import time
from dataclasses import dataclass, field

import httpx

UA = "Spotlist/0.1 (self-hosted travel saver)"
GOOGLE_KEY = os.environ.get("GOOGLE_PLACES_API_KEY", "")

_nominatim_lock = threading.Lock()
_nominatim_last = 0.0


@dataclass
class Match:
    name: str
    lat: float
    lng: float
    address: str = ""
    city: str = ""
    country: str = ""
    country_code: str = ""
    provider: str = ""
    provider_id: str = ""
    rating: float | None = None
    rating_count: int | None = None
    price_level: str | None = None
    website: str = ""
    phone: str = ""
    maps_url: str = ""
    opening_hours: list[str] = field(default_factory=list)
    summary: str = ""
    primary_type: str = ""


def provider_name() -> str:
    return "google" if GOOGLE_KEY else "osm"


# ---------- Google Places (New) ----------
# Matching asks only for the Pro tier's fields (5,000 free a month). Ratings, hours, phone and website are the
# Enterprise tier (1,000 free a month) and Google's terms don't let us keep them, so live_details() fetches them
# when someone opens the place. Only place IDs may be kept for good; coordinates for up to 30 days, which
# refresh_location() renews (main.refresh_google_places runs it daily).
_G_FIELDS = ",".join(
    "places." + f
    for f in "id displayName formattedAddress location primaryType googleMapsUri addressComponents".split()
)
_G_LIVE_FIELDS = "rating,userRatingCount,priceLevel,websiteUri,nationalPhoneNumber,regularOpeningHours,currentOpeningHours"
_G_PLACE = "https://places.googleapis.com/v1/places/"


def _google_components(p: dict) -> tuple[str, str, str]:
    city = country = cc = ""
    for comp in p.get("addressComponents", []):
        t = comp.get("types", [])
        if "locality" in t or ("postal_town" in t and not city):
            city = comp.get("longText", "")
        elif "administrative_area_level_2" in t and not city:
            city = comp.get("longText", "")
        if "country" in t:
            country, cc = comp.get("longText", ""), comp.get("shortText", "")
    return city, country, cc


def _google_to_match(p: dict) -> Match:
    city, country, cc = _google_components(p)
    loc = p.get("location", {})
    return Match(
        name=p.get("displayName", {}).get("text", ""),
        lat=loc.get("latitude"), lng=loc.get("longitude"),
        address=p.get("formattedAddress", ""), city=city, country=country, country_code=cc,
        provider="google", provider_id=p.get("id", ""),
        rating=p.get("rating"), rating_count=p.get("userRatingCount"),
        price_level=p.get("priceLevel"), website=p.get("websiteUri", ""),
        phone=p.get("nationalPhoneNumber", ""), maps_url=p.get("googleMapsUri", ""),
        opening_hours=p.get("regularOpeningHours", {}).get("weekdayDescriptions", []),
        summary=p.get("editorialSummary", {}).get("text", ""),
        primary_type=p.get("primaryType", ""),
    )


def _google_place(place_id: str, fields: str) -> dict | None:
    """One Place Details call; None when Google no longer knows the place."""
    if not GOOGLE_KEY or not re.fullmatch(r"[A-Za-z0-9_-]{10,300}", place_id or ""):
        return None
    r = httpx.get(_G_PLACE + place_id, headers={"X-Goog-Api-Key": GOOGLE_KEY, "X-Goog-FieldMask": fields},
                  params={"languageCode": "en"}, timeout=15)
    if r.status_code == 404:
        return None
    r.raise_for_status()
    return r.json()


def live_details(place_id: str) -> dict:
    """Rating, hours, phone and website for a Google place, fresh each time (Google's terms: not to be stored)."""
    p = _google_place(place_id, _G_LIVE_FIELDS) or {}
    out: dict = {}
    if p.get("rating") is not None:
        out["rating"] = p["rating"]
        out["rating_count"] = p.get("userRatingCount")
    if p.get("priceLevel"):
        out["price_level"] = p["priceLevel"]
    if p.get("websiteUri"):
        out["website"] = p["websiteUri"]
    if p.get("nationalPhoneNumber"):
        out["phone"] = p["nationalPhoneNumber"]
    hours = (p.get("regularOpeningHours") or {}).get("weekdayDescriptions") or []
    if hours:
        out["opening_hours"] = hours
    now = p.get("currentOpeningHours") or {}
    if "openNow" in now:
        out["open_now"] = bool(now["openNow"])
    return out


def refresh_location(place_id: str) -> tuple[float, float, str] | None:
    """Where a Google place is now, and its address (Essentials tier, 10,000 free a month)."""
    p = _google_place(place_id, "location,formattedAddress")
    loc = (p or {}).get("location") or {}
    if loc.get("latitude") is None or loc.get("longitude") is None:
        return None
    return loc["latitude"], loc["longitude"], p.get("formattedAddress", "")


def _google_search(query: str, near: tuple[float, float] | None, limit: int) -> list[Match]:
    body: dict = {"textQuery": query, "pageSize": limit}
    if near:
        body["locationBias"] = {"circle": {"center": {"latitude": near[0], "longitude": near[1]}, "radius": 30000.0}}
    r = httpx.post(
        "https://places.googleapis.com/v1/places:searchText",
        json=body,
        headers={"X-Goog-Api-Key": GOOGLE_KEY, "X-Goog-FieldMask": _G_FIELDS},
        timeout=15,
    )
    r.raise_for_status()
    return [_google_to_match(p) for p in r.json().get("places", []) if p.get("location")]


# ---------- OpenStreetMap Nominatim ----------
def _nominatim(path: str, params: dict) -> list | dict:
    global _nominatim_last
    with _nominatim_lock:
        wait = 1.05 - (time.monotonic() - _nominatim_last)
        if wait > 0:
            time.sleep(wait)
        r = httpx.get(
            f"https://nominatim.openstreetmap.org/{path}",
            params={**params, "format": "jsonv2", "addressdetails": 1, "extratags": 1},
            headers={"User-Agent": UA, "Accept-Language": "en"},
            timeout=15,
        )
        _nominatim_last = time.monotonic()
    r.raise_for_status()
    return r.json()


def _osm_to_match(p: dict) -> Match:
    a = p.get("address", {})
    tags = p.get("extratags") or {}
    city = a.get("city") or a.get("town") or a.get("village") or a.get("municipality") or a.get("county") or a.get("state", "")
    name = p.get("name") or p.get("display_name", "").split(",")[0]
    hours = tags.get("opening_hours")
    return Match(
        name=name, lat=float(p["lat"]), lng=float(p["lon"]),
        address=p.get("display_name", ""), city=city,
        country=a.get("country", ""), country_code=a.get("country_code", "").upper(),
        provider="osm", provider_id=f"{p.get('osm_type', '')}/{p.get('osm_id', '')}",
        website=tags.get("website", "") or tags.get("contact:website", ""),
        phone=tags.get("phone", "") or tags.get("contact:phone", ""),
        maps_url=f"https://www.openstreetmap.org/{p.get('osm_type', '')}/{p.get('osm_id', '')}",
        opening_hours=[hours] if hours else [],
        primary_type=p.get("type", ""),
    )


def search(query: str, near: tuple[float, float] | None = None, limit: int = 5) -> list[Match]:
    if GOOGLE_KEY:
        return _google_search(query, near, limit)
    params: dict = {"q": query, "limit": limit}
    if not near:
        return [_osm_to_match(p) for p in _nominatim("search", params)]
    # Nominatim treats a viewbox only as a weak hint, so an exact name match anywhere in the world (a village called
    # Kulché in Mexico for "kulche" typed in Bengaluru) outranks the shop down the road. Ask inside the box first
    # (about 55 km each way of where the person is looking), then fill what is left from everywhere, nearby first.
    lat, lng = near
    box = f"{lng - 0.5},{lat + 0.5},{lng + 0.5},{lat - 0.5}"
    hits = [_osm_to_match(p) for p in _nominatim("search", {**params, "viewbox": box, "bounded": 1})]
    if len(hits) < limit:
        seen = {h.provider_id for h in hits}
        rest = [m for m in map(_osm_to_match, _nominatim("search", {**params, "viewbox": box})) if m.provider_id not in seen]
        rest.sort(key=lambda m: _km((lat, lng), (m.lat, m.lng)))  # Delhi before Mexico when searching from Bengaluru
        hits += rest[: limit - len(hits)]
    return hits


def _km(a: tuple[float, float], b: tuple[float, float]) -> float:
    """Great-circle distance in km."""
    la1, lo1, la2, lo2 = map(math.radians, (*a, *b))
    h = math.sin((la2 - la1) / 2) ** 2 + math.cos(la1) * math.cos(la2) * math.sin((lo2 - lo1) / 2) ** 2
    return 12742 * math.asin(math.sqrt(h))


def reverse(lat: float, lng: float) -> Match | None:
    if GOOGLE_KEY:
        hits = _google_search(f"{lat},{lng}", (lat, lng), 1)
        return hits[0] if hits else None
    p = _nominatim("reverse", {"lat": lat, "lon": lng, "zoom": 18})
    return _osm_to_match(p) if isinstance(p, dict) and p.get("lat") else None


def possessive_variants(name: str) -> list[str]:
    """Names with one word turned possessive: "Brahmins Coffee Bar" -> ["Brahmin's Coffee Bar"]."""
    words = name.split()
    out = []
    for i, w in enumerate(words):
        if len(w) > 3 and w[-1] in "sS" and w[-2].isalpha() and "'" not in w and "\u2019" not in w:
            out.append(" ".join(words[:i] + [w[:-1] + "'" + w[-1]] + words[i + 1:]))
    return out


def find(name: str, city: str = "", country: str = "", address_hint: str = "",
         near: tuple[float, float] | None = None, pin_km: float | None = None) -> Match | None:
    """Best single match for a named place, trying the most specific query first.

    pin_km: [near] is where a map link itself points, so the place is the match closest to it, within that many km.
    Map search ranks by name, not distance: near Lalbagh, "Lalbagh Botanical Garden" first returned a botanical
    garden 20 km away and Lalbagh itself second."""
    queries = [", ".join(x for x in (name, address_hint, city, country) if x),
               ", ".join(x for x in (name, city, country) if x)]
    # OpenStreetMap search matches spelling exactly: "Brahmins Coffee Bar" finds nothing but
    # "Brahmin's Coffee Bar" does. Retry possessive spellings, one word at a time.
    for alt in possessive_variants(name)[:2]:
        queries.append(", ".join(x for x in (alt, address_hint, city, country) if x))
    seen = set()
    for q in queries:
        if q in seen:
            continue
        seen.add(q)
        if pin_km is not None and near:
            hits = [h for h in search(q, near, 5) if h.lat is not None and h.lng is not None]
            close = [h for h in hits if _km(near, (h.lat, h.lng)) <= pin_km]
            if close:
                return min(close, key=lambda h: _km(near, (h.lat, h.lng)))
            continue
        hits = search(q, near, 1)
        if hits:
            return hits[0]
    return None


# ---------- pinning a place that isn't on the map, from the address someone gave ----------
_LANDMARK = re.compile(r"^(?:opp(?:osite)?\.?|near(?:by)?|beside|behind|next to|in front of|adjacent to|close to)\s+(.+)$", re.I)
_UNIT = re.compile(r"^(?:no\.?|#|shop|plot|door|flat|unit|site)\s*[\w/-]+$|^\d+[\w/-]*$|\b(?:floor|flr)\b", re.I)
_PIN = re.compile(r"\b\d{5,6}\b")
_STREETISH = re.compile(r"\b(?:rd|road|street|st|main|cross|marg|lane|ln|avenue|ave)\b", re.I)
_GENERIC_TAIL = re.compile(r"\s+(?:college|school|hospital|mall|temple|church|mosque|station|metro|bus stop)$", re.I)


def _norm(s: str) -> str:
    s = re.sub(r"\brd\b", "road", s.lower())
    s = re.sub(r"\bst\b", "street", s)
    return " ".join(re.sub(r"[^a-z0-9 ]+", " ", s).split())


def address_candidates(address: str, city: str = "") -> list[tuple[str, str]]:
    """Shorter searches for an address the map can't read whole, most precise first.
    Returns (query, what_to_match) pairs: a result counts only if its name matches what_to_match."""
    segs = [_PIN.sub("", s).strip(" .-") for s in address.split(",")]
    segs = [s for s in segs if s]
    city_l = city.lower()
    cities = {city_l, "bengaluru", "bangalore"} if city_l in ("bengaluru", "bangalore") else {city_l}
    states = {"karnataka", "maharashtra", "delhi", "tamil nadu", "telangana", "kerala", "india", "goa", "west bengal",
              "gujarat", "rajasthan", "uttar pradesh", "haryana", "punjab"}
    segs = [s for s in segs if s.lower() not in cities | states]
    landmarks, streets, areas = [], [], []
    for s in segs:
        m = _LANDMARK.match(s)
        if m:
            landmarks.append(m.group(1).strip())
        elif _UNIT.search(s):
            continue
        elif _STREETISH.search(s):
            streets.append(re.sub(r"\bRd\b", "Road", s))
        else:
            areas.append(s)
    area = areas[-1] if areas else ""
    tail = ", ".join(x for x in (area, city) if x)
    out: list[tuple[str, str]] = []
    for lm in landmarks:
        out.append((f"{lm}, {tail}", lm))
        short = _GENERIC_TAIL.sub("", lm)
        if short != lm:
            out.append((f"{short}, {tail}", short))
    for st in streets:
        out.append((f"{st}, {tail}", st))
    if area:
        out.append((tail, area))
    seen, uniq = set(), []
    for q, want in out:
        if q.lower() not in seen:
            seen.add(q.lower())
            uniq.append((q, want))
    return uniq[:5]


def pin_address(address: str, city: str = "", country: str = "",
                near: tuple[float, float] | None = None) -> tuple["Match", str] | None:
    """Find a spot for an address: the whole address first, then landmark, street, area.
    Returns (match, label) where label says what we pinned at, e.g. 'NIFT, HSR Layout'."""
    whole = ", ".join(x for x in (address, city, country) if x)
    hits = search(whole, near, 1)
    if hits:
        return hits[0], address
    for query, want in address_candidates(address, city):
        for m in search(query, near, 1):
            a, b = _norm(m.name), _norm(want)
            if a and b and (a in b or b in a):
                label = query.replace(want, m.name, 1)  # the map's own spelling: "NIFT College", not "nift college"
                return m, label.rsplit(", " + city, 1)[0] if city else label
    return None
