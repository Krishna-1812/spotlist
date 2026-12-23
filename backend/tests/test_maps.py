"""Matching names to the map: the right branch, honest doubts, tidy addresses, and Google Maps links."""
import json
import os
import tempfile

os.environ.setdefault("SPOTLIST_DB", os.path.join(tempfile.mkdtemp(), "test.db"))

import httpx
import pytest
from fastapi.testclient import TestClient

from app import db, extract, friends, main, places, upkeep


@pytest.fixture(autouse=True)
def openstreetmap_only(monkeypatch):
    for k in ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "APIFY_TOKEN"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setattr(places, "GOOGLE_KEY", "")
    places._centres.clear()
    places._answers.clear()


@pytest.fixture()
def client():
    return TestClient(main.app)


def auth(client, name="Asha"):
    r = client.post("/api/auth/register", json={"display_name": name}).json()
    return {"Authorization": f"Bearer {r['token']}"}


def spot(name, lat, lng, road="", area="", city="Bengaluru", kind="restaurant", **extra):
    """One OpenStreetMap search hit."""
    addr = {"road": road, "suburb": area, "city_district": "East Zone", "city": city, "county": "Bangalore East",
            "state_district": "Bangalore Urban", "state": "Karnataka", "postcode": "560038", "country": "India",
            "country_code": "in"}
    addr = {k: v for k, v in addr.items() if v}
    return {"osm_type": "node", "osm_id": abs(hash((name, lat, lng))) % 10**6, "lat": str(lat), "lon": str(lng),
            "name": name, "category": "amenity", "type": kind, "address": addr,
            "display_name": ", ".join([name, *[v for k, v in addr.items() if k != "country_code"]]), "extratags": {}} | extra


class Map:
    """Answers searches from a list of places: a hit must contain the words asked for, and lie in the box if there is one."""

    def __init__(self, spots, areas=()):
        self.spots, self.areas, self.asked = spots, list(areas), []

    def __call__(self, path, params):
        q = params.get("q", "")
        self.asked.append(q)
        first = places.name_key(q.split(",")[0])
        hits = [s for s in self.areas if places.name_key(s["name"]) == first]
        hits += [s for s in self.spots if first in places.name_key(s["name"]) or places.name_key(s["name"]) in first]
        if params.get("viewbox") and str(params.get("bounded", "")) == "1":
            a, b, c, d = (float(x) for x in params["viewbox"].split(","))
            hits = [s for s in hits if min(a, c) <= float(s["lon"]) <= max(a, c) and min(b, d) <= float(s["lat"]) <= max(b, d)]
        return hits[:int(params.get("limit", 5))]


INDIRANAGAR = spot("Indiranagar", 12.9784, 77.6408, kind="suburb", category="place")


# ------------------------------------------------------------------ asking the map
class Answer:
    def __init__(self, hits):
        self.text = json.dumps(hits)

    def raise_for_status(self):
        pass

    def json(self):
        return json.loads(self.text)


def test_the_map_is_asked_once_a_second_and_never_twice_for_the_same_thing(monkeypatch):
    clock, asked = [100.0], []
    monkeypatch.setattr(places, "_nominatim_last", 0.0)
    monkeypatch.setattr(places.time, "monotonic", lambda: clock[0])
    monkeypatch.setattr(places.time, "sleep", lambda s: clock.__setitem__(0, clock[0] + s))

    def get(url, params, **kw):
        asked.append((clock[0], params["q"]))
        clock[0] += 0.7  # a slow answer counts towards the second
        return Answer([spot(params["q"], 12.9, 77.6)])

    monkeypatch.setattr(places.httpx, "get", get)
    first = places._nominatim("search", {"q": "Toit", "limit": 5})
    first[0]["name"] = "scribbled on"
    assert places._nominatim("search", {"limit": 5, "q": "Toit"})[0]["name"] == "Toit"
    places._nominatim("search", {"q": "Koshy's", "limit": 5})
    assert [q for _, q in asked] == ["Toit", "Koshy's"]
    assert 1.0 <= asked[1][0] - asked[0][0] < 1.2

    clock[0] += places.ANSWERS_FOR
    places._nominatim("search", {"q": "Toit", "limit": 5})
    assert len(asked) == 3  # a day later it asks again


