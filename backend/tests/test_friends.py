"""Friends: making friends, what each person lets friends see, friends' maps, the feed and copying a place."""
import os
import tempfile

os.environ.setdefault("SPOTLIST_DB", os.path.join(tempfile.mkdtemp(), "test.db"))
os.environ["SPOTLIST_IMPORT_WORKER"] = "0"

import pytest
from fastapi.testclient import TestClient

from app import db, main


@pytest.fixture(autouse=True)
def no_real_services(monkeypatch):
    for k in ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "APIFY_TOKEN"):
        monkeypatch.delenv(k, raising=False)


@pytest.fixture()
def client():
    return TestClient(main.app)


def person(client, name, username=None):
    r = client.post("/api/auth/register", json={"display_name": name})
    h = {"Authorization": f"Bearer {r.json()['token']}"}
    if username:
        assert client.patch("/api/me", json={"username": username}, headers=h).status_code == 200
    return h, r.json()["id"]


def save(client, h, name, lat=12.97, lng=77.59, city="Bengaluru", provider="", provider_id="", ptype="restaurant"):
    r = client.post("/api/places", json={"name": name, "lat": lat, "lng": lng, "city": city, "country": "India",
                                          "provider": provider, "provider_id": provider_id, "primary_type": ptype},
                    headers=h)
    assert r.status_code == 201, r.text
    return r.json()["id"]


def code_of(client, h):
    return client.get("/api/friends", headers=h).json()["code"]


def befriend(client, a, b):
    r = client.post(f"/api/friends/code/{code_of(client, b)}", headers=a)
    assert r.status_code == 200, r.text
    return r.json()


def test_friend_link_makes_friends_both_ways(client):
    asha, asha_id = person(client, "Asha")
    ben, ben_id = person(client, "Ben")
    out = befriend(client, ben, asha)
    assert out["status"] == "friends" and out["person"]["display_name"] == "Asha" and not out["already"]
    assert [f["id"] for f in client.get("/api/friends", headers=asha).json()["friends"]] == [ben_id]
    assert [f["id"] for f in client.get("/api/friends", headers=ben).json()["friends"]] == [asha_id]
    assert befriend(client, ben, asha)["already"] is True
    # your own link, and a made-up one
    assert client.post(f"/api/friends/code/{code_of(client, asha)}", headers=asha).status_code == 409
    assert client.post("/api/friends/code/nope1234", headers=asha).status_code == 404
    # a fresh link retires the old one
    old = code_of(client, asha)
    new = client.post("/api/friends/code/reset", headers=asha).json()["code"]
    assert new != old and code_of(client, asha) == new
    carl, _ = person(client, "Carl")
    assert client.post(f"/api/friends/code/{old}", headers=carl).status_code == 404


def test_requests_by_username(client):
    asha, asha_id = person(client, "Asha", "asha_r")
    ben, ben_id = person(client, "Ben", "ben.k")
    r = client.post("/api/friends/request", json={"username": "@ASHA_R"}, headers=ben)
    assert r.json()["status"] == "sent"
    assert client.get("/api/friends", headers=asha).json()["incoming"][0]["id"] == ben_id
    assert client.get("/api/friends", headers=ben).json()["outgoing"][0]["id"] == asha_id
    # a request is not friendship yet: Asha's places stay hidden
    save(client, asha, "Toit")
    assert client.get(f"/api/friends/{asha_id}/places", headers=ben).status_code == 404
    # Ben can't accept his own request
    assert client.post(f"/api/friends/{asha_id}/accept", headers=ben).status_code == 409
    assert client.post(f"/api/friends/{ben_id}/accept", headers=asha).json()["status"] == "friends"
    assert client.get(f"/api/friends/{asha_id}/places", headers=ben).status_code == 200
    # unknown username, and yourself
    assert client.post("/api/friends/request", json={"username": "ghost"}, headers=ben).status_code == 404
    assert client.post("/api/friends/request", json={"username": "ben.k"}, headers=ben).status_code == 409


