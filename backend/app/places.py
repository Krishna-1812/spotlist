"""Match a place name to a real place with coordinates.

Google Places (New) when GOOGLE_PLACES_API_KEY is set (ratings, hours and website fetched live; see live_details).
Otherwise OpenStreetMap Nominatim (free, no key, max 1 request/second).

find() asks the map for several answers and scores them: does the name resemble what was asked for, is it in the
neighbourhood the post gave, is it in the right city. A doubtful answer comes back with unsure=True.
"""
import difflib
import json
import math
import re
import os
import threading
import time
import unicodedata
from collections import OrderedDict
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
    unsure: bool = False      # our best guess: worth a look by the person
    # Only for judging a match, never sent to the app:
    full_address: str = ""    # everything the map says about where it is, districts and wards included
    other_names: tuple = ()   # the same place's names in other languages, old names, short names
    category: str = ""        # the map's broad kind: amenity, highway, railway, place...
    nameless: bool = False    # the map has no name for it: `name` is the first line of its address


def public(m: Match) -> dict:
    """A match as the app sees it in search results."""
    return {k: v for k, v in m.__dict__.items() if k not in ("full_address", "other_names", "category", "unsure", "nameless")}


# ---------- what kind of place ----------
# The map's own words for it -> our kinds.
_KINDS = {
    "restaurant": "restaurant", "food_court": "restaurant",
    "cafe": "cafe", "coffee_shop": "cafe", "tea": "cafe", "coffee": "cafe",
    "bar": "bar", "pub": "bar", "night_club": "bar", "nightclub": "bar", "biergarten": "bar", "brewery": "bar",
    "bakery": "food", "fast_food": "food", "ice_cream": "food", "ice_cream_shop": "food", "confectionery": "food",
    "pastry": "food", "deli": "food", "dessert_shop": "food", "donut_shop": "food", "juice_shop": "food",
    "chocolate_shop": "food", "snack_bar": "food", "tea_house": "cafe",
    "hotel": "accommodation", "lodging": "accommodation", "hostel": "accommodation", "guest_house": "accommodation",
    "resort_hotel": "accommodation", "motel": "accommodation", "apartment": "accommodation", "chalet": "accommodation",
    "camp_site": "accommodation", "guesthouse": "accommodation",
    "museum": "attraction", "tourist_attraction": "attraction", "attraction": "attraction", "viewpoint": "attraction",
    "gallery": "attraction", "art_gallery": "attraction", "artwork": "attraction", "place_of_worship": "attraction",
    "hindu_temple": "attraction", "mosque": "attraction", "church": "attraction", "fort": "attraction",
    "castle": "attraction", "monument": "attraction", "memorial": "attraction", "ruins": "attraction",
    "archaeological_site": "attraction", "palace": "attraction", "tomb": "attraction", "lighthouse": "attraction",
    "historical_landmark": "attraction", "observation_deck": "attraction", "historic_site": "attraction",
    "tower": "attraction", "landmark": "attraction", "statue": "attraction", "fountain": "attraction",
    "temple": "attraction",
    "park": "nature", "beach": "nature", "national_park": "nature", "peak": "nature", "garden": "nature",
    "nature_reserve": "nature", "water": "nature", "waterfall": "nature", "wood": "nature", "hill": "nature",
    "bay": "nature", "island": "nature", "cave_entrance": "nature", "volcano": "nature", "botanical_garden": "nature",
    "lake": "nature", "hiking_area": "nature",
    "shopping_mall": "shopping", "store": "shopping", "market": "shopping", "mall": "shopping", "marketplace": "shopping",
    "department_store": "shopping", "supermarket": "shopping", "books": "shopping", "book_store": "shopping",
    "clothes": "shopping", "clothing_store": "shopping", "gift": "shopping", "jewelry": "shopping",
    "zoo": "activity", "aquarium": "activity", "theme_park": "activity", "amusement_park": "activity",
    "water_park": "activity", "playground": "activity", "stadium": "activity", "sports_centre": "activity",
    "bowling_alley": "activity", "escape_game": "activity", "cinema": "activity", "spa": "activity",
    "theatre": "event", "arts_centre": "event", "performing_arts_theater": "event", "concert_hall": "event",
}
# Google's narrower words: "indian_restaurant" is a restaurant.
_KIND_ENDINGS = (("_restaurant", "restaurant"), ("_cafe", "cafe"), ("_bar", "bar"), ("_shop", "shopping"),
                 ("_store", "shopping"), ("_hotel", "accommodation"))