def test_a_map_error_is_not_remembered(monkeypatch):
    monkeypatch.setattr(places.time, "sleep", lambda s: None)
    tries = []

    def get(url, **kw):
        tries.append(url)
        if len(tries) == 1:
            raise httpx.ReadTimeout("slow")
        return Answer([])

    monkeypatch.setattr(places.httpx, "get", get)
    with pytest.raises(httpx.ReadTimeout):
        places._nominatim("search", {"q": "Toit"})
    assert places._nominatim("search", {"q": "Toit"}) == []


@pytest.mark.parametrize("area", ["Noida", "Norwich", "Nolita", "Flatiron", "Shoreditch", "Sitges", "Doorn"])
def test_an_area_is_not_a_door_number(area):
    assert places._address_parts(area, "X")[2] == [area]
    assert places._city_of(f"Sector 18, {area}") == area


@pytest.mark.parametrize("unit", ["No. 27", "no 27/4", "Shop No 7", "shop no. 12-A", "Shop 7", "#12", "Flat B", "G2",
                                  "221B", "Ground Floor", "Unit 4", "Off"])
def test_door_numbers_and_loose_words_are_not_searched_for(unit):
    assert places._address_parts(f"{unit}, Bandra West", "Mumbai") == ([], [], ["Bandra West"])


def test_half_a_name_is_not_searched_for(monkeypatch):
    m = Map([])
    monkeypatch.setattr(places, "_nominatim", m)
    assert places.find("Soup and Salad Van", "Mumbai", "India") is None
    assert "Soup and Salad, Mumbai, India" in m.asked and "Soup and, Mumbai, India" not in m.asked


# ------------------------------------------------------------------ choosing between hits
def test_the_branch_in_the_named_area_wins(monkeypatch):
    far = spot("Third Wave Coffee", 13.0358, 77.5970, "Outer Ring Road", "Hebbal", kind="cafe")
    near = spot("Third Wave Coffee", 12.9780, 77.6400, "100 Feet Road", "Indiranagar", kind="cafe")
    monkeypatch.setattr(places, "_nominatim", Map([far, near], [INDIRANAGAR]))
    m = places.find("Third Wave Coffee", "Bengaluru", "India", "Indiranagar")
    assert (round(m.lat, 3), m.unsure) == (12.978, False)
    # only the far branch is on the map: better than nothing, but said to be a guess
    monkeypatch.setattr(places, "_nominatim", Map([far], [INDIRANAGAR]))
    m = places.find("Third Wave Coffee", "Bengaluru", "India", "Indiranagar")
    assert (round(m.lat, 3), m.unsure) == (13.036, True)


def test_the_named_area_counts_for_more_than_a_perfect_spelling(monkeypatch):
    far = spot("Third Wave Coffee", 13.0358, 77.5970, "Outer Ring Road", "Hebbal", kind="cafe")
    near = spot("Third Wave Coffee Roasters", 12.9780, 77.6400, "100 Feet Road", "Indiranagar", kind="cafe")
    monkeypatch.setattr(places, "_nominatim", Map([far, near]))
    m = places.find("Third Wave Coffee", "Bengaluru", "India", "Indiranagar")
    assert m.name == "Third Wave Coffee Roasters"


def test_two_branches_and_no_area_is_a_guess(monkeypatch):
    a, b = spot("Truffles", 12.9716, 77.6010, "St Marks Road"), spot("Truffles", 12.9340, 77.6140, "Koramangala Road")
    monkeypatch.setattr(places, "_nominatim", Map([a, b]))
    assert places.find("Truffles", "Bengaluru").unsure is True
    monkeypatch.setattr(places, "_nominatim", Map([a]))
    assert places.find("Truffles", "Bengaluru").unsure is False


def test_a_hit_with_another_name_is_refused(monkeypatch):
    monkeypatch.setattr(places, "_nominatim", lambda path, params: [
        spot("Secret Story Bar", 12.978, 77.640, kind="bar"), spot("The Chef's Story", 12.979, 77.641),
        spot("Coffee Board", 12.980, 77.642, kind="cafe")])
    assert places.find("Story Coffee House", "Bengaluru", "India", "Indiranagar") is None


def test_a_bus_stop_is_not_the_cafe(monkeypatch):
    monkeypatch.setattr(places, "_nominatim", lambda path, params: [
        spot("Toit", 12.978, 77.640, kind="bus_stop", category="highway")])
    assert places.find("Toit", "Bengaluru", kind="bar") is None


@pytest.mark.parametrize("asked,got,like", [
    ("Toit", "Toit", 1.0), ("Cafe Noir", "Café Noir", 1.0), ("Brahmins Coffee Bar", "Brahmin's Coffee Bar", 1.0),
    ("Thipsamai", "Thip Samai", 1.0)])