def test_crossing_requests_become_friends_and_decline_removes(client):
    asha, asha_id = person(client, "Asha", "asha2")
    ben, ben_id = person(client, "Ben", "ben2")
    assert client.post("/api/friends/request", json={"username": "ben2"}, headers=asha).json()["status"] == "sent"
    assert client.post("/api/friends/request", json={"username": "asha2"}, headers=ben).json()["status"] == "friends"
    assert client.delete(f"/api/friends/{asha_id}", headers=ben).status_code == 204
    assert client.get("/api/friends", headers=asha).json()["friends"] == []
    assert client.post(f"/api/friends/{asha_id}/accept", headers=ben).status_code == 404


def test_what_friends_see_follows_share_mode(client):
    asha, asha_id = person(client, "Asha")
    ben, _ = person(client, "Ben")
    stranger, _ = person(client, "Stranger")
    befriend(client, ben, asha)
    toit = save(client, asha, "Toit")
    park = save(client, asha, "Cubbon Park", ptype="park")
    client.patch(f"/api/places/{toit}", json={"note": "the guy at the bar owes me"}, headers=asha)
    col = client.post("/api/collections", json={"title": "Beer", "emoji": "🍺"}, headers=asha).json()
    client.post(f"/api/collections/{col['id']}/items", json={"place_ids": [toit]}, headers=asha)

    seen = client.get(f"/api/friends/{asha_id}/places", headers=ben).json()
    assert {p["name"] for p in seen["places"]} == {"Toit", "Cubbon Park"}
    assert all(p["note"] == "" for p in seen["places"])          # notes never travel
    assert seen["lists"][0]["title"] == "Beer" and seen["lists"][0]["place_ids"] == [toit]
    assert seen["person"]["places"] == 2
    sheet = client.get(f"/api/places/{toit}", headers=ben).json()
    assert sheet["mine"] is False and sheet["note"] == "" and sheet["owner"]["display_name"] == "Asha"
    # strangers see nothing
    assert client.get(f"/api/places/{toit}", headers=stranger).status_code == 404
    assert client.get(f"/api/friends/{asha_id}/places", headers=stranger).status_code == 404

    # only lists: the park (in no list) disappears; hiding the list hides the rest
    client.patch("/api/me", json={"share_mode": "lists"}, headers=asha)
    assert client.get("/api/me", headers=asha).json()["share_chosen"] is True
    assert [p["name"] for p in client.get(f"/api/friends/{asha_id}/places", headers=ben).json()["places"]] == ["Toit"]
    assert client.get(f"/api/places/{park}", headers=ben).status_code == 404
    client.patch(f"/api/collections/{col['id']}", json={"friends_visible": False}, headers=asha)
    assert client.get(f"/api/friends/{asha_id}/places", headers=ben).json()["places"] == []
    client.patch(f"/api/collections/{col['id']}", json={"friends_visible": True}, headers=asha)

    # nothing at all
    client.patch("/api/me", json={"share_mode": "none"}, headers=asha)
    assert client.get(f"/api/friends/{asha_id}/places", headers=ben).json()["places"] == []
    assert client.get(f"/api/places/{toit}", headers=ben).status_code == 404
    assert client.get("/api/feed", headers=ben).json() == []
    # a bad value is refused
    assert client.patch("/api/me", json={"share_mode": "everyone"}, headers=asha).status_code == 422