# Words in a name that say it themselves.
_KIND_FROM_NAME = {w: k for k, words in {
    "cafe": "cafe coffee tea roasters roastery espresso kopi chai",
    "restaurant": "restaurant kitchen dhaba bistro diner ristorante trattoria eatery canteen bhavan grill biryani",
    "bar": "bar pub brewery brewpub taproom taphouse speakeasy lounge",
    "food": "bakery bakehouse patisserie boulangerie gelato creamery sweets",
    "accommodation": "hotel resort hostel homestay inn guesthouse lodge",
    "attraction": "fort palace temple mandir masjid mosque church cathedral basilica shrine monument memorial museum "
                  "gallery castle gurudwara stupa ruins caves tomb mausoleum lighthouse viewpoint wat",
    "nature": "beach park garden gardens hill hills lake waterfall waterfalls falls valley forest peak island lagoon "
              "sanctuary backwaters",
    "shopping": "market bazaar mall bookstore bookshop books book boutique emporium souk",
    "activity": "zoo aquarium stadium playground waterpark arcade",
}.items() for w in words.split()}
_NOT_THE_PLACE = {"road", "street", "lane", "avenue", "layout", "station", "nagar", "colony", "metro", "junction"}


def kind_of(primary_type: str, name: str) -> str:
    """Which of our kinds a place is: from the map's own word for it, else from its name. In "Beach Garden Cafe" the
    last such word is the one that counts; "Hill Road" is a road. "other" when nothing says."""
    if primary_type in _KINDS:
        return _KINDS[primary_type]
    for end, kind in _KIND_ENDINGS:
        if primary_type.endswith(end):
            return kind
    words = _fold(name.split(",")[0]).split()
    if not words or words[-1] in _NOT_THE_PLACE:
        return "other"
    said = [_KIND_FROM_NAME[w] for w, after in zip(words, words[1:] + [""])  # "Church Street Social" is no church
            if w in _KIND_FROM_NAME and after not in _NOT_THE_PLACE]
    return said[-1] if said else "other"


# ---------- comparing names ----------
_PLAIN_LETTERS = str.maketrans({"\u00f8": "o", "\u0111": "d", "\u0142": "l", "\u0131": "i", "\u00e6": "ae", "\u0153": "oe"})


def _fold(s: str) -> str:
    """Lower case without accents, in any script. Vowel signs of Indian, Thai or Arabic writing are not accents:
    dropping them would turn different names into the same one."""
    out = []
    for ch in unicodedata.normalize("NFKD", (s or "").casefold()):
        o = ord(ch)
        if 0x300 <= o <= 0x36F or 0x1AB0 <= o <= 0x1AFF or 0x1DC0 <= o <= 0x1DFF or 0x20D0 <= o <= 0x20FF or 0xFE00 <= o <= 0xFE0F:
            continue
        cat = unicodedata.category(ch)
        if cat == "Nd":
            out.append(str(unicodedata.decimal(ch)))
        elif cat[0] in "LNM":
            out.append(ch)
        elif ch in "'\u2019\u2018`.":  # "Koshy's" is one word, and so is "B.B. King's"
            continue
        else:
            out.append(" ")
    return unicodedata.normalize("NFC", "".join(out)).translate(_PLAIN_LETTERS)


def name_key(name: str) -> str:
    """One key for "is this the same name", whatever the spacing, case, accents, punctuation or script.
    "" when there is nothing to compare (only symbols or emoji): an empty key never matches anything."""
    return _fold(name).replace(" ", "")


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
        primary_type=p.get("primaryType", ""), full_address=p.get("formattedAddress", ""), category="amenity",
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


