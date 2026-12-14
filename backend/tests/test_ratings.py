"""Rating places you've been to (verdict + where it sits), the scores that come out, and the year recap."""
import io
import os
import tempfile
from datetime import datetime, timezone

os.environ.setdefault("SPOTLIST_DB", os.path.join(tempfile.mkdtemp(), "test.db"))
os.environ["SPOTLIST_IMPORT_WORKER"] = "0"

import pytest
from fastapi.testclient import TestClient
from PIL import Image

from app import db, main, ratings


@pytest.fixture(autouse=True)
def no_real_services(monkeypatch):
    for k in ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "APIFY_TOKEN"):
        monkeypatch.delenv(k, raising=False)


@pytest.fixture()
def client():
    return TestClient(main.app)


def person(client, name):
    r = client.post("/api/auth/register", json={"display_name": name})
    return {"Authorization": f"Bearer {r.json()['token']}"}, r.json()["id"]


def save(client, h, name, city="Bengaluru", country="India", ptype="restaurant"):
    r = client.post("/api/places", json={"name": name, "lat": 12.97, "lng": 77.59, "city": city,
                                          "country": country, "primary_type": ptype}, headers=h)
    return r.json()["id"]


def rate(client, h, pid, verdict, position=0):
    r = client.post(f"/api/places/{pid}/rate", json={"verdict": verdict, "position": position}, headers=h)
    assert r.status_code == 200, r.text
    return r.json()


def order(uid, verdict):
    with db.session() as c:
        return [r["name"] for r in ratings.tier(c, uid, verdict)]


def test_rating_marks_visited_and_inserts_in_order(client):
    h, uid = person(client, "Asha")
    a, b, c_, d = (save(client, h, n) for n in ("Toit", "Truffles", "MTR", "Koshy's"))
    p = rate(client, h, a, "loved")
    assert p["visited"] is True and p["verdict"] == "loved" and p["visited_at"]
    rate(client, h, b, "loved", position=1)   # worse than Toit
    rate(client, h, c_, "loved", position=0)  # better than both
    rate(client, h, d, "loved", position=2)   # between Toit and Truffles
    assert order(uid, "loved") == ["MTR", "Toit", "Koshy's", "Truffles"]
    with db.session() as c:
        s = ratings.scores(c, uid)
    assert [s[x] for x in (c_, a, d, b)] == [10.0, 9.3, 8.5, 7.8]

    # re-rating moves it, it doesn't duplicate it; a position past the end means last
    rate(client, h, c_, "loved", position=99)
    assert order(uid, "loved") == ["Toit", "Koshy's", "Truffles", "MTR"]
    # changing the verdict takes it out of the old band
    rate(client, h, a, "fine", position=0)
    assert order(uid, "loved") == ["Koshy's", "Truffles", "MTR"] and order(uid, "fine") == ["Toit"]
    with db.session() as c:
        assert ratings.scores(c, uid)[a] == 6.9


def test_bands_never_overlap():
    for n in range(1, 30):
        loved = [ratings.band_score("loved", i, n) for i in range(n)]
        fine = [ratings.band_score("fine", i, n) for i in range(n)]
        meh = [ratings.band_score("meh", i, n) for i in range(n)]
        assert min(loved) > max(fine) and min(fine) > max(meh)
        assert loved == sorted(loved, reverse=True) and loved[0] == 10.0 and meh[-1] >= 0


def test_unmarking_visited_clears_the_rating(client):
    h, uid = person(client, "Ben")
    pid = save(client, h, "Toit")
    rate(client, h, pid, "meh")
    r = client.patch(f"/api/places/{pid}", json={"visited": False}, headers=h).json()
    assert r["visited"] is False and r["verdict"] is None and r["rank"] is None
    assert order(uid, "meh") == []


def test_only_my_places_and_good_input(client):
    h, _ = person(client, "Cara")
    h2, _ = person(client, "Dev")
    pid = save(client, h, "Toit")
    assert client.post(f"/api/places/{pid}/rate", json={"verdict": "loved", "position": 0}, headers=h2).status_code == 404
    assert client.post(f"/api/places/{pid}/rate", json={"verdict": "great", "position": 0}, headers=h).status_code == 422
    assert client.post(f"/api/places/{pid}/rate", json={"verdict": "loved", "position": -1}, headers=h).status_code == 422