def test_same_names_score_full(asked, got, like):
    assert places.name_score(asked, got) == like


@pytest.mark.parametrize("asked,got", [("Story Coffee House", "Coorg Story's"), ("Louis Burger", "Burger King"),
                                       ("Birdsong Cafe", "Cafe Coffee Day"), ("Zima", "Sima Stores")])
def test_different_names_score_low(asked, got):
    assert places.name_score(asked, got) < places.LIKE_NAME


# ------------------------------------------------------------------ addresses
def test_addresses_are_short_and_readable(monkeypatch):
    monkeypatch.setattr(places, "_nominatim", Map([spot("Toit", 12.979, 77.6408, "100 Feet Road", "Indiranagar")]))
    m = places.find("Toit", "Bengaluru")
    assert m.address == "100 Feet Road, Indiranagar, Bengaluru"
    assert "full_address" not in places.public(m) and "unsure" not in places.public(m)


# ------------------------------------------------------------------ one key for names in every script
def test_one_name_key_for_every_script():
    k = places.name_key
    assert friends.name_key is places.name_key
    assert k("Café Zoë") == k("CAFE ZOE") and k("Bala ji") == k("Balaji") and k("Smør") == k("Smor")
    assert k("ร้านเจ๊โอว") and k("ร้านเจ๊โอว") != k("ทิพย์สมัย")
    assert k("一蘭") != k("すし大") and k("ಬ್ರಾಹ್ಮಿನ್ಸ್") != k("ವಿದ್ಯಾರ್ಥಿ ಭವನ")
    assert k("7-Eleven") == "7eleven" and k("!!!") == k("") == k(None) == "" and k("☕") == ""


def test_places_named_in_other_scripts_are_not_merged(client):
    h = auth(client)
    with db.session() as c:
        uid = c.execute("SELECT id FROM users ORDER BY id DESC LIMIT 1").fetchone()[0]
        ids = [main._upsert_place(c, uid, places.Match(name=n, lat=35.0, lng=139.0, provider="import"), "restaurant", "", {})
               for n in ("一蘭", "すし大", "☕", "🍜", "一蘭")]
    assert len(set(ids[:4])) == 4 and ids[4] == ids[0]


# ------------------------------------------------------------------ Google Maps links
def maps_link(client, h, url):
    r = client.post("/api/links", json={"url": url}, headers=h)
    assert r.status_code == 202, r.text
    return client.get(f"/api/links/{r.json()['id']}", headers=h).json()


def listing(name, lat, lng, **kw):
    return places.Match(name=name, lat=lat, lng=lng, city="Bengaluru", country="India", country_code="IN", address="100 Feet Road",
                        provider="osm", provider_id=f"node/{int(lat * 1e5)}", phone="+91 1", rating=4.5,
                        opening_hours=["Mon: 9-5"], website="https://x", **kw)


def test_an_exact_pin_never_moves(client, monkeypatch):
    h = auth(client)
    near = listing("Toit", 12.9800, 77.6408)       # about 100 m off: the same place, so its details are used
    monkeypatch.setattr(places, "find", lambda *a, **k: near)
    p = maps_link(client, h, "https://www.google.com/maps/place/Toit/@12.9,77.6,17z/data=!3d12.9791!4d77.6408")["places"][0]
    assert (p["lat"], p["lng"], p["phone"], p["rating"], p["unsure"]) == (12.9791, 77.6408, "+91 1", 4.5, False)


def test_details_never_come_from_a_listing_further_away(client, monkeypatch):
    h = auth(client)
    monkeypatch.setattr(places, "find", lambda *a, **k: listing("Truffles", 12.9850, 77.6408))  # 650 m away
    monkeypatch.setattr(places, "reverse", lambda lat, lng: listing("Some Tower", lat, lng))
    p = maps_link(client, h, "https://www.google.com/maps/place/Truffles/data=!3d12.9791!4d77.6408")["places"][0]
    assert (p["name"], p["lat"], p["lng"], p["address"]) == ("Truffles", 12.9791, 77.6408, "100 Feet Road")
    assert (p["phone"], p["rating"], p["opening_hours"], p["website"], p["unsure"]) == ("", None, [], "", False)


