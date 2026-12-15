"""Google Places (when its key is set): what is kept, what is fetched fresh, and pins renewed before 30 days."""
import json
import os
import tempfile
import time

os.environ.setdefault("SPOTLIST_DB", os.path.join(tempfile.mkdtemp(), "test.db"))
os.environ["SPOTLIST_IMPORT_WORKER"] = "0"

import httpx
import pytest
from fastapi.testclient import TestClient

from app import db, main, maptiles, places


@pytest.fixture(autouse=True)
def no_real_services(monkeypatch):
    for k in ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "APIFY_TOKEN"):
        monkeypatch.delenv(k, raising=False)


@pytest.fixture()
def client():
    return TestClient(main.app)


def person(client, name="Mira"):
    r = client.post("/api/auth/register", json={"display_name": name})
    return {"Authorization": f"Bearer {r.json()['token']}"}


def save(client, h, provider="google", pid="ChIJ_test_place_0001", name="Toit"):
    r = client.post("/api/places", json={"name": name, "lat": 12.979, "lng": 77.640, "provider": provider,
                                         "provider_id": pid, "primary_type": "bar"}, headers=h)
    assert r.status_code == 201
    return r.json()["id"]


def test_matching_asks_only_for_pro_fields():
    # Enterprise and Atmosphere fields cost more and may not be kept: matching never asks for them.
    for costly in ("rating", "userRatingCount", "priceLevel", "websiteUri", "nationalPhoneNumber",
                   "OpeningHours", "editorialSummary", "reviews", "photos"):
        assert costly not in places._G_FIELDS


def test_live_details_shape(monkeypatch):
    monkeypatch.setattr(places, "GOOGLE_KEY", "k")
    seen = {}

    def fake_get(url, headers, params, timeout):
        seen["url"], seen["mask"] = url, headers["X-Goog-FieldMask"]
        return httpx.Response(200, json={
            "rating": 4.5, "userRatingCount": 812, "priceLevel": "PRICE_LEVEL_MODERATE",
            "websiteUri": "https://toit.in", "nationalPhoneNumber": "080 1234 5678",
            "regularOpeningHours": {"weekdayDescriptions": ["Monday: 12:00 – 11:30 PM"]},
            "currentOpeningHours": {"openNow": False}}, request=httpx.Request("GET", url))

    monkeypatch.setattr(places.httpx, "get", fake_get)
    d = places.live_details("ChIJ_test_place_0001")
    assert seen["url"].endswith("/places/ChIJ_test_place_0001") and "rating" in seen["mask"]
    assert d == {"rating": 4.5, "rating_count": 812, "price_level": "PRICE_LEVEL_MODERATE",
                 "website": "https://toit.in", "phone": "080 1234 5678",
                 "opening_hours": ["Monday: 12:00 – 11:30 PM"], "open_now": False}
    # an id that isn't Google's shape is never sent
    assert places.live_details("../../etc") == {}


def test_live_is_empty_without_google(client, monkeypatch):
    monkeypatch.setattr(places, "GOOGLE_KEY", "")
    monkeypatch.setattr(places, "live_details", lambda pid: pytest.fail("no Google call without a key"))
    h = person(client)
    pid = save(client, h)
    assert client.get(f"/api/places/{pid}/live", headers=h).json() == {}


def test_live_for_google_place(client, monkeypatch):
    monkeypatch.setattr(places, "GOOGLE_KEY", "k")
    asked = []
    monkeypatch.setattr(places, "live_details", lambda pid: asked.append(pid) or {"rating": 4.4, "open_now": True})
    h = person(client)
    pid = save(client, h)
    assert client.get(f"/api/places/{pid}/live", headers=h).json() == {"rating": 4.4, "open_now": True}
    assert asked == ["ChIJ_test_place_0001"]
    # an OpenStreetMap place has nothing to ask Google about
    osm = save(client, h, provider="osm", pid="node/42", name="Cubbon Park")
    assert client.get(f"/api/places/{osm}/live", headers=h).json() == {}
    assert len(asked) == 1
    # someone else's place stays private
    assert client.get(f"/api/places/{pid}/live", headers=person(client, "Stranger")).status_code == 404


def test_live_survives_google_errors(client, monkeypatch):
    monkeypatch.setattr(places, "GOOGLE_KEY", "k")

    def down(pid):
        raise httpx.ConnectError("down")

    monkeypatch.setattr(places, "live_details", down)
    h = person(client)
    pid = save(client, h)
    r = client.get(f"/api/places/{pid}/live", headers=h)
    assert r.status_code == 200 and r.json() == {}


def test_live_has_a_daily_allowance(client, monkeypatch):
    monkeypatch.setattr(places, "GOOGLE_KEY", "k")
    monkeypatch.setitem(main.account.LIMITS, "live_user", (2, 86400.0))
    calls = []
    monkeypatch.setattr(places, "live_details", lambda pid: calls.append(pid) or {"rating": 4.0})
    h = person(client)
    pid = save(client, h)
    got = [client.get(f"/api/places/{pid}/live", headers=h).json() for _ in range(3)]
    assert got == [{"rating": 4.0}, {"rating": 4.0}, {}]
    assert len(calls) == 2