def _google_search(query: str, near: tuple[float, float] | None, limit: int, within_km: float | None = None) -> list[Match]:
    body: dict = {"textQuery": query, "pageSize": limit}
    if near and within_km:
        w, n, e, s = _box(near, within_km)
        body["locationRestriction"] = {"rectangle": {"low": {"latitude": s, "longitude": w},
                                                     "high": {"latitude": n, "longitude": e}}}
    elif near:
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
_answers: OrderedDict[str, tuple[float, str]] = OrderedDict()  # what the map said lately, as it sent it
ANSWERS_KEPT, ANSWERS_FOR = 1500, 24 * 3600


def _remembered(key: str) -> str | None:
    at, text = _answers.get(key, (0.0, ""))
    return text if text and time.monotonic() - at < ANSWERS_FOR else None


def _nominatim(path: str, params: dict) -> list | dict:
    """One question to OpenStreetMap's free search. Its rules: at most one a second from all of us together, one at a
    time, and don't ask the same thing twice. So answers are remembered for a day (in memory only)."""
    global _nominatim_last
    key = json.dumps([path, params], sort_keys=True, default=str)
    if text := _remembered(key):
        return json.loads(text)
    with _nominatim_lock:
        if text := _remembered(key):  # somebody ahead in the queue asked the same
            return json.loads(text)
        wait = 1.05 - (time.monotonic() - _nominatim_last)
        if wait > 0:
            time.sleep(wait)
        _nominatim_last = time.monotonic()  # a second between questions, however long the answers take
        r = httpx.get(
            f"https://nominatim.openstreetmap.org/{path}",
            params={**params, "format": "jsonv2", "addressdetails": 1, "extratags": 1, "namedetails": 1},
            headers={"User-Agent": UA, "Accept-Language": "en"},
            timeout=10,  # everyone waits their turn behind this one: don't hold the queue long
        )
        r.raise_for_status()
        try:
            found = r.json()
        except ValueError:
            raise httpx.DecodingError("the map search sent something unreadable") from None
        _answers[key] = (time.monotonic(), r.text)
        while len(_answers) > ANSWERS_KEPT:
            _answers.popitem(last=False)
    return found


# Parts of an address only an administrator would use: "Mumbai Zone 3", "Greater Hyderabad Municipal Corporation"...
_ADMIN = re.compile(r"\b(?:ward|zone|corporation|municipal\w*|mandal|taluk|taluka|tehsil|commune|constituency|"
                    r"metropolitan|district council|local board|planning area)\b", re.I)


def _area_name(s: str) -> str:
    """"Ward 94 Shaikpet" -> "Shaikpet", "Bang Rak District" -> "Bang Rak", "H/W Ward" -> ""."""
    s = re.sub(r"^ward\s+\d+\s+", "", s or "", flags=re.I)
    s = re.sub(r"\s+(?:sub-?district|district|ward no\.?\s*\d+)$", "", s, flags=re.I)
    return "" if _ADMIN.search(s) else s.strip()


def _short_address(a: dict, name: str, city: str) -> str:
    """Street, neighbourhood, area, city: how a person would write it."""
    road = a.get("road") or a.get("pedestrian") or a.get("footway") or ""
    street = f'{a["house_number"]}, {road}' if road and a.get("house_number") else road
    local = [_area_name(a.get(k, "")) for k in ("neighbourhood", "quarter", "suburb", "hamlet", "village")]
    city = _area_name(city) or city
    parts: list[str] = []
    seen = {name_key(name)}

    def add(x: str) -> bool:
        k = name_key(x)
        if not k or k in seen or any(difflib.SequenceMatcher(None, k, s).ratio() > 0.85 for s in seen):
            return False
        seen.add(k)
        parts.append(x)
        return True

    add(street)
    local = [x for x in local if x and name_key(x) != name_key(city)]
    if city.isascii():  # don't mix one Thai or Kannada name into an address that is otherwise in Latin letters
        local = [x for x in local if any(ch.isascii() and ch.isalpha() for ch in x)] or local
    for x in (local[:1] + local[-1:]) if len(local) > 2 else local:  # the nearest name and the best known one
        add(x)
    parts[:] = parts[:3]
    add(city)
    for k in ("county", "state", "country"):  # a beach or a peak has no street: say which region it is in
        if len(parts) >= 2:
            break
        add(_area_name(a.get(k, "")))
    return ", ".join(parts)


