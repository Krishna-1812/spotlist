import os
import tempfile

os.environ["SPOTLIST_DB"] = os.path.join(tempfile.mkdtemp(), "test.db")

import pytest
from fastapi.testclient import TestClient

import json

import httpx

from app import db, extract, locate, main, places


@pytest.fixture(autouse=True)
def no_real_services(monkeypatch):
    # Tests never reach Claude or Apify for real, even when the developer's shell has keys set.
    for k in ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "APIFY_TOKEN"):
        monkeypatch.delenv(k, raising=False)


@pytest.fixture()
def client():
    return TestClient(main.app)


def auth(client, name="Asha"):
    r = client.post("/api/auth/register", json={"display_name": name})
    assert r.status_code == 200
    return {"Authorization": f"Bearer {r.json()['token']}"}


def fake_match(name, lat=12.97, lng=77.59, city="Bengaluru", pid=None):
    return places.Match(name=name, lat=lat, lng=lng, city=city, country="India", country_code="IN",
                        provider="osm", provider_id=pid or f"node/{abs(hash(name)) % 10**6}")


def test_requires_auth(client):
    assert client.get("/api/places").status_code == 401
    assert client.get("/api/places", headers={"Authorization": "Bearer nope"}).status_code == 401


def test_classify():
    assert extract.classify("https://maps.app.goo.gl/abc") == "google_maps"
    assert extract.classify("https://www.google.com/maps/place/X/@1,2,3z") == "google_maps"
    assert extract.classify("https://www.instagram.com/reel/abc/") == "instagram"
    assert extract.classify("https://vm.tiktok.com/xyz") == "tiktok"
    assert extract.classify("https://youtu.be/xyz") == "youtube"
    assert extract.classify("https://example.com/blog") == "web"


def test_first_url_from_shared_text():
    assert extract.first_url("Check this out! https://www.instagram.com/reel/C1/?igsh=x).") == \
        "https://www.instagram.com/reel/C1/?igsh=x"


def test_parse_google_maps_place_url():
    url = "https://www.google.com/maps/place/Toit+Brewpub/@12.979,77.640,17z/data=!3m1!4b1!4m6!3m5!1s0x0:0x0!8m2!3d12.9791!4d77.6408"
    pin = extract.parse_google_maps(url, client=None)
    assert pin.name == "Toit Brewpub"
    assert (pin.lat, pin.lng) == (12.9791, 77.6408)  # place coords (!3d!4d), not the viewport (@)


def test_parse_google_maps_query_url():
    pin = extract.parse_google_maps("https://maps.google.com/?q=Cubbon+Park,+Bengaluru", client=None)
    assert pin.name == "Cubbon Park, Bengaluru"


def test_instagram_caption_parsing(monkeypatch):
    page = ('<meta property="og:description" content="1,204 likes, 33 comments - foodie.blr on May 2, 2026: '
            '&quot;Best dosa at CTR Malleshwaram!&quot;" /><meta property="og:image" content="https://img/x.jpg">')

    class Resp:
        status_code, text = 200, page

    class C:
        def get(self, *a, **k):
            return Resp()

    c = extract.read_link("https://www.instagram.com/p/x/", "instagram", C())
    assert c.caption == "Best dosa at CTR Malleshwaram!"
    assert c.author == "foodie.blr"
    assert c.thumbnail_url == "https://img/x.jpg"


def test_web_page_retries_with_app_name_when_refused():
    # Wikipedia answers 429 to a browser name that isn't a real browser, 200 to an honest app name.
    seen = []

    class C:
        def get(self, url, headers=None, **k):
            seen.append(headers["User-Agent"])
            ok = headers["User-Agent"] == extract.APP_UA
            return type("R", (), {"status_code": 200 if ok else 429,
                                  "text": "<title>Lalbagh</title><p>Lalbagh Botanical Garden, Bengaluru</p>" if ok else "err"})()

    c = extract.read_link("https://en.wikipedia.org/wiki/Lalbagh", "web", C())
    assert seen == [extract.BROWSER_UA, extract.APP_UA]
    assert "Lalbagh Botanical Garden" in c.body


def test_link_to_places_flow(client, monkeypatch):
    h = auth(client)
    monkeypatch.setattr(extract, "read_link",
                        lambda url, kind, http: extract.Content(caption="Go to CTR and Toit", author="@blrfood"))
    monkeypatch.setattr(extract, "extract_places", lambda text: extract.Extraction(summary="Bengaluru food", places=[
        extract.ExtractedPlace(name="CTR", type="restaurant", city="Bengaluru", country="India", address_hint="Malleshwaram",
                               why="Famous benne dosa", recommended=["benne masala dosa"], price_hint="₹150"),
        extract.ExtractedPlace(name="Toit", type="bar", city="Bengaluru", country="India", address_hint="Indiranagar",
                               why="Craft beer", recommended=[], price_hint=""),
        extract.ExtractedPlace(name="Nowhere Cafe", type="cafe", city="", country="", address_hint="",
                               why="", recommended=[], price_hint=""),
    ]))
    monkeypatch.setattr(places, "find", lambda name, *a, **k: None if name == "Nowhere Cafe" else fake_match(name))

    r = client.post("/api/links", json={"url": "Look! https://www.instagram.com/reel/abc/"}, headers=h)
    assert r.status_code == 202
    sid = r.json()["id"]
    s = client.get(f"/api/links/{sid}", headers=h).json()
    assert s["status"] == "done", s
    assert [p["name"] for p in s["places"]] == ["CTR", "Toit"]  # unfindable place dropped
    assert s["places"][0]["details"]["recommended"] == ["benne masala dosa"]

    # same link again -> already saved, no duplicate source
    again = client.post("/api/links", json={"url": "https://www.instagram.com/reel/abc/"}, headers=h).json()
    assert again["already_saved"] is True
    listed = client.get("/api/places", headers=h).json()
    assert len(listed) == 2
    # each save says where it first came from, for the memory line in the app's lists
    assert {(p["source_kind"], p["source_author"]) for p in listed} == {("instagram", "@blrfood")}
    col = client.post("/api/collections", json={"title": "Bengaluru eats"}, headers=h).json()
    client.post(f"/api/collections/{col['id']}/items", json={"place_ids": [p["id"] for p in listed]}, headers=h)
    items = client.get(f"/api/collections/{col['id']}", headers=h).json()["items"]
    assert {(i["source_kind"], i["source_author"]) for i in items} == {("instagram", "@blrfood")}

    cities = client.get("/api/places/cities", headers=h).json()
    assert cities[0]["country"] == "India" and cities[0]["cities"][0]["count"] == 2