def test_pins_renewed_before_30_days(client, monkeypatch):
    monkeypatch.setattr(places, "GOOGLE_KEY", "k")
    h = person(client)
    old = save(client, h, pid="ChIJ_old_place_00001", name="Old Place")
    gone = save(client, h, pid="ChIJ_gone_place_0001", name="Gone Place")
    fresh = save(client, h, pid="ChIJ_new_place_00001", name="New Place")
    long_ago = db.now() - 26 * main.DAY
    with db.session() as c:
        c.execute("UPDATE places SET created_at = ? WHERE id IN (?, ?)", (long_ago, old, gone))

    asked = []

    def fake_refresh(pid):
        asked.append(pid)
        return None if pid == "ChIJ_gone_place_0001" else (12.5, 77.5, "New Road, Bengaluru")

    monkeypatch.setattr(places, "refresh_location", fake_refresh)
    assert main.refresh_google_places() == 2
    assert sorted(asked) == ["ChIJ_gone_place_0001", "ChIJ_old_place_00001"]
    with db.session() as c:
        rows = {r["id"]: r for r in c.execute("SELECT * FROM places WHERE id IN (?, ?, ?)", (old, gone, fresh))}
    assert (rows[old]["lat"], rows[old]["lng"], rows[old]["address"]) == (12.5, 77.5, "New Road, Bengaluru")
    assert rows[old]["provider_checked_at"] > long_ago
    assert rows[gone]["lat"] == 12.979 and rows[gone]["provider_checked_at"] > long_ago
    assert rows[fresh]["provider_checked_at"] is None
    # checked today: nothing is due until the next round
    asked.clear()
    assert main.refresh_google_places() == 0 and asked == []


def test_pins_not_renewed_without_google(monkeypatch):
    monkeypatch.setattr(places, "GOOGLE_KEY", "")
    monkeypatch.setattr(places, "refresh_location", lambda pid: pytest.fail("no Google call without a key"))
    assert main.refresh_google_places() == 0


# ---------- Google map tiles ----------

@pytest.fixture()
def google_tiles(monkeypatch):
    """Google's createSession, faked: counts the sessions made and remembers what was asked for."""
    for k in ("SPOTLIST_TILES_URL", "SPOTLIST_TILES_URL_DARK", "SPOTLIST_MAP_REGION"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setenv("GOOGLE_MAPS_TILES_KEY", "tiles-key-AAAAAA")
    monkeypatch.setattr(maptiles, "_failed", {})
    with db.session() as c:
        c.execute("DELETE FROM meta WHERE key LIKE 'map_session_%'")
    made = []

    def fake_post(url, params, timeout, json):
        made.append({"url": url, "key": params["key"], **json})
        return httpx.Response(200, json={"session": f"sess{len(made):06d}", "expiry": str(int(time.time()) + 14 * 86400),
                                         "tileWidth": 512, "tileHeight": 512, "imageFormat": "png"},
                              request=httpx.Request("POST", url))

    monkeypatch.setattr(maptiles.httpx, "post", fake_post)
    return made


def test_google_tiles_only_for_signed_in_people(client, google_tiles):
    # the key travels in the tile URLs: someone who isn't signed in gets OpenStreetMap
    m = client.get("/api/config").json()["map"]
    assert m["url"] == maptiles.OSM and "provider" not in m
    assert google_tiles == []
    m = client.get("/api/config", headers=person(client)).json()["map"]
    assert m["provider"] == "google" and m["styled"] is True and m["styled_dark"] is True
    assert m["url"] == "https://tile.googleapis.com/v1/2dtiles/{z}/{x}/{y}?session=sess000001&key=tiles-key-AAAAAA"
    assert m["url_dark"].endswith("session=sess000002&key=tiles-key-AAAAAA")
    assert m["viewport"] == "https://tile.googleapis.com/tile/v1/viewport?session=sess000001&key=tiles-key-AAAAAA"
    light, dark = google_tiles
    assert light["mapType"] == "roadmap" and light["region"] == "IN" and light["highDpi"] is True
    assert light["styles"] == maptiles.STYLES["light"] and dark["styles"] == maptiles.STYLES["dark"]


def test_google_sessions_are_kept_until_near_expiry(client, google_tiles, monkeypatch):
    h = person(client)
    first = client.get("/api/config", headers=h).json()["map"]["url"]
    assert client.get("/api/config", headers=h).json()["map"]["url"] == first
    assert len(google_tiles) == 2  # kept in the database, so a restart or a deploy reuses them
    # two days from expiry: renewed
    with db.session() as c:
        for theme in ("light", "dark"):
            row = c.execute("SELECT value FROM meta WHERE key = ?", (f"map_session_{theme}",)).fetchone()
            v = json.loads(row["value"]) | {"expiry": time.time() + 2 * 86400}
            c.execute("UPDATE meta SET value = ? WHERE key = ?", (json.dumps(v), f"map_session_{theme}"))
    assert "session=sess000003" in client.get("/api/config", headers=h).json()["map"]["url"]
    # a new key, or another region, gets sessions of its own
    monkeypatch.setenv("SPOTLIST_MAP_REGION", "gb")
    assert "session=sess000005" in client.get("/api/config", headers=h).json()["map"]["url"]
    assert google_tiles[-1]["region"] == "GB"


def test_google_tiles_fall_back_to_osm_when_google_fails(client, google_tiles, monkeypatch):
    calls = []

    def refused(url, params, timeout, json):
        calls.append(1)
        return httpx.Response(403, json={"error": {"message": "API not enabled"}}, request=httpx.Request("POST", url))

    monkeypatch.setattr(maptiles.httpx, "post", refused)
    h = person(client)
    assert client.get("/api/config", headers=h).json()["map"]["url"] == maptiles.OSM
    n = len(calls)
    # Google isn't asked again on every launch while it's refusing
    assert client.get("/api/config", headers=h).json()["map"]["url"] == maptiles.OSM
    assert len(calls) == n