def _osm_to_match(p: dict) -> Match:
    a = p.get("address", {})
    tags = p.get("extratags") or {}
    city = a.get("city") or a.get("town") or a.get("village") or a.get("municipality") or a.get("county") or a.get("state", "")
    name = p.get("name") or p.get("display_name", "").split(",")[0]
    hours = tags.get("opening_hours")
    return Match(
        name=name, lat=float(p["lat"]), lng=float(p["lon"]),
        address=_short_address(a, name, city) or p.get("display_name", ""), city=city,
        country=a.get("country", ""), country_code=a.get("country_code", "").upper(),
        provider="osm", provider_id=f"{p.get('osm_type', '')}/{p.get('osm_id', '')}",
        website=tags.get("website", "") or tags.get("contact:website", ""),
        phone=tags.get("phone", "") or tags.get("contact:phone", ""),
        maps_url=f"https://www.openstreetmap.org/{p.get('osm_type', '')}/{p.get('osm_id', '')}",
        opening_hours=[hours] if hours else [],
        primary_type=p.get("type", ""), full_address=p.get("display_name", ""),
        other_names=tuple(dict.fromkeys((p.get("namedetails") or {}).values())), category=p.get("category", ""),
        nameless=not p.get("name"),
    )


def _box(centre: tuple[float, float], km: float) -> tuple[float, float, float, float]:
    """West, north, east, south of a square reaching km from the centre."""
    lat, lng = centre
    dy = km / 111.0
    dx = dy / max(0.05, math.cos(math.radians(lat)))
    return lng - dx, min(90.0, lat + dy), lng + dx, max(-90.0, lat - dy)


def search_within(query: str, centre: tuple[float, float], km: float, limit: int = 8) -> list[Match]:
    """Only what is inside a square of km around the centre, nearest first."""
    if GOOGLE_KEY:
        hits = _google_search(query, centre, limit, within_km=km)
    else:
        w, n, e, s = _box(centre, km)
        hits = [_osm_to_match(p) for p in _nominatim(
            "search", {"q": query, "limit": limit, "viewbox": f"{w:.5f},{n:.5f},{e:.5f},{s:.5f}", "bounded": 1})]
    return sorted(hits, key=lambda m: _km(centre, (m.lat, m.lng)))


def search(query: str, near: tuple[float, float] | None = None, limit: int = 5) -> list[Match]:
    if near:  # where someone is standing stays with us: the map only needs the part of the country (about 10 km)
        near = (round(near[0], 1), round(near[1], 1))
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


# ---------- is this the place that was meant? ----------
_FILLER = {"the", "and", "n", "by", "at", "of", "le", "la", "el"}
# Words saying what kind of place it is, by family. "Cafe Niloufer" and "Niloufer Bakery" agree; "Story Cafe" and
# "Story Pub" don't.
_KIND_WORDS = {
    **dict.fromkeys(("cafe", "caf", "coffee", "roaster", "roasters", "roastery", "tea", "bakery", "bakers", "bakes",
                     "patisserie", "espresso", "kopi"), "cafe"),
    **dict.fromkeys(("bar", "pub", "brewpub", "brewery", "brewing", "lounge", "club", "taproom"), "bar"),
    **dict.fromkeys(("restaurant", "resto", "ristorante", "kitchen", "eatery", "diner", "bistro", "dhaba", "grill",
                     "canteen", "mess", "tiffin", "tiffins", "foods", "food"), "food"),
    **dict.fromkeys(("hostel", "resort", "inn", "homestay", "stay", "stays", "guesthouse"), "stay"),
    **dict.fromkeys(("hotel", "house", "room", "rooms", "shop", "store", "stall", "co", "company", "original"), ""),
}
SURE_NAME = 0.75    # below this the name is only a likeness
LIKE_NAME = 0.5     # below this it isn't the same place at all
_EATS = {"restaurant", "cafe", "bar", "food", "shopping", "accommodation"}