def test_failed_link_is_recorded(client, monkeypatch):
    h = auth(client)

    def boom(url, kind, http):
        raise extract.ExtractError("Instagram didn't let us read this post. Paste the caption and try again.")

    monkeypatch.setattr(extract, "read_link", boom)
    sid = client.post("/api/links", json={"url": "https://www.instagram.com/p/zzz/"}, headers=h).json()["id"]
    s = client.get(f"/api/links/{sid}", headers=h).json()
    assert s["status"] == "failed" and "Paste the caption" in s["error"]


def test_hidden_location_post_keeps_caption_and_says_why(client, monkeypatch):
    # Real reel shape: the creator withholds the place behind "Comment 'loc'".
    cap = "Dilli Wale Chole Kulche ❤️\n\n📍Comment “loc”\n\n#bangalorefoodies"
    h = auth(client)
    monkeypatch.setattr(extract, "read_link", lambda url, kind, http: extract.Content(caption=cap, author="yogesh"))
    monkeypatch.setattr(extract, "extract_places", lambda text: extract.Extraction(summary="Chole kulche reel", places=[]))
    sid = client.post("/api/links", json={"url": "https://www.instagram.com/reel/Dev9/"}, headers=h).json()["id"]
    s = client.get(f"/api/links/{sid}", headers=h).json()
    assert s["status"] == "failed"
    assert "comment or message" in s["error"]
    assert s["caption"] == cap and s["author"] == "yogesh"  # what was read is kept


def test_hides_location_phrases():
    for t in ["Comment “loc”", "comment 'location'", "DM for location", "dm me for the address",
              "Location in bio", "comment LINK"]:
        assert extract.hides_location(t), t
    for t in ["Best chole kulche at Sharma Ji, Koramangala", "Comments are welcome", "#bangalorefoodies"]:
        assert not extract.hides_location(t), t


def test_find_retries_possessive_spelling(monkeypatch):
    asked = []

    def fake_search(q, near=None, limit=1):
        asked.append(q)
        return [fake_match("Brahmin's Coffee Bar")] if q.startswith("Brahmin's Coffee Bar") else []

    monkeypatch.setattr(places, "search", fake_search)
    m = places.find("Brahmins Coffee Bar", "Bengaluru", "India", "Basavanagudi")
    assert m is not None and m.name == "Brahmin's Coffee Bar"
    assert asked[-1] == "Brahmin's Coffee Bar, Basavanagudi, Bengaluru, India"
    assert places.possessive_variants("Koshys") == ["Koshy's"]
    assert places.possessive_variants("Koshy's") == [] and places.possessive_variants("Bus Stop") == []


def test_pasted_caption_rescues_unreadable_post(client, monkeypatch):
    h = auth(client)
    monkeypatch.setattr(extract, "read_link", lambda *a: (_ for _ in ()).throw(extract.ExtractError("blocked")))
    seen = {}

    def fake_extract(text):
        seen["text"] = text
        return extract.Extraction(summary="", places=[extract.ExtractedPlace(
            name="Cafe Max", type="cafe", city="Bengaluru", country="India", address_hint="", why="",
            recommended=[], price_hint="")])

    monkeypatch.setattr(extract, "extract_places", fake_extract)
    monkeypatch.setattr(places, "find", lambda name, *a, **k: fake_match(name))
    sid = client.post("/api/links", json={"url": "https://www.instagram.com/p/q/", "text": "Loved Cafe Max"},
                      headers=h).json()["id"]
    assert client.get(f"/api/links/{sid}", headers=h).json()["status"] == "done"
    assert "Loved Cafe Max" in seen["text"]


def test_google_maps_link_needs_no_ai(client, monkeypatch):
    h = auth(client)
    monkeypatch.setattr(extract, "extract_places", lambda t: pytest.fail("AI must not be called for Maps links"))
    monkeypatch.setattr(places, "find", lambda name, *a, **k: fake_match("Toit Brewpub", 12.9791, 77.6408))
    url = "https://www.google.com/maps/place/Toit+Brewpub/@12.97,77.64,17z/data=!3d12.9791!4d77.6408"
    sid = client.post("/api/links", json={"url": url}, headers=h).json()["id"]
    s = client.get(f"/api/links/{sid}", headers=h).json()
    assert s["status"] == "done" and s["places"][0]["name"] == "Toit Brewpub"


def test_google_maps_link_saves_from_its_pin_when_map_search_is_down(client, monkeypatch):
    """The link already holds the name and the pin: a slow or failing map search mustn't lose the save."""
    h = auth(client)

    def down(*a, **k):
        raise httpx.ReadTimeout("map search timed out")
    monkeypatch.setattr(places, "find", down)
    monkeypatch.setattr(places, "reverse", down)
    url = "https://www.google.com/maps/place/Eiffel+Tower/@48.8583701,2.2944813,17z"
    sid = client.post("/api/links", json={"url": url}, headers=h).json()["id"]
    s = client.get(f"/api/links/{sid}", headers=h).json()
    assert s["status"] == "done", s
    p = s["places"][0]
    assert p["name"] == "Eiffel Tower" and abs(p["lat"] - 48.8583701) < 1e-6 and abs(p["lng"] - 2.2944813) < 1e-6