def test_the_middle_of_the_map_is_only_a_hint(client, monkeypatch):
    h = auth(client)
    asked = []

    def find(name, *a, **k):
        asked.append(k)
        return listing("Toit", 12.9791, 77.6408)
    monkeypatch.setattr(places, "find", find)
    p = maps_link(client, h, "https://www.google.com/maps/place/Toit/@12.9850,77.6450,15z")["places"][0]
    assert (p["lat"], p["lng"], p["unsure"]) == (12.9791, 77.6408, False)  # the listing, not the map's middle
    assert asked[0]["within_km"] == 3.0
    # not on the map at all: the middle of the map, and said to be a guess
    monkeypatch.setattr(places, "find", lambda *a, **k: None)
    monkeypatch.setattr(places, "reverse", lambda lat, lng: listing("Tower", lat, lng))
    p = maps_link(client, h, "https://www.google.com/maps/place/Raju+Stall/@12.9350,77.6250,15z")["places"][0]
    assert (p["name"], p["lat"], p["unsure"], p["phone"]) == ("Raju Stall", 12.935, True, "")


def test_a_bare_map_view_is_saved_as_a_guess_with_a_name(client, monkeypatch):
    monkeypatch.setattr(places, "reverse", lambda lat, lng: listing("Cubbon Park", lat, lng))
    p = maps_link(client, auth(client), "https://www.google.com/maps/@12.9763,77.5929,17z")["places"][0]
    assert (p["name"], p["lat"], p["unsure"], p["phone"]) == ("Cubbon Park", 12.9763, True, "")
    monkeypatch.setattr(places, "reverse", lambda lat, lng: None)
    p = maps_link(client, auth(client), "https://www.google.com/maps/@12.9763,77.5929,17z")["places"][0]
    assert p["name"] == "Dropped pin"


def test_reading_google_maps_addresses():
    parse = lambda u: extract.parse_google_maps(u, None)
    # searched near one place, opened another: the last pin is the one opened
    p = parse("https://www.google.com/maps/place/Toit/@12.9,77.6,17z/data=!3d12.1!4d77.1!3m1!3d12.9791!4d77.6408")
    assert (p.name, p.lat, p.lng, p.exact) == ("Toit", 12.9791, 77.6408, True)
    p = parse("https://www.google.com/maps/place/Toit/@12.9850,77.6450,15z")
    assert (p.lat, p.exact, p.rough_km) == (12.985, False, 3.0)
    p = parse("https://maps.google.com/?q=12.9791,77.6408")
    assert (p.name, p.lat, p.exact) == ("", 12.9791, True)
    p = parse("https://maps.google.com/?q=Toit+Brewpub,+298,+100+Feet+Rd,+Indiranagar,+Bengaluru")
    assert (p.name, p.address, p.lat) == ("Toit Brewpub", "298, 100 Feet Rd, Indiranagar, Bengaluru", None)
    # a place's id hides roughly where it is (this one is the Eiffel Tower's)
    p = parse("https://maps.google.com/?q=Tour+Eiffel&ftid=0x47e66e2964e34e2d:0x8ddca9ee380ef7e0")
    assert places._km((p.lat, p.lng), (48.8584, 2.2945)) < p.rough_km and not p.exact
    p = parse("https://consent.google.com/m?continue=https://www.google.com/maps/place/Toit/data%3D!3d12.9791!4d77.6408&gl=DE")
    assert (p.name, p.lat) == ("Toit", 12.9791)
    with pytest.raises(extract.ExtractError):
        parse("https://www.google.com/maps")


def takeout(monkeypatch, client, h, url, name, found):
    """Import one Takeout entry that has a name and a link, but no coordinates."""
    from app import importer
    monkeypatch.setattr(places, "find", found)
    csv = f"Title,Note,URL,Comment\n{name},,{url},\n"
    r = client.post("/api/imports/file?name=Food.csv", content=csv.encode(), headers=h).json()
    client.post(f"/api/imports/{r['id']}/start", headers=h)
    importer.drain(main.process_source)
    return client.get(f"/api/imports/{r['id']}", headers=h).json()


def test_takeout_entry_without_coordinates_uses_its_link(client, monkeypatch):
    h = auth(client)
    seen = []

    def found(name, *a, **k):
        seen.append(k)
        return listing(name, 48.8584, 2.2945)
    takeout(monkeypatch, client, h,
            "https://www.google.com/maps/place/Tour+Eiffel/data=!4m2!3m1!1s0x47e66e2964e34e2d:0x8ddca9ee380ef7e0", "Tour Eiffel", found)
    p = client.get("/api/places", headers=h).json()[0]
    assert places._km(seen[0]["near"], (48.8584, 2.2945)) < 5 and p["unsure"] is False


