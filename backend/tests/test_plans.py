"""Trips planned from a list, places people pin themselves, the shared page and taking everything out as a file."""
import csv
import io
import xml.etree.ElementTree as ET

import httpx
import pytest

from app import chat, db, main, places
from test_sharing import add, client, no_real_services, person, save, shared_list  # noqa: F401 - fixtures


def plan(client, h, cid, days=2, stops=(), **kw):
    return client.put(f"/api/collections/{cid}/plan", headers=h, json={
        "days": days, "stops": [{"place_id": p, "day": d} for p, d in stops], **kw})


def days_of(col):
    """{day: [names in order]} as the app would lay it out."""
    out = {}
    for p in sorted((p for p in col["items"] if p.get("day")), key=lambda p: (p["day"], p["pos"])):
        out.setdefault(p["day"], []).append(p["name"])
    return out


@pytest.fixture()
def trip(client):
    asha, asha_id = person(client, "Asha")
    ben, ben_id = person(client, "Ben")
    col = shared_list(client, asha, ben, title="Goa")
    ids = [save(client, asha, f"Stop {i}", lat=15 + i / 100, lng=73.8) for i in range(4)]
    add(client, asha, col["id"], *ids)
    return asha, ben, col["id"], ids, asha_id, ben_id


def test_a_list_becomes_a_trip_everyone_in_it_sees_and_changes(client, trip):
    asha, ben, cid, (a, b, c, d), *_ = trip
    assert client.get(f"/api/collections/{cid}", headers=asha).json()["plan"] is None
    r = plan(client, asha, cid, 3, [(c, 1), (a, 1), (b, 3)], start="2027-01-12")
    assert r.status_code == 200, r.text
    got = client.get(f"/api/collections/{cid}", headers=ben).json()
    assert got["plan"] == {"days": 3, "start": "2027-01-12", "rev": 1}
    assert days_of(got) == {1: ["Stop 2", "Stop 0"], 3: ["Stop 1"]}
    assert "day" not in next(p for p in got["items"] if p["id"] == d)
    # the overview of lists carries it too, for the countdown
    assert next(x for x in client.get("/api/collections", headers=ben).json() if x["id"] == cid)["plan"]["start"] == "2027-01-12"
    # Ben moves things round; Asha gets his version
    assert plan(client, ben, cid, 1, [(b, 1), (d, 1)], rev=1).status_code == 200
    got = client.get(f"/api/collections/{cid}", headers=asha).json()
    assert got["plan"] == {"days": 1, "start": None, "rev": 2} and days_of(got) == {1: ["Stop 1", "Stop 3"]}


def test_two_people_changing_the_plan_at_once_dont_undo_each_other(client, trip):
    asha, ben, cid, (a, b, *_), *_ = trip
    plan(client, asha, cid, 2, [(a, 1)])
    assert plan(client, ben, cid, 2, [(a, 2)], rev=1).status_code == 200
    late = plan(client, asha, cid, 2, [(b, 1)], rev=1)
    assert late.status_code == 409
    assert days_of(client.get(f"/api/collections/{cid}", headers=asha).json()) == {2: ["Stop 0"]}


def test_only_people_in_the_list_can_plan_it(client, trip):
    _, _, cid, (a, *_), *_ = trip
    eve, _ = person(client, "Eve")
    assert plan(client, eve, cid, 2, [(a, 1)]).status_code == 404
    assert client.delete(f"/api/collections/{cid}/plan", headers=eve).status_code == 404


@pytest.mark.parametrize("body", [
    {"days": 0}, {"days": 31}, {"days": 2, "stops": [{"place_id": 1, "day": 3}]},
    {"days": 2, "stops": [{"place_id": 1, "day": 0}]}, {"days": 2, "start": "soon"}, {"days": 2, "start": "1812-01-01"}])
def test_a_plan_that_makes_no_sense_is_turned_down(client, trip, body):
    asha, _, cid, *_ = trip
    assert client.put(f"/api/collections/{cid}/plan", json=body, headers=asha).status_code == 422
    assert client.get(f"/api/collections/{cid}", headers=asha).json()["plan"] is None


def test_the_plan_keeps_up_with_the_list(client, trip):
    asha, ben, cid, (a, b, c, d), *_ = trip
    stranger = save(client, asha, "Not in the list")
    # a place that isn't in the list, and one named twice, are simply left out
    r = plan(client, asha, cid, 2, [(a, 1), (stranger, 1), (b, 1), (a, 2), (c, 2)])
    assert days_of(r.json()) == {1: ["Stop 0", "Stop 1"], 2: ["Stop 2"]}
    client.delete(f"/api/collections/{cid}/items/{a}", headers=ben)
    client.delete(f"/api/places/{c}", headers=asha)
    assert days_of(client.get(f"/api/collections/{cid}", headers=asha).json()) == {1: ["Stop 1"]}
    # put back in the list, it waits to be planned again
    add(client, asha, cid, a)
    assert days_of(client.get(f"/api/collections/{cid}", headers=asha).json()) == {1: ["Stop 1"]}
    r = client.delete(f"/api/collections/{cid}/plan", headers=ben).json()
    assert r["plan"] is None and len(r["items"]) == 3 and days_of(r) == {}
    client.delete(f"/api/collections/{cid}", headers=asha)
    with db.session() as con:
        assert con.execute("SELECT COUNT(*) FROM plan_stops WHERE collection_id = ?", (cid,)).fetchone()[0] == 0