def _words(name: str) -> list[str]:
    ws = _fold(name.replace("&", " and ")).split()
    return [w for w in ws if w not in _FILLER] or ws


def core_name(name: str) -> str:
    """The part that makes the name its own: "The Hole in the Wall Cafe" -> "Hole in the Wall"."""
    ws = [w for w in re.split(r"\s+", name.strip()) if w]
    keep = [w for w in ws if _fold(w).strip() not in _KIND_WORDS]
    while keep and _fold(keep[0]).strip() in ("the", "a"):
        keep = keep[1:]
    return " ".join(keep) if any(name_key(w) not in _FILLER for w in keep) else name.strip()


def _alike(a: str, b: str) -> bool:
    return a == b or (min(len(a), len(b)) >= 4 and difflib.SequenceMatcher(None, a, b).ratio() >= 0.84)


def name_score(asked: str, got: str) -> float:
    """How much a name on the map resembles the one asked for: 1 is the same name, under 0.5 is another place."""
    ka, kb = name_key(asked), name_key(got)
    if not ka or not kb:
        return 0.0
    if ka == kb:
        return 1.0
    if ka.isascii() != kb.isascii() and not set(ka) & set(kb):
        return 0.55  # another script ("Thip Samai" and its Thai name): can't be compared, so never certain
    wa, wb = _words(asked), _words(got)
    ca, cb = [w for w in wa if w not in _KIND_WORDS] or wa, [w for w in wb if w not in _KIND_WORDS] or wb
    fa, fb = ({_KIND_WORDS[w] for w in ws if _KIND_WORDS.get(w)} for ws in (wa, wb))
    clash = bool(fa and fb and not fa & fb)
    ja, jb = "".join(ca), "".join(cb)
    if ja == jb or _alike(ja, jb):
        score = 0.95 if ja == jb else 0.85
        if clash:  # "Story Coffee House" is not "Story Pub"
            score = 0.8 if len(ja) >= 7 else 0.65
        return score
    short, long = (ca, cb) if len(ca) <= len(cb) else (cb, ca)
    if all(any(_alike(w, x) for x in long) for w in short):
        score = 0.6 + 0.3 * len("".join(short)) / max(1, len("".join(long)))
        first = _alike(short[0], long[0])
        if first:
            score += 0.05
        elif len(short) == 1:  # one word somewhere inside a longer name: "Story Coffee House" and "The Chef's Story"
            score -= 0.35 if bool(fa) != bool(fb) else 0.25
        if clash:  # "Story Coffee House" is no "Secret Story Bar"
            score -= 0.15 if first else 0.3
        return score
    whole = difflib.SequenceMatcher(None, ka, kb).ratio()
    shared = sum(1 for w in short if any(_alike(w, x) for x in long))
    return max(whole * 0.8 if whole >= 0.8 else whole * 0.5, 0.45 * shared / max(1, len(long)))


def _name_score(asked: str, m: Match) -> float:
    return max((name_score(asked, n) for n in (m.name, *m.other_names) if n), default=0.0)


# The same city under two names.
_CITY_NAMES = [("bengaluru", "bangalore"), ("mumbai", "bombay"), ("kolkata", "calcutta"), ("chennai", "madras"),
               ("kochi", "cochin"), ("thiruvananthapuram", "trivandrum"), ("puducherry", "pondicherry", "pondy"),
               ("gurugram", "gurgaon"), ("mysuru", "mysore"), ("mangaluru", "mangalore"), ("visakhapatnam", "vizag"),
               ("vadodara", "baroda"), ("varanasi", "banaras", "benares"), ("hochiminhcity", "saigon"),
               ("kodagu", "coorg"), ("prayagraj", "allahabad"), ("udhagamandalam", "ooty"), ("newyork", "newyorkcity"),
               ("delhi", "newdelhi"), ("shimla", "simla"), ("yangon", "rangoon"), ("beijing", "peking")]