def test_google_maps_link_takes_the_match_at_its_pin_not_the_first_by_name(client, monkeypatch):
    """Map search ranks by name: near Lalbagh it put a botanical garden 20 km away first. The link's pin decides."""
    h = auth(client)
    far = fake_match("Atal Bihari Botanical Garden", 13.0297, 77.7564, city="Doddabanahalli")
    here = fake_match("Lalbagh Botanical Gardens", 12.9489, 77.5869)
    monkeypatch.setattr(places, "search", lambda q, near=None, limit=1: [far, here][:max(limit, 1)])
    url = "https://www.google.com/maps/place/Lalbagh+Botanical+Garden/@12.9507,77.5848,17z"
    sid = client.post("/api/links", json={"url": url}, headers=h).json()["id"]
    p = client.get(f"/api/links/{sid}", headers=h).json()["places"][0]
    assert p["name"] == "Lalbagh Botanical Gardens" and p["city"] == "Bengaluru"

    # only same-named places far away: keep the link's own name at its pin, with the area from the pin
    monkeypatch.setattr(places, "search", lambda q, near=None, limit=1: [far])
    monkeypatch.setattr(places, "reverse", lambda lat, lng: fake_match("12, Lalbagh Road", lat, lng, city="Bengaluru"))
    url = "https://www.google.com/maps/place/Glass+House+Lalbagh/@12.9507,77.5848,17z"
    sid = client.post("/api/links", json={"url": url}, headers=h).json()["id"]
    p = client.get(f"/api/links/{sid}", headers=h).json()["places"][0]
    assert p["name"] == "Glass House Lalbagh" and p["city"] == "Bengaluru"
    assert abs(p["lat"] - 12.9507) < 1e-6


def test_place_updates_and_privacy(client, monkeypatch):
    h1, h2 = auth(client, "A"), auth(client, "B")
    p = client.post("/api/places", json={"name": "Lalbagh", "lat": 12.95, "lng": 77.58, "city": "Bengaluru"},
                    headers=h1).json()
    r = client.patch(f"/api/places/{p['id']}", json={"liked": True, "note": "go early"}, headers=h1).json()
    assert r["liked"] is True and r["note"] == "go early"
    assert client.get(f"/api/places/{p['id']}", headers=h2).status_code == 404
    assert client.patch(f"/api/places/{p['id']}", json={"liked": False}, headers=h2).status_code == 404
    near = client.get("/api/places/nearby", params={"lat": 12.951, "lng": 77.581}, headers=h1).json()
    assert near and near[0]["distance_m"] < 200


def test_shared_collection(client):
    h1, h2 = auth(client, "Owner"), auth(client, "Friend")
    p = client.post("/api/places", json={"name": "Bylakuppe", "lat": 12.4, "lng": 76.0}, headers=h1).json()
    col = client.post("/api/collections", json={"title": "Coorg trip", "emoji": "🌿"}, headers=h1).json()
    assert col["role"] == "owner" and col["invite_code"]
    assert client.post(f"/api/collections/{col['id']}/items", json={"place_ids": [p["id"]]}, headers=h1).json()["added"] == 1
    assert client.get(f"/api/collections/{col['id']}", headers=h2).status_code == 404  # private until joined
    joined = client.post(f"/api/collections/join/{col['invite_code']}", headers=h2).json()
    assert joined["role"] == "editor" and "invite_code" not in joined
    detail = client.get(f"/api/collections/{col['id']}", headers=h2).json()
    assert [i["name"] for i in detail["items"]] == ["Bylakuppe"]
    assert client.get(f"/api/places/{p['id']}", headers=h2).status_code == 200  # visible via the shared list
    assert client.delete(f"/api/collections/{col['id']}", headers=h2).status_code == 403
    assert client.post(f"/api/collections/{col['id']}/leave", headers=h2).status_code == 204


def test_collection_cover_pins_and_cities(client):
    """A list's card draws a small map of its places and names its cities, so the list carries both."""
    h = auth(client)
    a = client.post("/api/places", json={"name": "Taberna", "lat": 38.7123456, "lng": -9.1398765, "city": "Lisbon",
                                         "primary_type": "restaurant"}, headers=h).json()
    b = client.post("/api/places", json={"name": "Majestic", "lat": 41.147, "lng": -8.606, "city": "Porto",
                                         "primary_type": "cafe"}, headers=h).json()
    col = client.post("/api/collections", json={"title": "Date nights", "emoji": "\U0001F377"}, headers=h).json()
    assert col["pins"] == [] and col["city_count"] == 0
    client.post(f"/api/collections/{col['id']}/items", json={"place_ids": [a["id"], b["id"]]}, headers=h)
    card = next(c for c in client.get("/api/collections", headers=h).json() if c["id"] == col["id"])
    assert card["city_count"] == 2
    assert sorted(p[2] for p in card["pins"]) == ["cafe", "restaurant"]
    assert [38.71235, -9.13988, "restaurant"] in card["pins"]


def test_username_rules(client):
    h1, h2 = auth(client), auth(client)
    assert client.patch("/api/me", json={"username": "asha.travels"}, headers=h1).status_code == 200
    assert client.patch("/api/me", json={"username": "asha.travels"}, headers=h2).status_code == 409
    assert client.patch("/api/me", json={"username": "No Spaces"}, headers=h2).status_code == 422
    assert client.get("/api/usernames/asha.travels").json() == {"available": False}