def test_a_place_i_dont_see_keeps_its_day_when_i_change_the_plan(client, trip):
    asha, ben, cid, (a, b, *_), _, ben_id = trip
    his = save(client, ben, "Ben's pick", lat=15.3)
    add(client, ben, cid, his)
    plan(client, ben, cid, 3, [(a, 1), (his, 3)])
    client.put(f"/api/blocks/{ben_id}", headers=asha)
    assert days_of(client.get(f"/api/collections/{cid}", headers=asha).json()) == {1: ["Stop 0"]}
    r = plan(client, asha, cid, 2, [(b, 1), (a, 1)])
    assert days_of(r.json()) == {1: ["Stop 1", "Stop 0"]}
    with db.session() as con:  # still in the plan for everyone else, on the last day the trip has now
        assert con.execute("SELECT day FROM plan_stops WHERE place_id = ?", (his,)).fetchone()["day"] == 2


def test_a_trip_outlives_the_account_that_added_its_places(client, trip):
    asha, ben, cid, (a, *_), *_ = trip
    his = save(client, ben, "Ben's pick", lat=15.3)
    add(client, ben, cid, his)
    plan(client, asha, cid, 2, [(his, 1), (a, 1)])
    assert client.delete("/api/me", headers=ben).status_code == 204
    assert days_of(client.get(f"/api/collections/{cid}", headers=asha).json()) == {1: ["Ben's pick", "Stop 0"]}


def test_ask_knows_the_plan(client, trip):
    asha, _, cid, (a, b, *_), uid, _ = trip
    plan(client, asha, cid, 2, [(b, 1), (a, 1)], start="2027-01-12")
    text, _ = chat.library(uid)
    assert '- "Goa": 2 days, starting 2027-01-12' in text
    assert f"day 1: [{b}] Stop 1, then [{a}] Stop 0" in text and "day 2: nothing yet" in text


# ------------------------------------------------------------------ the page an invite link opens
def invite(client, h, cid):
    return client.get(f"/i/{client.get(f'/api/collections/{cid}', headers=h).json()['invite_code']}").text


def test_the_shared_page_shows_the_days_and_opens_every_place(client, trip):
    asha, _, cid, (a, b, c, d), *_ = trip
    assert "Day 1" not in invite(client, asha, cid)
    plan(client, asha, cid, 2, [(c, 1), (a, 1)], start="2027-01-31")
    html = invite(client, asha, cid)
    assert html.index("Day 1 · Sun 31 Jan") < html.index("Stop 2") < html.index("Stop 0") < html.index("Day 2 · Mon 1 Feb")
    assert html.index("Nothing planned yet") < html.index("Not on a day yet") < html.index("Stop 3")
    assert html.count("https://www.google.com/maps/search/?api=1&amp;query=") == 4
    assert "query=Stop%202%2C%20Bengaluru" in html


def test_names_on_the_shared_page_cant_break_out_of_it(client, trip):
    asha, _, cid, *_ = trip
    add(client, asha, cid, save(client, asha, '"><script>alert(1)</script>', lat=16))
    html = invite(client, asha, cid)
    assert "<script>alert" not in html and "%3Cscript%3Ealert" in html


# ------------------------------------------------------------------ places people pin themselves
def here(**kw):
    return places.Match(**{"name": "12th Main Road", "lat": 12.97, "lng": 77.64, "address": "12th Main, Indiranagar",
                           "city": "Bengaluru", "country": "India", "country_code": "IN", "category": "highway", **kw})


def test_pinning_your_own_place(client, monkeypatch):
    h, _ = person(client, "Asha")
    monkeypatch.setattr(places, "reverse", lambda lat, lng: here())
    at = client.get("/api/places/at?lat=12.97&lng=77.64", headers=h).json()
    assert at["city"] == "Bengaluru" and at["address"] == "12th Main, Indiranagar"
    assert at["name"] == ""  # a road isn't the name of the place
    p = client.post("/api/places", headers=h, json={
        "name": "  Ajji's house ", "lat": 12.97, "lng": 77.64, "provider": "own", "type": "food", "note": "Best dosas"}).json()
    assert (p["name"], p["type"], p["note"], p["city"], p["country_code"]) == ("Ajji's house", "food", "Best dosas", "Bengaluru", "IN")
    monkeypatch.setattr(places, "reverse", lambda lat, lng: here(name="Third Wave Coffee", category="amenity"))
    assert client.get("/api/places/at?lat=12.97&lng=77.64", headers=h).json()["name"] == "Third Wave Coffee"


