"""Importing old saves: Instagram's data download, Google Takeout, pasted links and screenshots."""
import io
import json
import os
import tempfile
import zipfile

os.environ.setdefault("SPOTLIST_DB", os.path.join(tempfile.mkdtemp(), "test.db"))
os.environ["SPOTLIST_IMPORT_WORKER"] = "0"

import pytest
from fastapi.testclient import TestClient
from PIL import Image

from app import autolist, extract, importer, main, places


@pytest.fixture(autouse=True)
def no_real_services(monkeypatch):
    for k in ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "APIFY_TOKEN"):
        monkeypatch.delenv(k, raising=False)
    monkeypatch.setattr(importer, "IG_GAP_S", 0)


@pytest.fixture()
def client():
    return TestClient(main.app)


def auth(client, name="Asha"):
    r = client.post("/api/auth/register", json={"display_name": name})
    return {"Authorization": f"Bearer {r.json()['token']}"}


def fake_match(name, lat=12.97, lng=77.59, city="Bengaluru"):
    return places.Match(name=name, lat=lat, lng=lng, city=city, country="India", country_code="IN",
                        provider="osm", provider_id=f"node/{abs(hash(name)) % 10**7}")


SAVED_POSTS = {"saved_saved_media": [
    {"title": "foodie.blr", "string_map_data": {"Saved on": {"href": "https://www.instagram.com/reel/AAA111/", "timestamp": 1735689600}}},
    {"title": "trekker", "string_map_data": {"Saved on": {"href": "https://www.instagram.com/p/BBB222/?igsh=x", "timestamp": 1738368000}}},
    {"title": "noise", "string_map_data": {"Saved on": {"href": "https://example.com/not-a-post", "timestamp": 1}}},
]}
SAVED_COLLECTIONS = {"saved_saved_collections": [
    {"title": "Collection", "string_map_data": {"Name": {"value": "Goa trip"}, "Creation Time": {"timestamp": 1730000000}}},
    {"title": "beachbum", "string_map_data": {"Name": {"href": "https://www.instagram.com/reel/CCC333/"}, "Added Time": {"timestamp": 1730000500}}},
    {"title": "foodie.blr", "string_map_data": {"Name": {"href": "https://www.instagram.com/reel/AAA111/"}, "Added Time": {"timestamp": 1730000600}}},
    {"title": "Collection", "string_map_data": {"Name": {"value": "Date_night"}}},
    {"title": "x", "string_map_data": {"Name": {"href": "https://www.instagram.com/reel/DDD444/"}}},
]}
GEOJSON = {"type": "FeatureCollection", "features": [
    {"geometry": {"coordinates": [77.6408, 12.9784], "type": "Point"},
     "properties": {"date": "2024-03-02T10:00:00Z", "google_maps_url": "http://maps.google.com/?cid=123",
                    "location": {"name": "Toit", "address": "298 100 Feet Rd, Indiranagar, Bengaluru", "country_code": "IN"}},
     "type": "Feature"},
    {"geometry": {"coordinates": [0, 0], "type": "Point"},
     "properties": {"Title": "Old Style Cafe", "Google Maps URL": "http://maps.google.com/?cid=456",
                    "Location": {"Business Name": "Old Style Cafe", "Address": "Church St",
                                 "Geo Coordinates": {"Latitude": "12.975", "Longitude": "77.605"}}},
     "type": "Feature"},
]}
CSV = "Title,Note,URL,Tags,Comment\nVidyarthi Bhavan,Try the masala dosa,https://www.google.com/maps/place/Vidyarthi+Bhavan/data=!4m2!3m1!1s0x0:0x1,,\n,,,,\n"


def zip_of(files: dict[str, str]) -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as z:
        for n, t in files.items():
            z.writestr(n, t)
    return buf.getvalue()