# ------------------------------------------------------------------ finding unnamed places
REEL = "https://www.instagram.com/reel/Dev9UlqqqQ6/?avpt=xyz"
HIDDEN_CAPTION = "Dilli Wale Chole Kulche \u2764\ufe0f\n\U0001F4CDComment \u201cloc\u201d\n#bangalorefoodies"
CREATOR_REPLY = "\U0001F4CD Sharma Ji Chole Kulche, 80 Feet Road, Koramangala 4th Block, Bengaluru"
APIFY_ITEMS = [
    {"id": "1", "text": "loc", "ownerUsername": "fan1", "likesCount": 0, "replies": [
        {"id": "1r", "text": CREATOR_REPLY, "ownerUsername": "yogeshtanwarrr", "likesCount": 3}]},
    {"id": "2", "text": "Is it in Indiranagar?", "ownerUsername": "fan2", "likesCount": 9, "replies": []},
    {"id": "3", "text": "loc", "ownerUsername": "fan3", "likesCount": 1},
    {"error": "not_found", "errorDescription": "x"},
]


def hidden_reel(monkeypatch, unnamed=True):
    monkeypatch.setattr(extract, "read_link", lambda url, kind, http: extract.Content(
        caption=HIDDEN_CAPTION, author="yogeshtanwarrr", thumbnail_url="https://cdn/x.jpg"))
    monkeypatch.setattr(extract, "extract_places", lambda text: extract.Extraction(
        summary="A Delhi-style chole kulche stall in Bengaluru", places=[], unnamed_place=unnamed))


def comment_reading(n, name="Sharma Ji Chole Kulche", hint="80 Feet Road, Koramangala 4th Block"):
    return locate.CommentReading(places=[locate.CommentPlace(
        name=name, type="food", city="Bengaluru", country="India", address_hint=hint,
        why="The creator's chole kulche reel", recommended=["chole kulche"], price_hint="", comment_number=n)])


def test_order_comments_puts_creator_first_and_flattens_replies():
    cs = locate.order_comments(APIFY_ITEMS, "@YogeshTanwarrr")
    assert [c.author for c in cs] == ["yogeshtanwarrr", "fan2", "fan3", "fan1"]
    assert cs[0].is_creator and cs[0].is_reply and cs[0].text == CREATOR_REPLY
    assert [c.n for c in cs] == [1, 2, 3, 4]
    assert len(locate.order_comments(APIFY_ITEMS + APIFY_ITEMS, "x")) == 4  # duplicates dropped


def test_canonical_instagram_url():
    for u in ["https://www.instagram.com/reel/Dev9UlqqqQ6/?avpt=cXo", "https://instagram.com/yogeshtanwarrr/reel/Dev9UlqqqQ6",
              "https://www.instagram.com/reels/Dev9UlqqqQ6/"]:
        assert locate.canonical_instagram_url(u) == "https://www.instagram.com/reel/Dev9UlqqqQ6/"
    assert locate.canonical_instagram_url("https://www.instagram.com/p/AbC_1/?igsh=1") == "https://www.instagram.com/p/AbC_1/"


def apify_transport(items, statuses=("RUNNING", "SUCCEEDED"), fail=None):
    """A fake Apify: start a run, report statuses in turn, then serve the dataset."""
    seen = {"calls": [], "body": None, "auth": None}
    left = list(statuses)

    def handler(req: httpx.Request):
        path = req.url.path
        seen["calls"].append(f"{req.method} {path}")
        seen["auth"] = req.headers.get("authorization")
        if fail:
            return httpx.Response(fail)
        if path.endswith("/runs"):
            seen["body"] = json.loads(req.content)
            return httpx.Response(201, json={"data": {"id": "run1", "defaultDatasetId": "ds1", "status": "READY"}})
        if path.endswith("/actor-runs/run1"):
            return httpx.Response(200, json={"data": {"status": left.pop(0) if len(left) > 1 else left[0]}})
        if path.endswith("/abort"):
            return httpx.Response(200, json={"data": {"status": "ABORTING"}})
        if path.endswith("/datasets/ds1/items"):
            return httpx.Response(200, json=items)
        return httpx.Response(404)

    return httpx.MockTransport(handler), seen


def test_fetch_comments_runs_apify_with_replies(monkeypatch):
    monkeypatch.setenv("APIFY_TOKEN", "apify_api_test")
    transport, seen = apify_transport(APIFY_ITEMS)
    with httpx.Client(transport=transport) as h:
        cs = locate.fetch_instagram_comments(REEL, "yogeshtanwarrr", h, limit=15, poll_s=0)
    assert seen["calls"][0] == "POST /v2/acts/apify~instagram-comment-scraper/runs"
    assert seen["auth"] == "Bearer apify_api_test"
    assert seen["body"] == {"directUrls": ["https://www.instagram.com/reel/Dev9UlqqqQ6/"], "resultsLimit": 15,
                            "includeNestedComments": True, "isNewestComments": False}
    assert "POST /v2/actor-runs/run1/abort" not in seen["calls"]
    assert cs[0].is_creator


def test_slow_comment_run_is_stopped_and_partial_results_used(monkeypatch):
    monkeypatch.setenv("APIFY_TOKEN", "apify_api_test")
    transport, seen = apify_transport(APIFY_ITEMS, statuses=("RUNNING",))
    with httpx.Client(transport=transport) as h:
        cs = locate.fetch_instagram_comments(REEL, "yogeshtanwarrr", h, wait_s=0, poll_s=0)
    assert "POST /v2/actor-runs/run1/abort" in seen["calls"]
    assert cs and cs[0].is_creator