def test_a_bench_on_a_road_isnt_called_after_the_road(client, monkeypatch):
    h, _ = person(client, "Asha")
    monkeypatch.setattr(places, "_nominatim", lambda *a, **k: {  # the map knows something stands there, but no name
        "lat": "12.97", "lon": "77.59", "category": "amenity", "type": "bench", "name": "",
        "display_name": "Church Street, Shanthala Nagar, Bengaluru, Karnataka, India",
        "address": {"road": "Church Street", "suburb": "Shanthala Nagar", "city": "Bengaluru", "country": "India", "country_code": "in"}})
    monkeypatch.setattr(places, "GOOGLE_KEY", "")
    at = client.get("/api/places/at?lat=12.97&lng=77.59", headers=h).json()
    assert at["name"] == "" and at["city"] == "Bengaluru"
    assert at["address"].startswith("Church Street, ") and at["address"].count("Church Street") == 1


def test_pinning_works_when_the_map_doesnt_answer(client, monkeypatch):
    h, _ = person(client, "Asha")

    def down(lat, lng):
        raise httpx.ConnectError("down")
    monkeypatch.setattr(places, "reverse", down)
    assert client.get("/api/places/at?lat=1&lng=2", headers=h).json()["city"] == ""
    r = client.post("/api/places", headers=h, json={"name": "Camp", "lat": 1, "lng": 2, "provider": "own"})
    assert r.status_code == 201 and r.json()["name"] == "Camp"
    assert client.get("/api/places/at?lat=91&lng=2", headers=h).status_code == 422
    assert client.get("/api/places/at?lat=1&lng=2").status_code == 401


def test_a_place_from_search_doesnt_ask_the_map_again(client, monkeypatch):
    h, _ = person(client, "Asha")
    monkeypatch.setattr(places, "reverse", lambda *a: pytest.fail("not needed"))
    r = client.post("/api/places", headers=h, json={"name": "Harima", "lat": 1, "lng": 2, "provider": "osm", "provider_id": "node/1"})
    assert r.status_code == 201


def test_a_pinned_place_opens_on_the_spot_itself(client):
    h, _ = person(client, "Asha")
    col = shared_list(client, h)
    add(client, h, col["id"], save(client, h, "Ajji's house", lat=12.5, lng=77.25, provider="own"))
    assert "query=12.5%2C77.25" in invite(client, h, col["id"])


# ------------------------------------------------------------------ taking everything along
def test_taking_everything_out_as_a_spreadsheet(client):
    h, _ = person(client, "Asha")
    a = save(client, h, "Café Zoé", lat=19.0, lng=72.8)
    save(client, h, '=HYPERLINK("http://bad.example")')
    client.patch(f"/api/places/{a}", json={"liked": True, "note": "Sit, outside"}, headers=h)
    col = shared_list(client, h, title="Mumbai, slowly")
    add(client, h, col["id"], a)
    other, _ = person(client, "Ben")
    save(client, other, "Not Asha's")
    r = client.get("/api/me/export", headers=h)
    assert r.headers["content-type"].startswith("text/csv") and "spotlist-places.csv" in r.headers["content-disposition"]
    rows = {x["Name"]: x for x in csv.DictReader(io.StringIO(r.content.decode("utf-8-sig")))}
    assert set(rows) == {"Café Zoé", '\'=HYPERLINK("http://bad.example")'}  # opened in a spreadsheet, it stays text
    z = rows["Café Zoé"]
    assert (z["Liked"], z["Note"], z["Lists"], z["Latitude"]) == ("yes", "Sit, outside", "Mumbai, slowly", "19.0")
    assert client.get("/api/me/export").status_code == 401


def test_taking_everything_out_as_a_map(client):
    h, _ = person(client, "Asha & Co")
    p = save(client, h, "Fish <n> Chips", lat=19.5, lng=72.25)
    client.patch(f"/api/places/{p}", json={"note": "odd \x0b character"}, headers=h)
    r = client.get("/api/me/export?format=kml", headers=h)
    ns = {"k": "http://www.opengis.net/kml/2.2"}
    mark = ET.fromstring(r.content).find(".//k:Placemark", ns)
    assert mark.find("k:name", ns).text == "Fish <n> Chips"
    assert mark.find(".//k:coordinates", ns).text == "72.25,19.5,0"  # longitude first, as map files have it
    assert client.get("/api/me/export?format=exe", headers=h).status_code == 422


def test_an_older_database_gains_the_plan_columns(tmp_path, monkeypatch):
    monkeypatch.setattr(db, "DB_PATH", str(tmp_path / "old.db"))
    db.init()
    with db.session() as c:
        c.execute("DROP TABLE plan_stops")
        for col in ("plan_days", "plan_start", "plan_rev"):
            c.execute(f"ALTER TABLE collections DROP COLUMN {col}")
    db.init()
    with db.session() as c:
        assert {"plan_days", "plan_start", "plan_rev"} <= {r["name"] for r in c.execute("PRAGMA table_info(collections)")}
        assert c.execute("SELECT COUNT(*) FROM plan_stops").fetchone()[0] == 0