# ------------------------------------------------------------------ reading exports
def test_instagram_saved_posts_and_collections():
    items = importer.instagram_items(SAVED_POSTS)
    assert [i.url for i in items] == ["https://www.instagram.com/reel/AAA111/", "https://www.instagram.com/p/BBB222/"]
    assert items[0].saved_at == 1735689600
    col = importer.instagram_items(SAVED_COLLECTIONS)
    assert [(i.url.split("/")[-2], i.list_hint) for i in col] == [("CCC333", "Goa trip"), ("AAA111", "Goa trip"),
                                                                ("DDD444", "Date night")]
    # a post in a collection keeps the collection's name, wherever it was listed first
    merged = importer.dedupe(items + col)
    assert {i.url.split("/")[-2]: i.list_hint for i in merged}["AAA111"] == "Goa trip"


def test_instagram_html_export():
    page = '<html><a href="https://www.instagram.com/reel/HTML1/">x</a><a href="https://www.instagram.com/p/HTML2/">y</a></html>'
    assert [i.url for i in importer.instagram_html_items(page)] == [
        "https://www.instagram.com/reel/HTML1/", "https://www.instagram.com/p/HTML2/"]


def test_google_takeout_both_field_styles():
    a, b = importer.google_geojson_items(GEOJSON)
    assert a.hint == {"name": "Toit", "lat": 12.9784, "lng": 77.6408, "address": "298 100 Feet Rd, Indiranagar, Bengaluru",
                      "country_code": "IN"}
    assert a.saved_at and a.url == "http://maps.google.com/?cid=123"
    assert b.hint["name"] == "Old Style Cafe" and b.hint["lat"] == 12.975  # 0,0 means "no position": read the other field
    (v,) = importer.google_csv_items(CSV, "Breakfast")
    assert v.hint == {"name": "Vidyarthi Bhavan", "note": "Try the masala dosa"} and v.list_hint == "Breakfast"


def test_zip_detection(tmp_path):
    ig = tmp_path / "ig.zip"
    ig.write_bytes(zip_of({
        "your_instagram_activity/saved/saved_posts.json": json.dumps(SAVED_POSTS),
        "your_instagram_activity/saved/saved_collections.json": json.dumps(SAVED_COLLECTIONS),
        "personal_information/personal_information.json": "{}",
    }))
    kind, items = importer.read_file("instagram-asha-2026.zip", str(ig))
    assert kind == "instagram" and len(importer.dedupe(items)) == 4

    g = tmp_path / "takeout.zip"
    g.write_bytes(zip_of({
        "Takeout/Saved/Want to go.csv": CSV,
        "Takeout/Saved/Bangalore Breakfasts.csv": CSV.replace("Vidyarthi Bhavan", "CTR"),
        "Takeout/Maps (your places)/Saved Places.json": json.dumps(GEOJSON),
    }))
    kind, items = importer.read_file("takeout.zip", str(g))
    assert kind == "google"
    assert sorted({i.list_hint for i in items}) == ["", "Bangalore Breakfasts", "Want To Go"]

    bad = tmp_path / "other.zip"
    bad.write_bytes(zip_of({"readme.txt": "hello"}))
    with pytest.raises(importer.ImportError_):
        importer.read_file("other.zip", str(bad))


# ------------------------------------------------------------------ the whole flow
def instagram_reads(monkeypatch, by_code: dict[str, list[str]]):
    """Each post reads as a caption naming the places listed for its code (none: a post that hides its place)."""
    def read_link(url, kind, http):
        code = url.rstrip("/").split("/")[-1]
        names = by_code.get(code, [])
        return extract.Content(caption=f"{code}: " + (", ".join(names) or "comment LOC for the address"), author="eater")

    def extract_places(text):
        code = text.split("Caption: ")[1].split(":")[0]
        names = by_code.get(code, [])
        return extract.Extraction(summary=f"post {code}", unnamed_place=not names, places=[
            extract.ExtractedPlace(name=n, type="restaurant", city="Bengaluru", country="India", address_hint="",
                                   why="", recommended=[], price_hint="") for n in names])
    monkeypatch.setattr(extract, "read_link", read_link)
    monkeypatch.setattr(extract, "extract_places", extract_places)
    monkeypatch.setattr(places, "find", lambda name, *a, **k: fake_match(name))