def test_comment_reader_errors_are_plain(monkeypatch):
    monkeypatch.setenv("APIFY_TOKEN", "apify_api_test")
    for status, words in [(401, "key isn't valid"), (402, "out of credit"), (500, r"error \(500\)")]:
        transport, _ = apify_transport([], fail=status)
        with httpx.Client(transport=transport) as h:
            with pytest.raises(locate.LocateError, match=words):
                locate.fetch_instagram_comments(REEL, "x", h, poll_s=0)
    transport, _ = apify_transport([], statuses=("FAILED",))
    with httpx.Client(transport=transport) as h:
        with pytest.raises(locate.LocateError, match="couldn't open this post"):
            locate.fetch_instagram_comments(REEL, "x", h, poll_s=0)


# Real shape (2026-12): with includeNestedComments, replies come as their own rows with parentCommentUrl,
# and the creator pastes the same answer to many people with their @name in front.
FLAT_REPLY_ITEMS = [
    {"id": "t1", "text": "Loc", "ownerUsername": "fan_a", "repliesCount": 1},
    {"id": "r1", "text": "@fan_a - Balaji chole Kulche No. 2734, 16th Cross Rd, HSR Layout, Bengaluru 560102",
     "ownerUsername": "yogeshtanwarrr", "parentCommentUrl": "https://www.instagram.com/p/x/c/t1/"},
    {"id": "t2", "text": "Location", "ownerUsername": "fan_b", "repliesCount": 1},
    {"id": "r2", "text": "@fan_b - Balaji chole Kulche No. 2734, 16th Cross Rd, HSR Layout, Bengaluru 560102",
     "ownerUsername": "yogeshtanwarrr", "parentCommentUrl": "https://www.instagram.com/p/x/c/t2/"},
]


def test_flat_replies_are_replies_and_repeated_answers_kept_once():
    cs = locate.order_comments(FLAT_REPLY_ITEMS, "yogeshtanwarrr")
    assert [(c.author, c.is_reply) for c in cs] == [("yogeshtanwarrr", True), ("fan_a", False), ("fan_b", False)]
    assert cs[0].text == "Balaji chole Kulche No. 2734, 16th Cross Rd, HSR Layout, Bengaluru 560102"
    assert locate.clean_text("@a @b: hi there") == "hi there" and locate.clean_text("@only") == "@only"


def test_comments_find_the_place_and_quote_the_creator(client, monkeypatch):
    monkeypatch.setenv("APIFY_TOKEN", "apify_api_test")
    hidden_reel(monkeypatch)
    monkeypatch.setattr(locate, "fetch_instagram_comments",
                        lambda url, creator, http, **k: locate.order_comments(APIFY_ITEMS, creator))
    monkeypatch.setattr(extract, "ask_claude", lambda system, content, fmt, **k: (comment_reading(1), None))
    monkeypatch.setattr(places, "find", lambda name, *a, **k: fake_match(name))
    h = auth(client)
    sid = client.post("/api/links", json={"url": REEL}, headers=h).json()["id"]
    s = client.get(f"/api/links/{sid}", headers=h).json()
    assert s["status"] == "done", s
    p = s["places"][0]
    assert p["name"] == "Sharma Ji Chole Kulche"
    ev = p["evidence"]
    assert ev["via"] == "comment" and ev["author"] == "yogeshtanwarrr" and ev["is_creator"] is True
    assert ev["quote"] == CREATOR_REPLY  # the real comment, word for word
    assert "approximate" not in ev
    assert [c["step"] for c in s["checked"]] == ["caption", "comments"] and s["checked"][1]["count"] == 4
    # the place page shows the same evidence
    detail = client.get(f"/api/places/{p['id']}", headers=h).json()
    assert detail["sources"][0]["evidence"]["quote"] == CREATOR_REPLY


def test_stall_not_on_map_is_pinned_at_the_comment_address(client, monkeypatch):
    monkeypatch.setenv("APIFY_TOKEN", "apify_api_test")
    hidden_reel(monkeypatch)
    monkeypatch.setattr(locate, "fetch_instagram_comments",
                        lambda url, creator, http, **k: locate.order_comments(APIFY_ITEMS, creator))
    monkeypatch.setattr(extract, "ask_claude", lambda system, content, fmt, **k: (comment_reading(1), None))
    monkeypatch.setattr(places, "find", lambda *a, **k: None)  # the stall itself isn't on the map
    asked = []
    monkeypatch.setattr(places, "search", lambda q, near=None, limit=1: asked.append(q) or [
        places.Match(name="80 Feet Road", lat=12.93, lng=77.63, city="Bengaluru", country="India",
                     phone="+91 000", provider="osm", provider_id="way/1")])
    h = auth(client)
    sid = client.post("/api/links", json={"url": REEL}, headers=h).json()["id"]
    s = client.get(f"/api/links/{sid}", headers=h).json()
    p = s["places"][0]
    assert s["status"] == "done" and p["name"] == "Sharma Ji Chole Kulche"
    assert p["evidence"]["approximate"] is True and p["lat"] == 12.93
    assert p["phone"] in ("", None)  # the road's listing data isn't the stall's
    assert asked == ["80 Feet Road, Koramangala 4th Block, Bengaluru, India"]


def test_made_up_comment_number_is_ignored_and_message_says_what_was_checked(client, monkeypatch):
    monkeypatch.setenv("APIFY_TOKEN", "apify_api_test")
    hidden_reel(monkeypatch)
    monkeypatch.setattr(locate, "fetch_instagram_comments",
                        lambda url, creator, http, **k: locate.order_comments(APIFY_ITEMS, creator))
    monkeypatch.setattr(extract, "ask_claude", lambda system, content, fmt, **k: (comment_reading(99), None))
    h = auth(client)
    sid = client.post("/api/links", json={"url": REEL}, headers=h).json()["id"]
    s = client.get(f"/api/links/{sid}", headers=h).json()
    assert s["status"] == "failed"
    assert s["error"].startswith("We checked the caption and 4 comments, but couldn't tell"), s["error"]
    assert s["caption"] == HIDDEN_CAPTION and s["author"] == "yogeshtanwarrr"