def test_takeout_entry_found_only_by_name_is_a_guess(client, monkeypatch):
    h = auth(client)
    imp = takeout(monkeypatch, client, h, "https://www.google.com/maps/search/Toit", "Toit",
                  lambda name, *a, **k: listing(name, 12.9791, 77.6408))
    assert imp["done"] == 1 and client.get("/api/places", headers=h).json()[0]["unsure"] is True


# ------------------------------------------------------------------ doubts, and putting them right
def test_unsure_is_shown_and_a_sure_match_clears_it(client, monkeypatch):
    h = auth(client)
    monkeypatch.setattr(extract, "read_link", lambda *a: extract.Content(caption="Toit"))
    monkeypatch.setattr(extract, "extract_places", lambda t: extract.Extraction(summary="", places=[extract.ExtractedPlace(
        name="Toit", type="bar", city="Bengaluru", country="India", address_hint="", why="", recommended=[], price_hint="")]))
    for n, unsure in enumerate((True, False, True)):
        monkeypatch.setattr(places, "find", lambda *a, **k: listing("Toit", 12.9791, 77.6408, unsure=unsure))
        client.post("/api/links", json={"url": f"https://www.instagram.com/reel/Un{n}/"}, headers=h)
        ps = client.get("/api/places", headers=h).json()
        assert [p["unsure"] for p in ps] == [n == 0]  # once it's certain it stays certain


def test_relocate_moves_the_place_and_drops_what_the_old_spot_said(client):
    h = auth(client)
    pid = client.post("/api/places", json={"name": "Toit", "lat": 12.9, "lng": 77.5, "primary_type": "bar"}, headers=h).json()["id"]
    client.patch(f"/api/places/{pid}", json={"note": "Try the wheat beer", "liked": True}, headers=h)
    with db.session() as c:
        uid = c.execute("SELECT user_id FROM places WHERE id = ?", (pid,)).fetchone()[0]
        c.execute("UPDATE places SET phone = '1', website = 'w', rating = 4.1, rating_count = 9, price_level = '$$', "
                  "maps_url = 'm', opening_hours = '[\"Mon\"]', unsure = 1 WHERE id = ?", (pid,))
        sid = c.execute("INSERT INTO sources (user_id, url, kind, status, created_at) VALUES (?, 'https://x/', 'web', 'done', ?)",
                        (uid, db.now())).lastrowid
        c.execute("INSERT INTO place_sources VALUES (?,?,?)",
                  (pid, sid, '{"via": "caption", "approximate": true, "pinned_at": "80 Feet Road"}'))
    to = {"name": "", "lat": 12.9791, "lng": 77.6408, "address": "100 Feet Road", "city": "Bengaluru", "country": "India",
          "country_code": "IN", "provider": "osm", "provider_id": "node/9"}
    p = client.post(f"/api/places/{pid}/relocate", json=to, headers=h)
    assert p.status_code == 200, p.text
    p = p.json()
    assert (p["id"], p["name"], p["lat"], p["lng"], p["address"], p["city"]) == (
        pid, "Toit", 12.9791, 77.6408, "100 Feet Road", "Bengaluru")
    assert (p["phone"], p["website"], p["rating"], p["rating_count"], p["opening_hours"], p["maps_url"], p["unsure"]) == (
        "", "", None, None, [], "", False)
    assert (p["note"], p["liked"], p["type"]) == ("Try the wheat beer", True, "bar")
    full = client.get(f"/api/places/{pid}", headers=h).json()
    assert "approximate" not in full["sources"][0]["evidence"] and full["sources"][0]["evidence"]["via"] == "caption"

    assert client.post(f"/api/places/{pid}/relocate", json=to, headers=auth(client, "Ben")).status_code == 404
    assert client.post(f"/api/places/{pid}/relocate", json={**to, "lat": 123}, headers=h).status_code == 422


def test_searching_by_hand_returns_only_what_the_app_uses(client, monkeypatch):
    monkeypatch.setattr(places, "search", lambda *a, **k: [listing("Toit", 12.9, 77.6, unsure=True)])
    hit = client.get("/api/places/search?q=toit", headers=auth(client)).json()[0]
    assert hit["name"] == "Toit" and not {"unsure", "full_address", "other_names", "category"} & set(hit)