def _mentions(where: str, area: str) -> bool:
    """Is this area or city named in an address, allowing for spelling ("Koramangala", "Kormangala")?"""
    want = name_key(area)
    if not want:
        return False
    names = next((g for g in _CITY_NAMES if want in g), (want,))
    if any(n in name_key(where) for n in names):
        return True
    return any(difflib.SequenceMatcher(None, want, name_key(seg)).ratio() >= 0.86 for seg in where.split(","))


def _street_or_stop(m: Match) -> bool:
    return m.category in ("highway", "railway", "public_transport") or m.primary_type in ("bus_stop", "station", "platform")


_centres: dict[str, tuple[tuple[float, float], float] | None] = {}


def _area_centre(address: str, city: str, country: str) -> tuple[tuple[float, float], float] | None:
    """Where the neighbourhood (or street, or landmark) in an address is, and how many km around it still count as
    being there. Remembered, as posts name the same few areas again and again."""
    landmarks, streets, areas = _address_parts(address, city)
    tries = []
    if areas:
        tries += [", ".join(areas[-2:])] + ([areas[-1]] if len(areas) > 1 else [])
    tries += (streets[:1] + landmarks[:1]) if not tries else []
    for what in tries:
        q = ", ".join(x for x in (what, city, country) if x)
        if q not in _centres:
            want = what.split(",")[0]
            hits = [m for m in search(q, None, 8) if _mentions(m.name, want) or _mentions(want, m.name)
                    or name_score(want, m.name) >= 0.7]
            settled = [m for m in hits if m.category in ("place", "boundary")]
            m = (settled or hits or [None])[0]
            if len(_centres) > 3000:
                _centres.clear()
            km = 0.0
            if m:
                km = 3.5 if m.primary_type in ("city", "town") else 2.5 if areas else 1.5
            _centres[q] = ((m.lat, m.lng), km) if m else None
        if _centres[q]:
            return _centres[q]
    return None


def _split_glued(name: str) -> str | None:
    """A long one-word name cut in two where two consonants meet: "Thipsamai" -> "Thip samai". Names written in
    another alphabet are spaced differently from sign to sign."""
    if " " in name.strip() or len(name) < 8 or not name.isascii():
        return None
    v = "aeiouyAEIOUY"
    cuts = [i for i in range(3, len(name) - 2) if name[i - 1] not in v and name[i] not in v
            and name[i - 1].isalpha() and name[i].isalpha() and name[i] not in "hHrRlL"]
    if not cuts:
        return None
    i = min(cuts, key=lambda i: abs(i - len(name) / 2))
    return f"{name[:i]} {name[i:]}"


_JOINERS = {"and", "&", "n", "of", "the", "de", "la", "at", "by", "x"}  # "Soup and" is nobody's name