def test_web_search_is_the_last_resort(client, monkeypatch):
    monkeypatch.setenv("APIFY_TOKEN", "apify_api_test")
    monkeypatch.setenv("ANTHROPIC_API_KEY", "test")  # lets the web step run; Claude itself is faked below
    hidden_reel(monkeypatch)
    monkeypatch.setattr(locate, "fetch_instagram_comments", lambda *a, **k: [])
    monkeypatch.setattr(locate, "find_on_web", lambda kind, url, content, http: locate.WebFind(
        found=True, name="Sharma Ji Chole Kulche", type="food", address="Koramangala 4th Block", city="Bengaluru",
        country="India", confidence="high", evidence="The creator's YouTube video of the same visit names it",
        evidence_url="https://youtube.com/watch?v=1"))
    monkeypatch.setattr(places, "find", lambda name, *a, **k: fake_match(name))
    h = auth(client)
    sid = client.post("/api/links", json={"url": REEL}, headers=h).json()["id"]
    s = client.get(f"/api/links/{sid}", headers=h).json()
    assert s["status"] == "done", s
    ev = s["places"][0]["evidence"]
    assert ev["via"] == "web" and ev["url"] == "https://youtube.com/watch?v=1" and "YouTube" in ev["note"]
    assert [c["step"] for c in s["checked"]] == ["caption", "comments", "web"]


def test_not_found_message_names_every_place_we_looked():
    r = extract.Extraction(summary="", places=[])
    msg = main._not_found_message
    assert msg(r, [{"step": "caption"}, {"step": "comments", "count": 40}, {"step": "web"}], True).startswith(
        "We checked the caption, 40 comments and the web, but")
    assert msg(r, [{"step": "caption"}, {"step": "web"}], True).startswith(
        "The creator keeps the place for the comments. We checked the caption and the web, but")
    assert "couldn't read them (The comment reader is out of credit)" in msg(
        r, [{"step": "caption"}, {"step": "comments", "error": "The comment reader is out of credit."}, {"step": "web"}], True)


def test_unrelated_posts_never_trigger_paid_steps(client, monkeypatch):
    monkeypatch.setenv("APIFY_TOKEN", "apify_api_test")
    monkeypatch.setenv("ANTHROPIC_API_KEY", "test")
    monkeypatch.setattr(extract, "read_link", lambda url, kind, http: extract.Content(caption="Monday mood \U0001F634"))
    monkeypatch.setattr(extract, "extract_places", lambda text: extract.Extraction(summary="A meme", places=[]))
    calls = []
    monkeypatch.setattr(locate, "fetch_instagram_comments", lambda *a, **k: calls.append("comments") or [])
    monkeypatch.setattr(locate, "find_on_web", lambda *a, **k: calls.append("web"))
    h = auth(client)
    sid = client.post("/api/links", json={"url": "https://www.instagram.com/reel/meme1/"}, headers=h).json()["id"]
    s = client.get(f"/api/links/{sid}", headers=h).json()
    assert s["status"] == "failed" and calls == []
    assert s["error"].startswith("No places found")


def test_old_database_gets_new_columns(tmp_path, monkeypatch):
    import sqlite3
    path = tmp_path / "old.db"
    con = sqlite3.connect(path)
    con.executescript(db.SCHEMA)  # the original tables, without the columns added later
    con.commit()
    con.close()
    monkeypatch.setattr(db, "DB_PATH", str(path))
    db.init()
    db.init()  # running twice is safe
    con = sqlite3.connect(path)
    assert "stage" in {r[1] for r in con.execute("PRAGMA table_info(sources)")}
    assert "evidence" in {r[1] for r in con.execute("PRAGMA table_info(place_sources)")}


BALAJI = ("No. 2734, Ground Floor, 16th Cross Rd, opposite nift college, PWD Quarters, 1st Sector, HSR Layout, "
          "Bengaluru, Karnataka 560102")


def test_address_candidates_go_landmark_street_area():
    qs = [q for q, _ in places.address_candidates(BALAJI, "Bengaluru")]
    assert qs == ["nift college, HSR Layout, Bengaluru", "nift, HSR Layout, Bengaluru",
                  "16th Cross Road, HSR Layout, Bengaluru", "HSR Layout, Bengaluru"]


def test_pin_address_skips_lookalike_results(monkeypatch):
    # What OpenStreetMap really answered (2026-12): the whole address and "nift college" find nothing,
    # "nift" finds NIFT; a fuzzy "1st Cross Road" must never stand in for "1st Sector".
    answers = {"nift, HSR Layout, Bengaluru": places.Match(name="NIFT", lat=12.91221, lng=77.65178),
               "16th Cross Road, HSR Layout, Bengaluru": places.Match(name="16th Cross Road", lat=12.913, lng=77.634),
               "HSR Layout, Bengaluru": places.Match(name="1st Cross Road", lat=12.92, lng=77.65)}
    asked = []
    monkeypatch.setattr(places, "search", lambda q, near=None, limit=1: asked.append(q) or (
        [answers[q]] if q in answers else []))
    m, label = places.pin_address(BALAJI, "Bengaluru", "India")
    assert (m.name, label) == ("NIFT", "NIFT, HSR Layout")
    assert asked[0].startswith("No. 2734") and len(asked) == 3
    answers.pop("nift, HSR Layout, Bengaluru")
    answers.pop("16th Cross Road, HSR Layout, Bengaluru")
    assert places.pin_address(BALAJI, "Bengaluru", "India") is None  # the area hit is a lookalike: rejected