def upload(client, h, name, data: bytes):
    return client.post(f"/api/imports/file?name={name}", content=data, headers={**h, "Content-Type": "application/octet-stream"})


def test_instagram_import_end_to_end(client, monkeypatch):
    h = auth(client)
    instagram_reads(monkeypatch, {"AAA111": ["Brahmin's Coffee Bar"], "BBB222": [], "CCC333": ["Fisherman's Wharf"],
                                  "DDD444": ["Toast & Tonic"]})
    # one post was saved before: it is counted, not read again
    client.post("/api/links", json={"url": "https://www.instagram.com/reel/AAA111/?igsh=old"}, headers=h)
    main.process_source(client.get("/api/links", headers=h).json()[0]["id"])

    r = upload(client, h, "instagram.zip", zip_of({
        "your_instagram_activity/saved/saved_posts.json": json.dumps(SAVED_POSTS),
        "your_instagram_activity/saved/saved_collections.json": json.dumps(SAVED_COLLECTIONS)}))
    assert r.status_code == 201, r.text
    imp = r.json()
    assert (imp["kind"], imp["status"], imp["total"], imp["already"]) == ("instagram", "preview", 3, 1)
    assert {l["title"] for l in imp["lists"]} == {"Goa trip", "Date night"}

    r = client.post(f"/api/imports/{imp['id']}/start", headers=h)
    assert r.json()["status"] == "running" and r.json()["queued"] == 3
    # nothing from the import shows in the saves list while it is being read
    assert len(client.get("/api/links", headers=h).json()) == 1

    assert importer.drain(main.process_source) == 3
    imp = client.get(f"/api/imports/{imp['id']}", headers=h).json()
    assert (imp["status"], imp["done"], imp["failed"], imp["places"]) == ("done", 2, 1, 2)
    assert {p["name"] for p in imp["recent"]} == {"Fisherman's Wharf", "Toast & Tonic"}
    (fail,) = imp["failures"]
    assert fail["url"].endswith("/BBB222/") and "comment" in fail["error"].lower()

    # imported posts went into lists named after their collections, not auto-named ones
    cols = {c["title"]: c for c in client.get("/api/collections", headers=h).json()}
    assert cols["Goa trip"]["count"] == 1 and cols["Date night"]["count"] == 1
    assert cols["Goa trip"]["auto"] is False
    # the saved posts list shows the new saves, but not the one that found nothing
    urls = [l["url"] for l in client.get("/api/links", headers=h).json()]
    assert len(urls) == 3 and not any("BBB222" in u for u in urls)
    # the place keeps when it was saved on Instagram
    p = next(p for p in client.get("/api/places", headers=h).json() if p["name"] == "Toast & Tonic")
    assert p["created_at"] < 1800000000

    # importing the same file again finds nothing new
    r = upload(client, h, "instagram.zip", zip_of({"saved_posts.json": json.dumps(SAVED_POSTS)}))
    assert r.json()["total"] == 1 and r.json()["already"] == 1  # only the failed one comes back


def test_dig_retries_a_failed_item_with_deep_search(client, monkeypatch):
    h = auth(client)
    instagram_reads(monkeypatch, {"BBB222": []})
    imp = client.post("/api/imports/links", json={"text": "look https://www.instagram.com/p/BBB222/"}, headers=h).json()
    client.post(f"/api/imports/{imp['id']}/start", headers=h)
    seen = []
    real = main.process_source
    importer.drain(lambda sid, dig: (seen.append(dig), real(sid, dig=dig)))
    sid = client.get(f"/api/imports/{imp['id']}", headers=h).json()["failures"][0]["id"]
    assert client.post(f"/api/imports/items/{sid}/dig", headers=h).json() == {"ok": True}
    # a reader that crashes without recording anything still leaves the item failed, not stuck "processing"
    importer.drain(lambda s_, dig: seen.append(dig))
    assert seen == [False, True]
    imp2 = client.get(f"/api/imports/{imp['id']}", headers=h).json()
    assert imp2["status"] == "done" and imp2["failures"][0]["error"] == "We couldn't read this one."
    with main.db.session() as c:
        c.execute("UPDATE sources SET status = 'done' WHERE id = ?", (sid,))
    assert client.post(f"/api/imports/items/{sid}/dig", headers=h).status_code == 409  # not failed any more