def find(name: str, city: str = "", country: str = "", address_hint: str = "",
         near: tuple[float, float] | None = None, *, kind: str = "", within_km: float | None = None) -> Match | None:
    """The best match for a named place, or None when nothing on the map resembles it.

    Asks the most specific question first and stops at the first answer that fits both the name and the area. When
    the post named an area, branches elsewhere in the city lose to the one there. unsure is set on the result when
    the area couldn't be confirmed, the name is only a likeness, or it could as well be another branch.
    kind is what the place is said to be (restaurant, cafe...): a bus stop of the same name isn't a cafe.
    within_km: only look that far around `near` (for a pin we already have)."""
    name = " ".join(name.split())
    if not name_key(name):
        return None
    if within_km and near:
        hits = [(m, _name_score(name, m)) for m in search_within(core_name(name), near, within_km)]
        good = [(m, s) for m, s in hits if s >= 0.6 and not (_street_or_stop(m) and s < 0.9)]
        good.sort(key=lambda x: (-round(x[1], 1), _km(near, (x[0].lat, x[0].lng))))
        if good:
            good[0][0].unsure = good[0][1] < SURE_NAME
        return good[0][0] if good else None

    if not city and address_hint:
        city = _city_of(address_hint)
    # What the hint narrows it down to, beyond the city itself.
    landmarks, streets, areas = _address_parts(address_hint, city)
    local = areas or streets or landmarks
    centre: tuple[tuple[float, float], float] | None = None
    looked_for_centre = False
    best: tuple[float, float, bool, Match] | None = None  # total, name score, in the area, match
    rivals: list[Match] = []  # other places of just this name

    def in_area(m: Match) -> bool:
        if any(_mentions(m.full_address or m.address, x) for x in local):
            return True
        return bool(centre) and _km(centre[0], (m.lat, m.lng)) <= centre[1]

    def consider(hits: list[Match]) -> None:
        nonlocal best
        for i, m in enumerate(hits):
            if m.lat is None:
                continue
            ns = _name_score(name, m)
            if ns < LIKE_NAME:
                continue
            if _street_or_stop(m):
                if kind in _EATS or ns < 0.9 or m.primary_type in ("bus_stop", "traffic_signals", "platform", "stop"):
                    continue
                ns -= 0.1
            if ns >= 0.85:
                rivals.append(m)
            there = in_area(m)
            total = ns + (0.3 if there else 0) - 0.01 * i
            if centre and not there:
                total -= min(0.1, _km(centre[0], (m.lat, m.lng)) / 200)
            if city and not _mentions(m.full_address or m.address or m.city, city) and (m.full_address or m.address):
                total -= 0.15
            if best is None or total > best[0]:
                best = (total, ns, there, m)

    def settled() -> bool:
        return best is not None and best[1] >= SURE_NAME and (best[2] or not local)

    def ask(q: str) -> None:
        if q and q not in asked:
            asked.add(q)
            consider(search(q, None if city else near, 5))

    def step(fn, *args) -> None:
        """An extra look that may fail when we already have something: a slow map mustn't lose that."""
        try:
            fn(*args)
        except httpx.HTTPError:
            if best is None:
                raise

    asked: set[str] = set()
    tail = [x for x in (city, country) if x]
    ask(", ".join([name] + [x for x in (address_hint,) if x] + tail))
    if not settled() and local:
        def look_around() -> None:
            nonlocal centre, looked_for_centre, best
            looked_for_centre = True
            centre = _area_centre(address_hint, city, country)
            if centre and best:  # judge what we have again, now that we know where the area is
                again, best = best[3], None
                consider([again])
            if centre and not settled():
                consider(search_within(core_name(name), centre[0], centre[1]))
        try:
            look_around()
        except httpx.HTTPError:
            pass  # the area is a refinement: carry on without it
    if not settled():
        step(ask, ", ".join([name] + tail))
    if best is None:
        # OpenStreetMap search matches spelling exactly: "Brahmins Coffee Bar" finds nothing but
        # "Brahmin's Coffee Bar" does. Retry possessive spellings, one word at a time.
        for alt in possessive_variants(name)[:2]:
            if best is None:
                ask(", ".join([alt] + [x for x in (address_hint,) if x] + tail))
    if best is None and tail:
        core = core_name(name)
        words = core.split()
        short = words[:3] if len(words) > 2 and words[1].lower() in _JOINERS else words[:2]
        for alt in dict.fromkeys(x for x in (core, " ".join(short) if len(words) > len(short) else "",
                                             _split_glued(name) or "") if x and name_key(x) and len(name_key(x)) > 3):
            if best is None:
                ask(", ".join([alt] + tail))
    if best is None:
        return None
    _total, ns, there, m = best
    elsewhere = [r for r in rivals if _km((r.lat, r.lng), (m.lat, m.lng)) > 1.0]
    m.unsure = bool(ns < SURE_NAME or (local and not there) or (elsewhere and not local)
                    or not (city or country or local or near))
    return m


# ---------- pinning a place that isn't on the map, from the address someone gave ----------
_LANDMARK = re.compile(r"^(?:opp(?:osite)?\.?|near(?:by)?|beside|behind|next to|in front of|adjacent to|close to)\s+(.+)$", re.I)
# "No. 27", "Shop No 7", "#12-A", "G2", "Flat B". It needs a digit or a lone letter: "Noida" and "Flatiron" are areas.
_UNIT = re.compile(r"^(?:(?:shop|plot|door|flat|unit|site|stall)(?![a-z])\.?\s*)?(?:(?:no|number)(?![a-z])\.?\s*|#\s*)?"
                   r"(?:[a-z]{0,2}[/-]?\d[\w/-]*|[a-z])$|\b(?:floor|flr)\b", re.I)