def test_friends_never_see_my_ranking(client):
    h, uid = person(client, "Esha")
    h2, uid2 = person(client, "Farah")
    pid = save(client, h, "Toit")
    rate(client, h, pid, "loved")
    with db.session() as c:
        main.friends.befriend(c, uid, uid2)
    seen = client.get(f"/api/places/{pid}", headers=h2).json()
    assert seen["visited"] is True and "verdict" not in seen and "rank" not in seen
    m = client.get(f"/api/friends/{uid}/places", headers=h2).json()
    assert all("verdict" not in p and "rank" not in p for p in m["places"])


def _at(pid, y, mo, d):
    with db.session() as c:
        c.execute("UPDATE places SET visited_at = ? WHERE id = ?",
                  (datetime(y, mo, d, 12, tzinfo=timezone.utc).timestamp(), pid))


def test_recap_counts_the_year(client):
    h, uid = person(client, "Gita")
    toit = save(client, h, "Toit", ptype="bar")
    mtr = save(client, h, "MTR")
    third = save(client, h, "Third Wave", ptype="cafe")
    blue = save(client, h, "Blue Tokai", ptype="cafe")
    baga = save(client, h, "Baga Beach", city="Goa", ptype="nature")
    paris = save(client, h, "Café de Flore", city="Paris", country="France", ptype="cafe")
    old = save(client, h, "Last year spot")
    save(client, h, "Wish list only")
    rate(client, h, toit, "loved", 0)
    rate(client, h, mtr, "loved", 1)
    rate(client, h, third, "fine", 0)
    for pid in (blue, baga, paris, old):
        client.patch(f"/api/places/{pid}", json={"visited": True}, headers=h)
    _at(toit, 2026, 3, 2), _at(mtr, 2026, 3, 20), _at(third, 2026, 7, 1)
    _at(blue, 2026, 3, 9), _at(baga, 2026, 11, 5), _at(paris, 2026, 12, 31), _at(old, 2025, 12, 30)

    r = client.get("/api/recap?year=2026&tz=0", headers=h).json()
    assert r["visited"] == 6 and r["rated"] == 3 and r["loved"] == 2
    assert r["city_count"] == 3 and r["country_count"] == 2
    assert r["cities"][0] == {"city": "Bengaluru", "country": "India", "count": 4}
    assert r["persona"]["type"] == "cafe" and r["persona"]["share"] == 50
    assert r["months"][2] == 3 and r["busiest_name"] == "March" and sum(r["months"]) == 6
    assert [t["name"] for t in r["top"][:3]] == ["Toit", "MTR", "Third Wave"] and r["top"][0]["score"] == 10.0
    assert r["first"]["name"] == "Toit"

    # Paris at noon UTC on Dec 31 is already Jan 1 in Kiritimati (+14h): it moves to next year there
    assert client.get("/api/recap?year=2026&tz=840", headers=h).json()["visited"] == 5
    assert client.get("/api/recap?year=2027&tz=840", headers=h).json()["visited"] == 1
    assert client.get("/api/recap?year=1800", headers=h).status_code == 422
    assert client.get("/api/recap?year=2026").status_code == 401


def test_recap_card_renders_full_and_empty(client):
    h, _ = person(client, "Hari Prasad Venkataraman")
    a = save(client, h, "A really very long restaurant name that keeps going and going")
    rate(client, h, a, "loved")
    b = save(client, h, "Toit", ptype="bar")
    rate(client, h, b, "loved", 1)
    year = datetime.now(timezone.utc).year
    for y in (year, 2001):  # this year (two places) and a year with nothing
        r = client.get(f"/api/recap/card.jpg?year={y}", headers=h)
        assert r.status_code == 200 and r.headers["content-type"] == "image/jpeg"
        assert Image.open(io.BytesIO(r.content)).size == (1080, 1920)
    assert client.get(f"/api/recap/card.jpg?year={year}").status_code == 401