def test_friends_who_saved_the_same_place(client):
    asha, asha_id = person(client, "Asha")
    ben, ben_id = person(client, "Ben")
    carl, carl_id = person(client, "Carl")
    befriend(client, ben, asha)
    befriend(client, ben, carl)
    mine = save(client, ben, "Toit Brewpub", lat=12.9794, lng=77.6406)
    a = save(client, asha, "Toit  brewpub!", lat=12.9799, lng=77.6409)   # same name, ~60 m away
    save(client, carl, "Toit Brewpub", lat=12.99, lng=77.70)              # same name, kilometres away: different
    client.patch(f"/api/places/{a}", json={"visited": True}, headers=asha)
    got = client.get(f"/api/places/{mine}", headers=ben).json()["friends"]
    assert [(f["id"], f["visited"], f["place_id"]) for f in got] == [(asha_id, True, a)]
    # the same cafe pinned by two sources ~210 m apart still counts, both ways
    bc = save(client, ben, "Brahmin's Coffee Bar", lat=12.9539396, lng=77.5688104, provider="osm", provider_id="node/1617398428")
    abc = save(client, asha, "Brahmins Coffee Bar", lat=12.9536, lng=77.5669)
    assert [f["id"] for f in client.get(f"/api/places/{bc}", headers=ben).json()["friends"]] == [asha_id]
    assert client.get(f"/api/places/{abc}", headers=ben).json()["my_copy"] == bc
    listed = {p["name"]: p["also_mine"] for p in client.get(f"/api/friends/{asha_id}/places", headers=ben).json()["places"]}
    assert listed["Brahmins Coffee Bar"] is True
    # provider ids decide when both have them
    p1 = save(client, ben, "Blue Tokai", provider="google", provider_id="ChIJ1")
    save(client, carl, "Blue Tokai Coffee Roasters", lat=12.95, provider="google", provider_id="ChIJ1")
    assert [f["id"] for f in client.get(f"/api/places/{p1}", headers=ben).json()["friends"]] == [carl_id]
    # Asha looking at her own place sees nobody: Ben's Toit is hidden from her? No: they are friends, Ben shares all
    assert [f["id"] for f in client.get(f"/api/places/{a}", headers=asha).json()["friends"]] == [ben_id]
    # a friend's place tells you if you already have it
    assert client.get(f"/api/places/{a}", headers=ben).json()["my_copy"] == mine


def test_copy_a_friends_place(client):
    asha, asha_id = person(client, "Asha")
    ben, _ = person(client, "Ben")
    befriend(client, ben, asha)
    toit = save(client, asha, "Toit")
    client.patch(f"/api/places/{toit}", json={"note": "private", "liked": True}, headers=asha)
    r = client.post(f"/api/places/{toit}/copy", headers=ben)
    assert r.status_code == 201
    copy = r.json()
    assert copy["id"] != toit and copy["name"] == "Toit" and not copy["note"] and copy["liked"] is False
    assert client.get(f"/api/places/{copy['id']}", headers=ben).json()["mine"] is True
    # twice gives the same copy back
    assert client.post(f"/api/places/{toit}/copy", headers=ben).json()["id"] == copy["id"]
    assert [p["id"] for p in client.get("/api/places", headers=ben).json()] == [copy["id"]]
    # and Asha's map now shows Ben has it too
    listed = client.get(f"/api/friends/{asha_id}/places", headers=ben).json()["places"]
    assert listed[0]["also_mine"] is True
    stranger, _ = person(client, "Stranger")
    assert client.post(f"/api/places/{toit}/copy", headers=stranger).status_code == 404


def test_screenshots_stay_private(client):
    asha, asha_id = person(client, "Asha")
    ben, _ = person(client, "Ben")
    befriend(client, ben, asha)
    toit = save(client, asha, "Toit")
    with db.session() as c:
        cur = c.execute("INSERT INTO sources (user_id, url, kind, status, created_at) VALUES (?,?,?,?,?)",
                        (asha_id, "screenshot:abc", "screenshot", "done", db.now()))
        c.execute("INSERT INTO place_sources (place_id, source_id) VALUES (?,?)", (toit, cur.lastrowid))
        cur = c.execute("INSERT INTO sources (user_id, url, kind, status, created_at) VALUES (?,?,?,?,?)",
                        (asha_id, "https://www.instagram.com/reel/X/", "instagram", "done", db.now()))
        c.execute("INSERT INTO place_sources (place_id, source_id) VALUES (?,?)", (toit, cur.lastrowid))
    assert {s["kind"] for s in client.get(f"/api/places/{toit}", headers=asha).json()["sources"]} == {"screenshot", "instagram"}
    assert [s["kind"] for s in client.get(f"/api/places/{toit}", headers=ben).json()["sources"]] == ["instagram"]
    copy = client.post(f"/api/places/{toit}/copy", headers=ben).json()
    assert [s["kind"] for s in client.get(f"/api/places/{copy['id']}", headers=ben).json()["sources"]] == ["instagram"]