def test_a_place_the_map_has_twice_is_shown_once(client, monkeypatch):
    def at(name, lat, lng, address):
        return places.Match(name=name, lat=lat, lng=lng, address=address)
    fort = [at("Golconda Fort", 17.383, 78.401, address="Bada Bazaar, Hyderabad"),
            at("Golconda fort", 17.384, 78.402, address="Bada Bazaar, Hyderabad"),
            at("Golconda Fort", 17.5, 78.5, address="Another road, Hyderabad"),
            at("Golconda Fort", 18.1, 79.1, address=""), at("Golconda Fort", 18.2, 79.2, address="")]
    monkeypatch.setattr(places, "search", lambda *a, **k: fort)
    got = client.get("/api/places/search?q=golconda", headers=auth(client)).json()
    assert [round(h["lat"], 3) for h in got] == [17.383, 17.5, 18.1, 18.2]


@pytest.mark.parametrize("said, name, kind", [
    ("fort", "Golconda", "attraction"), ("books", "Blossom", "shopping"), ("garden", "Lalbagh", "nature"),
    ("yes", "Golconda Fort", "attraction"), ("", "Chatuchak Weekend Market", "shopping"), ("", "Nandi Hills", "nature"),
    ("", "Taj Mahal Tea House", "cafe"), ("", "The Park Hotel", "accommodation"), ("", "Beach Shack Cafe", "cafe"),
    ("", "Hill Road", "other"), ("", "Church Street Social", "other"), ("", "Candies", "other"), ("", "", "other"),
    ("restaurant", "The Garden", "restaurant"), ("", "\U0001f4cd", "other"),
])
def test_the_kind_of_a_place_comes_from_the_map_or_its_name(said, name, kind):
    assert places.kind_of(said, name) == kind


def test_an_exact_pin_keeps_the_name_in_the_link(client, monkeypatch):
    near = listing("Nandi Hills Playground", 13.3702, 77.6835)
    monkeypatch.setattr(places, "find", lambda *a, **k: near)
    h = auth(client)
    r = client.post("/api/links", headers=h, json={
        "url": "https://www.google.com/maps/place/Nandi+Hills/@13.37,77.68,15z/data=!3m1!4b1!8m2!3d13.3702!4d77.6835"}).json()
    p = client.get(f"/api/links/{r['id']}", headers=h).json()["places"][0]
    assert (p["name"], p["type"], p["lat"]) == ("Nandi Hills", "nature", 13.3702)


def test_older_saves_get_their_kind_at_startup(client):
    h = auth(client)
    pid = client.post("/api/places", json={"name": "Aguada Fort", "lat": 15.49, "lng": 73.77}, headers=h).json()["id"]
    odd = client.post("/api/places", json={"name": "Candies", "lat": 19.06, "lng": 72.83}, headers=h).json()["id"]
    with db.session() as c:
        c.execute("UPDATE places SET type = 'other' WHERE id IN (?, ?)", (pid, odd))
    upkeep.name_kinds()
    got = {p["id"]: p["type"] for p in client.get("/api/places", headers=h).json()}
    assert (got[pid], got[odd]) == ("attraction", "other")


def test_saying_the_pin_is_right_ends_the_best_guess(client):
    h = auth(client)
    pid = client.post("/api/places", json={"name": "Candies", "lat": 19.06, "lng": 72.83}, headers=h).json()["id"]
    with db.session() as c:
        c.execute("UPDATE places SET unsure = 1 WHERE id = ?", (pid,))
        uid = c.execute("SELECT user_id FROM places WHERE id = ?", (pid,)).fetchone()[0]
        sid = c.execute("INSERT INTO sources (user_id, url, kind, status, created_at) VALUES (?, 'https://x.co/1', 'web', "
                        "'done', 1)", (uid,)).lastrowid
        c.execute("INSERT INTO place_sources (place_id, source_id, evidence) VALUES (?, ?, ?)",
                  (pid, sid, '{"approximate": true, "pinned_at": "Bandra", "via": "caption"}'))
    assert client.patch(f"/api/places/{pid}", json={"unsure": True}, headers=h).status_code == 422  # only "sure" can be said
    p = client.patch(f"/api/places/{pid}", json={"unsure": False}, headers=h).json()
    assert (p["unsure"], p["name"], p["lat"]) == (False, "Candies", 19.06)
    assert client.get(f"/api/places/{pid}", headers=h).json()["sources"][0]["evidence"] == {"via": "caption"}