def test_google_takeout_import(client, monkeypatch):
    h = auth(client)
    found = {"Toit": fake_match("Toit", 12.9785, 77.6409), "Vidyarthi Bhavan": fake_match("Vidyarthi Bhavan", 12.945, 77.571),
             "Old Style Cafe": fake_match("Old Style Cafe", 28.6, 77.2, city="Delhi")}  # same name, wrong city
    monkeypatch.setattr(places, "find", lambda name, *a, **k: found.get(name))
    monkeypatch.setattr(places, "reverse", lambda lat, lng: places.Match(
        name="Some Building", lat=lat + 0.0001, lng=lng, city="Bengaluru", country="India", country_code="IN",
        provider="osm", provider_id="way/1", rating=4.9))
    r = upload(client, h, "takeout.zip", zip_of({
        "Takeout/Saved/Bangalore Breakfasts.csv": CSV,
        "Takeout/Maps (your places)/Saved Places.json": json.dumps(GEOJSON)}))
    imp = r.json()
    assert (imp["kind"], imp["total"]) == ("google", 3)
    client.post(f"/api/imports/{imp['id']}/start", headers=h)
    importer.drain(main.process_source)
    imp = client.get(f"/api/imports/{imp['id']}", headers=h).json()
    assert (imp["done"], imp["failed"]) == (3, 0)
    ps = {p["name"]: p for p in client.get("/api/places", headers=h).json()}
    assert ps["Vidyarthi Bhavan"]["note"] == "Try the masala dosa"
    # Takeout's own pin wins over a same-named place 1,700 km away; the building's rating isn't borrowed
    old = ps["Old Style Cafe"]
    assert (round(old["lat"], 3), round(old["lng"], 3), old["rating"], old["city"]) == (12.975, 77.605, None, "Bengaluru")
    cols = {c["title"] for c in client.get("/api/collections", headers=h).json()}
    assert "Bangalore Breakfasts" in cols


def test_daily_allowance_pauses_and_continues(client, monkeypatch):
    h = auth(client)
    instagram_reads(monkeypatch, {f"P{i}": [f"Place {i}"] for i in range(5)})
    monkeypatch.setattr(importer, "IMPORT_DAILY", 3)
    text = " ".join(f"https://www.instagram.com/reel/P{i}/" for i in range(5))
    imp = client.post("/api/imports/links", json={"text": text}, headers=h).json()
    r = client.post(f"/api/imports/{imp['id']}/start", headers=h).json()
    assert (r["queued"], r["staged"], r["allowance"]) == (3, 2, 0)
    importer.drain(main.process_source)
    imp = client.get(f"/api/imports/{imp['id']}", headers=h).json()
    assert (imp["status"], imp["done"], imp["staged"]) == ("paused", 3, 2)
    r = client.post(f"/api/imports/{imp['id']}/start", headers=h)
    assert r.status_code == 429 and "tomorrow" in r.json()["detail"]
    monkeypatch.setattr(importer, "IMPORT_DAILY", 10)
    assert client.post(f"/api/imports/{imp['id']}/start", headers=h).json()["queued"] == 2
    importer.drain(main.process_source)
    assert client.get(f"/api/imports/{imp['id']}", headers=h).json()["status"] == "done"


def test_cancel_keeps_saves_made(client, monkeypatch):
    h = auth(client)
    instagram_reads(monkeypatch, {f"Q{i}": [f"Spot {i}"] for i in range(4)})
    text = " ".join(f"https://www.instagram.com/reel/Q{i}/" for i in range(4))
    imp = client.post("/api/imports/links", json={"text": text}, headers=h).json()
    client.post(f"/api/imports/{imp['id']}/start", headers=h)
    importer.run_one(main.process_source)
    r = client.post(f"/api/imports/{imp['id']}/cancel", headers=h).json()
    assert (r["status"], r["done"], r["total"]) == ("done", 1, 1)
    assert importer.drain(main.process_source) == 0