def test_feed_groups_a_burst_of_saves(client):
    asha, asha_id = person(client, "Asha")
    ben, _ = person(client, "Ben")
    befriend(client, ben, asha)
    for n in ("A", "B", "C"):
        save(client, asha, f"Goa spot {n}", lat=15.5, lng=73.8, city="Goa")
    x = save(client, asha, "Toit")
    client.patch(f"/api/places/{x}", json={"visited": True}, headers=asha)
    feed = client.get("/api/feed", headers=ben).json()
    kinds = [(g["kind"], g["city"], g["count"]) for g in feed]
    assert ("saved", "Goa", 3) in kinds and ("visited", "Bengaluru", 1) in kinds
    assert ("saved", "Bengaluru", 1) not in kinds        # a place they went to shows once, as the visit
    assert feed[0]["kind"] == "visited"                 # newest first
    assert all(g["friend"]["display_name"] == "Asha" for g in feed)
    # un-marking clears the visit
    client.patch(f"/api/places/{x}", json={"visited": False}, headers=asha)
    after = [(g["kind"], g["city"], g["count"]) for g in client.get("/api/feed", headers=ben).json()]
    assert all(k == "saved" for k, _, _ in after) and ("saved", "Bengaluru", 1) in after
    # your own saves aren't in your feed
    assert client.get("/api/feed", headers=asha).json() == []


def test_feed_says_which_places_you_saved_too(client):
    asha, _ = person(client, "Asha")
    ben, _ = person(client, "Ben")
    befriend(client, ben, asha)
    save(client, asha, "Fort Kochi Cafe", lat=9.965, lng=76.242, city="Kochi")
    save(client, asha, "Kashi Art Cafe", lat=9.966, lng=76.243, city="Kochi", provider="google", provider_id="g-kashi")
    save(client, asha, "Seagull", lat=9.967, lng=76.241, city="Kochi")
    # Ben has the first by name (a pin 100 m off), the second by its provider id under another spelling
    save(client, ben, "Fort Kochi Café", lat=9.9659, lng=76.2421, city="Kochi")
    save(client, ben, "Kashi Art Gallery and Cafe", lat=9.966, lng=76.243, city="Kochi",
         provider="google", provider_id="g-kashi")
    # a namesake in another city is not the same place
    save(client, ben, "Seagull", lat=12.97, lng=77.59, city="Bengaluru")
    g = next(g for g in client.get("/api/feed", headers=ben).json() if g["city"] == "Kochi")
    assert {p["name"]: p["also_mine"] for p in g["places"]} == {
        "Fort Kochi Cafe": True, "Kashi Art Cafe": True, "Seagull": False}
    assert g["yours_too"] == 2
    # saving it from the feed turns the mark on
    seagull = next(p["id"] for p in g["places"] if p["name"] == "Seagull")
    assert client.post(f"/api/places/{seagull}/copy", headers=ben).status_code == 201
    g = next(g for g in client.get("/api/feed", headers=ben).json() if g["city"] == "Kochi")
    assert all(p["also_mine"] for p in g["places"]) and g["yours_too"] == 3
    # the friend page agrees
    mine = {p["name"]: p["also_mine"] for p in client.get(f"/api/friends/{g['friend']['id']}/places", headers=ben).json()["places"]}
    assert mine == {"Fort Kochi Cafe": True, "Kashi Art Cafe": True, "Seagull": True}


def test_shared_list_hides_other_members_notes(client):
    asha, _ = person(client, "Asha")
    ben, _ = person(client, "Ben")
    toit = save(client, asha, "Toit")
    client.patch(f"/api/places/{toit}", json={"note": "secret"}, headers=asha)
    col = client.post("/api/collections", json={"title": "Beer"}, headers=asha).json()
    client.post(f"/api/collections/{col['id']}/items", json={"place_ids": [toit]}, headers=asha)
    code = client.get(f"/api/collections/{col['id']}", headers=asha).json()["invite_code"]
    client.post(f"/api/collections/join/{code}", headers=ben)
    assert client.get(f"/api/collections/{col['id']}", headers=ben).json()["items"][0]["note"] == ""
    assert client.get(f"/api/collections/{col['id']}", headers=asha).json()["items"][0]["note"] == "secret"