_LOOSE = {"off", "near", "opp", "opposite", "behind", "beside", "next to", "above", "below", "at", "in", "and"}
_PIN = re.compile(r"\b\d{5,6}\b")
_STREETISH = re.compile(r"\b(?:rd|road|street|st|main|cross|marg|lane|ln|avenue|ave)\b", re.I)
_GENERIC_TAIL = re.compile(r"\s+(?:college|school|hospital|mall|temple|church|mosque|station|metro|bus stop)$", re.I)


def _norm(s: str) -> str:
    s = re.sub(r"\brd\b", "road", s.lower())
    s = re.sub(r"\bst\b", "street", s)
    return " ".join(re.sub(r"[^a-z0-9 ]+", " ", s).split())


_STATES = {"karnataka", "maharashtra", "delhi", "tamil nadu", "telangana", "kerala", "india", "goa", "west bengal",
           "gujarat", "rajasthan", "uttar pradesh", "haryana", "punjab", "andhra pradesh", "himachal pradesh",
           "uttarakhand", "madhya pradesh", "bihar", "odisha", "assam", "thailand", "japan", "singapore", "uae",
           "united arab emirates", "usa", "united states", "uk", "united kingdom", "italy", "france", "spain",
           "indonesia", "vietnam", "malaysia", "sri lanka"}


def _segments(address: str) -> list[str]:
    segs = [_PIN.sub("", s).strip(" .-") for s in address.split(",")]
    return [s for s in segs if s]


def _city_of(address: str) -> str:
    """The city in a written address: the last part that isn't a state, a country, a street or a house number."""
    segs = [s for s in _segments(address) if s.lower() not in _STATES - {"delhi", "singapore"}]
    if not segs or _UNIT.search(segs[-1]) or _STREETISH.search(segs[-1]) or _LANDMARK.match(segs[-1]):
        return ""
    return segs[-1]


def _address_parts(address: str, city: str = "") -> tuple[list[str], list[str], list[str]]:
    """An address split into its landmarks, streets and areas, leaving out house numbers, the city and the state."""
    city_l = city.lower()
    cities = next((set(g) | {city_l} for g in _CITY_NAMES if name_key(city) in g), {city_l})
    segs = [s for s in _segments(address) if s.lower() not in cities | _STATES]
    landmarks, streets, areas = [], [], []
    for s in segs:
        m = _LANDMARK.match(s)
        if m:
            landmarks.append(m.group(1).strip())
        elif _UNIT.search(s) or s.lower() in _LOOSE:  # "Off, Perry Cross Rd": a word left over from the commas
            continue
        elif _STREETISH.search(s):
            streets.append(re.sub(r"\bRd\b", "Road", s))
        else:
            areas.append(s)
    return landmarks, streets, areas


def names_a_spot(address: str) -> bool:
    """Does this address point at a spot (a street, a house number, a landmark), or only name an area?"""
    return any(_LANDMARK.match(s) or _UNIT.search(s) or _STREETISH.search(s) for s in _segments(address))


def address_candidates(address: str, city: str = "") -> list[tuple[str, str]]:
    """Shorter searches for an address the map can't read whole, most precise first.
    Returns (query, what_to_match) pairs: a result counts only if its name matches what_to_match."""
    landmarks, streets, areas = _address_parts(address, city)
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
        hits[0].unsure = not names_a_spot(address)
        return hits[0], address
    *_, areas = _address_parts(address, city)
    for query, want in address_candidates(address, city):
        for m in search(query, near, 1):
            a, b = _norm(m.name), _norm(want)
            if a and b and (a in b or b in a):
                m.unsure = want in areas  # only the middle of the neighbourhood: the place itself can be a walk away
                label = query.replace(want, m.name, 1)  # the map's own spelling: "NIFT College", not "nift college"
                return m, label.rsplit(", " + city, 1)[0] if city else label
    return None