# ---------------------------------------------------------------- repeat shares, near-duplicates, spend limits
def test_normalize_url_drops_share_tracking_only():
    n = extract.normalize_url
    assert n("https://www.instagram.com/reel/Dev9UlqqqQ6/?igsh=MTFr") == "https://www.instagram.com/reel/Dev9UlqqqQ6/"
    assert n("https://youtu.be/abc123?si=XyZ&t=42") == "https://www.youtube.com/watch?v=abc123&t=42"
    assert n("https://www.youtube.com/watch?v=abc123&feature=share") == "https://www.youtube.com/watch?v=abc123"
    # however the YouTube app or a browser shares it, one video is one link
    assert n("https://m.youtube.com/watch?si=Q&v=abc123") == "https://www.youtube.com/watch?v=abc123"
    assert n("https://youtube.com/shorts/Sh0rt9?si=AbC") == "https://www.youtube.com/shorts/Sh0rt9"
    assert n("https://www.youtube.com/shorts/Sh0rt9/") == "https://www.youtube.com/shorts/Sh0rt9"
    assert n("https://www.youtube.com/live/L1ve99?si=x") == "https://www.youtube.com/watch?v=L1ve99"
    assert n("https://www.youtube.com/@somechannel?si=x") == "https://www.youtube.com/@somechannel"
    assert n("https://blog.example/best-cafes?utm_source=ig&utm_medium=social&page=2#top") == \
        "https://blog.example/best-cafes?page=2"
    assert n("https://blog.example/?s=dosa") == "https://blog.example/?s=dosa"  # a site's own search stays


def test_same_reel_shared_again_returns_the_first_save(client, monkeypatch):
    monkeypatch.setattr(extract, "read_link", lambda url, kind, http: extract.Content(caption="Go to Toit"))
    reads = []
    monkeypatch.setattr(extract, "extract_places", lambda text: reads.append(text) or extract.Extraction(
        summary="", places=[extract.ExtractedPlace(name="Toit", type="bar", city="Bengaluru", country="India",
                                                   address_hint="", why="", recommended=[], price_hint="")]))
    monkeypatch.setattr(places, "find", lambda name, *a, **k: fake_match(name))
    h = auth(client)
    first = client.post("/api/links", json={"url": "https://www.instagram.com/reel/Abc1/?igsh=one"}, headers=h).json()
    again = client.post("/api/links", json={"url": "Look! https://www.instagram.com/someone/reel/Abc1/?igsh=two"},
                        headers=h).json()
    assert again["id"] == first["id"] and again["already_saved"] is True
    assert len(reads) == 1  # read (and paid for) once
    assert len(client.get("/api/places", headers=h).json()) == 1


def test_link_still_being_read_is_not_read_twice(client):
    h = auth(client)
    uid = client.get("/api/me", headers=h).json()["id"]
    with db.session() as c:
        sid = c.execute("INSERT INTO sources (user_id, url, kind, status, created_at) VALUES (?,?,?,?,?)",
                        (uid, "https://www.instagram.com/reel/Slow1/", "instagram", "processing", db.now())).lastrowid
    r = client.post("/api/links", json={"url": "https://www.instagram.com/reel/Slow1/?igsh=x"}, headers=h).json()
    assert r["id"] == sid and r["status"] == "processing" and r["already_saved"] is False


def test_spelling_variants_of_one_place_are_kept_once(client, monkeypatch):
    h = auth(client)
    uid = client.get("/api/me", headers=h).json()["id"]
    with db.session() as c:
        a = main._upsert_place(c, uid, fake_match("Bala ji Chole Kulche", 12.9117, 77.6518, pid="x1"), "food", "", {})
        b = main._upsert_place(c, uid, fake_match("Balaji Chole-Kulche", 12.9118, 77.6519, pid="x2"), "food", "", {})
        far = main._upsert_place(c, uid, fake_match("Balaji Chole Kulche", 12.9200, 77.6518, pid="x3"), "food", "", {})
        other = main._upsert_place(c, uid, fake_match("Balaji Dosa Corner", 12.9117, 77.6518, pid="x4"), "food", "", {})
    assert a == b and far != a and other != a


def test_deep_search_daily_limit(client, monkeypatch):
    monkeypatch.setenv("APIFY_TOKEN", "apify_api_test")
    monkeypatch.setattr(main, "DIG_DAILY", 1)
    hidden_reel(monkeypatch)
    calls = []
    monkeypatch.setattr(locate, "fetch_instagram_comments", lambda *a, **k: calls.append("comments") or [])
    h = auth(client)
    s1 = client.post("/api/links", json={"url": "https://www.instagram.com/reel/Hid1/"}, headers=h).json()
    s2 = client.post("/api/links", json={"url": "https://www.instagram.com/reel/Hid2/"}, headers=h).json()
    s2 = client.get(f"/api/links/{s2['id']}", headers=h).json()
    assert calls == ["comments"]  # only the first post paid for a lookup
    assert s2["status"] == "failed" and "limited to 1 posts a day" in s2["error"]
    # someone else still has their own allowance
    h2 = auth(client, "Ben")
    client.post("/api/links", json={"url": "https://www.instagram.com/reel/Hid3/"}, headers=h2)
    assert calls == ["comments", "comments"]


def test_daily_link_limit(client, monkeypatch):
    monkeypatch.setattr(main, "LINKS_DAILY", 2)
    monkeypatch.setattr(extract, "read_link", lambda url, kind, http: extract.Content(caption="meme"))
    monkeypatch.setattr(extract, "extract_places", lambda text: extract.Extraction(summary="", places=[]))
    h = auth(client)
    for i in range(2):
        assert client.post("/api/links", json={"url": f"https://example.com/{i}"}, headers=h).status_code == 202
    r = client.post("/api/links", json={"url": "https://example.com/9"}, headers=h)
    assert r.status_code == 429 and "2 links" in r.json()["detail"]