def test_other_people_cannot_see_an_import(client):
    h1, h2 = auth(client, "A"), auth(client, "B")
    imp = client.post("/api/imports/links", json={"text": "https://www.instagram.com/reel/ZZ/"}, headers=h1).json()
    assert client.get(f"/api/imports/{imp['id']}", headers=h2).status_code == 404
    assert client.post(f"/api/imports/{imp['id']}/start", headers=h2).status_code == 404


def test_screenshot_import(client, monkeypatch):
    h = auth(client)
    monkeypatch.setenv("ANTHROPIC_API_KEY", "test")
    monkeypatch.setattr(autolist, "choose", lambda uid, post, ps: {"id": None, "title": "Bengaluru Cafes", "emoji": "☕"})
    monkeypatch.setattr(places, "find", lambda name, *a, **k: fake_match(name))
    seen = {}

    def read(token):
        seen["image"] = importer.load_image(token)
        return extract.Extraction(summary="A reel about a coffee bar", places=[extract.ExtractedPlace(
            name="Third Wave Coffee", type="cafe", city="Bengaluru", country="India", address_hint="", why="",
            recommended=["cold brew"], price_hint="")])
    monkeypatch.setattr(importer, "read_screenshot", read)
    buf = io.BytesIO()
    Image.new("RGB", (1170, 2532), "white").save(buf, "PNG")
    r = client.post("/api/imports/screenshots", content=buf.getvalue(), headers=h)
    assert r.status_code == 201, r.text
    imp = r.json()
    assert (imp["kind"], imp["status"], imp["queued"]) == ("screenshots", "running", 1)
    importer.drain(main.process_source)
    imp = client.get(f"/api/imports/{imp['id']}", headers=h).json()
    assert imp["done"] == 1 and imp["recent"][0]["name"] == "Third Wave Coffee"
    assert seen["image"][:2] == b"\xff\xd8"  # stored as a JPEG
    link = client.get("/api/links", headers=h).json()[0]
    assert link["kind"] == "screenshot" and "/m/" in link["thumbnail_url"]
    img = client.get(link["thumbnail_url"].split("testserver")[1])
    assert img.status_code == 200 and img.headers["content-type"] == "image/jpeg"
    # a second screenshot soon after joins the same import
    r2 = client.post("/api/imports/screenshots", content=buf.getvalue(), headers=h)
    assert r2.json()["id"] == imp["id"]
    # not a picture
    assert client.post("/api/imports/screenshots", content=b"hello", headers=h).status_code == 422


def test_google_csv_survives_unquoted_urls_and_ragged_rows():
    text = ("Title,Note,URL,Tags,Comment\n"
            "Vidyarthi Bhavan,Masala dosa,https://www.google.com/maps/place/Vidyarthi/@12.9453,77.5713,17z,,\n"
            "Short row\n"
            "\"Brahmin's, Coffee\",\"Idli, vada\",https://www.google.com/maps/place/B,,\n")
    items = importer.google_csv_items(text, "Bangalore Breakfasts")
    assert [i.url for i in items] == [
        "https://www.google.com/maps/place/Vidyarthi/@12.9453,77.5713,17z",
        "https://www.google.com/maps/place/B",
    ]
    assert items[0].hint == {"name": "Vidyarthi Bhavan", "note": "Masala dosa"}
    assert items[1].hint == {"name": "Brahmin's, Coffee", "note": "Idli, vada"}
    assert all(i.list_hint == "Bangalore Breakfasts" for i in items)


def test_unexpected_parser_error_is_a_clear_422(client, monkeypatch):
    h = auth(client)

    def boom(name, path):
        raise RuntimeError("parser surprise")

    monkeypatch.setattr(importer, "read_file", boom)
    r = upload(client, h, "odd.zip", b"PK\x03\x04whatever")
    assert r.status_code == 422
    assert "couldn't read that file" in r.json()["detail"]