def test_add_me_page_and_card(client):
    asha, _ = person(client, "Asha <script>")
    save(client, asha, "Toit")
    save(client, asha, "Cubbon Park", ptype="park")
    code = code_of(client, asha)
    r = client.get(f"/f/{code}")
    assert r.status_code == 200
    assert f"spotlist://friend/{code}" in r.text and 'og:image' in r.text and f"/f/{code}/card.jpg?v=" in r.text
    assert "<script>'s" not in r.text and "&lt;script&gt;" in r.text
    assert "Toit" not in r.text                      # the page never lists the places
    img = client.get(f"/f/{code}/card.jpg")
    assert img.status_code == 200 and img.headers["content-type"] == "image/jpeg" and img.content[:2] == b"\xff\xd8"
    assert client.get("/f/zzzzzzzz").status_code == 404
    assert client.get("/f/zzzzzzzz/card.jpg").status_code == 404


def test_deleting_an_account_removes_everything_but_keeps_shared_lists_whole(client):
    asha, asha_id = person(client, "Asha Rao", "asha")
    ben, ben_id = person(client, "Ben Kapoor", "ben")
    befriend(client, asha, ben)
    mine = save(client, asha, "Toit")
    hers = save(client, asha, "Vidyarthi Bhavan")
    save(client, ben, "Brahmins Coffee Bar")
    col = client.post("/api/collections", json={"title": "Weekend", "emoji": "🍜"}, headers=asha).json()
    assert client.post(f"/api/collections/{col['id']}/items", json={"place_ids": [mine]}, headers=asha).status_code == 200
    assert client.post(f"/api/collections/join/{col['invite_code']}", headers=ben).status_code == 200
    # Ben adds one of Asha's places to her list, so the row is credited to him
    assert client.post(f"/api/collections/{col['id']}/items", json={"place_ids": [hers]}, headers=ben).json() == {"added": 1}

    assert client.delete("/api/me", headers=ben).status_code == 204
    assert client.get("/api/me", headers=ben).status_code == 401
    assert client.get("/api/friends", headers=asha).json()["friends"] == []
    kept = client.get(f"/api/collections/{col['id']}", headers=asha).json()
    assert sorted(p["id"] for p in kept["items"]) == sorted([mine, hers])
    assert [m["id"] for m in kept["members"]] == [asha_id]
    with db.session() as c:
        assert c.execute("SELECT COUNT(*) FROM places WHERE user_id = ?", (ben_id,)).fetchone()[0] == 0
        assert c.execute("SELECT added_by FROM collection_items WHERE place_id = ?", (hers,)).fetchone()[0] == asha_id


def test_friends_see_who_posted_a_save_but_not_a_screenshot(client):
    asha, asha_id = person(client, "Asha")
    ben, _ = person(client, "Ben")
    befriend(client, ben, asha)
    reel, shot = save(client, asha, "Toit"), save(client, asha, "Brahmin's")
    with db.session() as c:
        for pid, kind, author, url in ((reel, "instagram", "@blrfood", "https://www.instagram.com/reel/x/"),
                                       (shot, "screenshot", "Mum", "screenshot:abc")):
            sid = c.execute("INSERT INTO sources (user_id, url, kind, status, author, created_at) "
                            "VALUES (?, ?, ?, 'done', ?, ?)", (asha_id, url, kind, author, db.now())).lastrowid
            c.execute("INSERT INTO place_sources (place_id, source_id) VALUES (?, ?)", (pid, sid))
    col = client.post("/api/collections", json={"title": "Eats"}, headers=asha).json()
    client.post(f"/api/collections/{col['id']}/items", json={"place_ids": [reel, shot]}, headers=asha)
    client.post(f"/api/collections/join/{col['invite_code']}", headers=ben)

    def by_name(rows):
        return {p["name"]: (p["source_kind"], p["source_author"]) for p in rows}

    want_mine = {"Toit": ("instagram", "@blrfood"), "Brahmin's": ("screenshot", "Mum")}
    want_theirs = {"Toit": ("instagram", "@blrfood"), "Brahmin's": ("", "")}  # a screenshot can be of a chat
    assert by_name(client.get("/api/places", headers=asha).json()) == want_mine
    assert by_name(client.get(f"/api/friends/{asha_id}/places", headers=ben).json()["places"]) == want_theirs
    assert by_name(client.get(f"/api/collections/{col['id']}", headers=ben).json()["items"]) == want_theirs
    assert by_name(client.get(f"/api/collections/{col['id']}", headers=asha).json()["items"]) == want_mine