def test_deep_search_limit_for_everyone_together(client, monkeypatch):
    monkeypatch.setenv("APIFY_TOKEN", "apify_api_test")
    with db.session() as c:  # other tests share this database: allow exactly one more lookup in total
        used = c.execute("SELECT COUNT(*) FROM sources WHERE dug_at > ?", (db.now() - main.DAY,)).fetchone()[0]
    monkeypatch.setattr(main, "DIG_DAILY_ALL", used + 1)
    hidden_reel(monkeypatch)
    calls = []
    monkeypatch.setattr(locate, "fetch_instagram_comments", lambda *a, **k: calls.append("comments") or [])
    client.post("/api/links", json={"url": "https://www.instagram.com/reel/All1/"}, headers=auth(client, "Cy"))
    h = auth(client, "Di")
    sid = client.post("/api/links", json={"url": "https://www.instagram.com/reel/All2/"}, headers=h).json()["id"]
    assert calls == ["comments"]
    assert client.get(f"/api/links/{sid}", headers=h).json()["status"] == "failed"


def test_place_search_prefers_where_the_person_is_looking(monkeypatch):
    monkeypatch.setattr(places, "GOOGLE_KEY", "")
    calls = []

    def osm(i, name, lat, lng):
        return {"name": name, "lat": str(lat), "lon": str(lng), "osm_type": "node", "osm_id": i,
                "display_name": name, "address": {"city": "x", "country": "y"}}

    def fake(path, params):
        calls.append(params)
        if params.get("bounded"):
            return [osm(1, "Balaji Chole Kulche", 12.91, 77.64)]
        return [osm(2, "Kulché", 20.6, -88.0), osm(1, "Balaji Chole Kulche", 12.91, 77.64),
                osm(3, "Chole Kulche", 28.6, 77.2)]

    monkeypatch.setattr(places, "_nominatim", fake)
    hits = places.search("kulche", (12.91, 77.64), 3)
    # nearby first, then the rest by distance (Delhi before Mexico), no duplicate
    assert [h.name for h in hits] == ["Balaji Chole Kulche", "Chole Kulche", "Kulché"]
    assert calls[0]["bounded"] == 1 and "bounded" not in calls[1]
    calls.clear()
    places.search("kulche", None, 3)
    assert len(calls) == 1 and "viewbox" not in calls[0]  # no location: one plain search


def test_privacy_page_is_public_and_names_the_delete_path(client):
    r = client.get("/privacy")
    assert r.status_code == 200 and "text/html" in r.headers["content-type"]
    assert "Delete account" in r.text and "—" not in r.text


def test_responses_carry_security_headers(client):
    r = client.get("/privacy")
    assert r.headers["x-content-type-options"] == "nosniff"
    assert r.headers["x-frame-options"] == "DENY"
    assert r.headers["referrer-policy"] == "strict-origin-when-cross-origin"


def test_config_gives_the_map_tiles(client, monkeypatch):
    for k in ("SPOTLIST_TILES_URL", "SPOTLIST_TILES_URL_DARK", "SPOTLIST_TILES_ATTRIBUTION", "GOOGLE_MAPS_TILES_KEY"):
        monkeypatch.delenv(k, raising=False)
    # nothing set: OpenStreetMap's own tiles, for the app to recolour; no sign-in needed
    m = client.get("/api/config").json()["map"]
    assert m["url"] == m["url_dark"] == "https://tile.openstreetmap.org/{z}/{x}/{y}.png"
    assert m["attribution"] == "© OpenStreetMap contributors"
    assert m["styled"] is False and m["styled_dark"] is False

    # a styled provider, light only: dark mode darkens the light style
    monkeypatch.setenv("SPOTLIST_TILES_URL", "https://tiles.example.com/light/{z}/{x}/{y}{r}.png?key=k")
    monkeypatch.setenv("SPOTLIST_TILES_ATTRIBUTION", "© Example © OpenStreetMap contributors")
    m = client.get("/api/config").json()["map"]
    assert m["url"] == m["url_dark"] == "https://tiles.example.com/light/{z}/{x}/{y}{r}.png?key=k"
    assert m["attribution"] == "© Example © OpenStreetMap contributors"
    assert m["styled"] is True and m["styled_dark"] is False

    monkeypatch.setenv("SPOTLIST_TILES_URL_DARK", "https://tiles.example.com/dark/{z}/{x}/{y}.png")
    m = client.get("/api/config").json()["map"]
    assert m["url_dark"] == "https://tiles.example.com/dark/{z}/{x}/{y}.png" and m["styled_dark"] is True

    # not https, or not a tile template: ignored, back to OpenStreetMap
    for bad in ("http://tiles.example.com/{z}/{x}/{y}.png", "https://tiles.example.com/map.png", "javascript:x"):
        monkeypatch.setenv("SPOTLIST_TILES_URL", bad)
        assert client.get("/api/config").json()["map"]["url"] == "https://tile.openstreetmap.org/{z}/{x}/{y}.png"


def test_map_provider_types_become_spotlist_kinds():
    from app.main import _kind_from_provider as k
    assert k("garden") == "nature"            # OpenStreetMap: leisure=garden (Lalbagh)
    assert k("park") == "nature"
    assert k("indian_restaurant") == "restaurant"
    assert k("coffee_shop") == "cafe"
    assert k("ice_cream_shop") == "food"
    assert k("cocktail_bar") == "bar"
    assert k("tower") == "attraction"         # OpenStreetMap: man_made=tower (the Eiffel Tower)
    assert k("car_park") == "other"
    assert k("") == "other"
