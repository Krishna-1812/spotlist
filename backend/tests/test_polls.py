"""Group votes: making one from saved places, voting on the public page, results, ties, closing."""
import os
import tempfile

os.environ.setdefault("SPOTLIST_DB", os.path.join(tempfile.mkdtemp(), "test.db"))
os.environ["SPOTLIST_IMPORT_WORKER"] = "0"

import pytest
from fastapi.testclient import TestClient

from app import db, main, polls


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


def save(client, h, name, rating=None, ptype="restaurant"):
    r = client.post("/api/places", json={"name": name, "lat": 12.97, "lng": 77.59, "city": "Bengaluru",
                                          "country": "India", "primary_type": ptype}, headers=h)
    pid = r.json()["id"]
    if rating is not None:
        with db.session() as c:
            c.execute("UPDATE places SET rating = ? WHERE id = ?", (rating, pid))
    return pid


def make(client, h, ids, title="Dinner Friday?"):
    r = client.post("/api/polls", json={"title": title, "place_ids": ids}, headers=h)
    assert r.status_code == 201, r.text
    return r.json()


T1, T2, T3 = "a" * 16, "b" * 16, "c" * 16


def test_make_vote_and_see_results(client):
    h, _ = person(client, "Asha")
    ids = [save(client, h, "Toit", ptype="bar"), save(client, h, "Vidyarthi Bhavan"), save(client, h, "Truffles")]
    p = make(client, h, ids)
    assert p["url"].endswith(f"/v/{p['code']}") and [o["name"] for o in p["options"]] == ["Toit", "Vidyarthi Bhavan", "Truffles"]
    assert p["options"][0]["emoji"] == "🍸" and p["voters"] == 0 and p["leader"] is None and not p["closed"]
    code = p["code"]

    r = client.post(f"/v/{code}/vote", json={"token": T1, "name": "  Ben  ", "choices": [0, 2]})
    assert r.status_code == 200
    out = r.json()
    assert [o["votes"] for o in out["options"]] == [1, 0, 1] and out["my_picks"] == [0, 2]
    assert out["options"][0]["who"] == ["Ben"] and out["names"] == ["Ben"]
    client.post(f"/v/{code}/vote", json={"token": T2, "name": "Carl", "choices": [2]})
    # changing your mind replaces your picks rather than adding to them
    client.post(f"/v/{code}/vote", json={"token": T1, "name": "Ben", "choices": [1, 2]})
    d = client.get(f"/v/{code}/data", params={"me": T1}).json()
    assert [o["votes"] for o in d["options"]] == [0, 1, 2] and d["voters"] == 2 and d["leader"] == 2
    assert d["my_picks"] == [1, 2]
    assert "token" not in str(d) and T1 not in str(d)          # voter tokens never come back
    # the owner votes from the app too
    mine = client.post(f"/api/polls/{p['id']}/vote", json={"choices": [1]}, headers=h).json()
    assert mine["my_picks"] == [1] and mine["voters"] == 3
    assert client.get("/api/polls", headers=h).json()[0]["id"] == p["id"]


def test_tie_goes_to_better_rated_then_first(client):
    h, _ = person(client, "Asha")
    ids = [save(client, h, "A", rating=4.1), save(client, h, "B", rating=4.6), save(client, h, "C")]
    code = make(client, h, ids)["code"]
    client.post(f"/v/{code}/vote", json={"token": T1, "name": "x", "choices": [0, 1]})
    assert client.get(f"/v/{code}/data").json()["leader"] == 1
    with db.session() as c:
        c.execute("UPDATE poll_options SET rating = NULL")
    assert client.get(f"/v/{code}/data").json()["leader"] == 0


def test_close_announces_winner_and_stops_voting(client):
    h, _ = person(client, "Asha")
    ids = [save(client, h, "Toit"), save(client, h, "Truffles")]
    p = make(client, h, ids)
    client.post(f"/v/{p['code']}/vote", json={"token": T1, "name": "Ben", "choices": [1]})
    done = client.post(f"/api/polls/{p['id']}/close", headers=h).json()
    assert done["closed"] and done["winner"] == 1
    r = client.post(f"/v/{p['code']}/vote", json={"token": T2, "name": "Late", "choices": [0]})
    assert r.status_code == 409 and "closed" in r.json()["detail"]
    page = client.get(f"/v/{p['code']}").text
    assert "We&#x27;re going to Truffles! 🎉" in page or "We're going to Truffles" in page
    assert client.get(f"/v/{p['code']}/card.jpg").content[:2] == b"\xff\xd8"


def test_a_week_old_vote_closes_itself(client):
    h, _ = person(client, "Asha")
    p = make(client, h, [save(client, h, "A"), save(client, h, "B")])
    client.post(f"/v/{p['code']}/vote", json={"token": T1, "name": "Ben", "choices": [0]})
    with db.session() as c:
        c.execute("UPDATE polls SET closes_at = ? WHERE id = ?", (db.now() - 1, p["id"]))
    d = client.get(f"/v/{p['code']}/data").json()
    assert d["closed"] and d["winner"] == 0


def test_only_places_you_can_see(client):
    h, _ = person(client, "Asha")
    other, _ = person(client, "Stranger")
    mine = save(client, h, "Mine")
    theirs = save(client, other, "Theirs")
    r = client.post("/api/polls", json={"title": "x", "place_ids": [mine, theirs]}, headers=h)
    assert r.status_code == 422                     # the stranger's place is dropped, leaving one
    assert client.post("/api/polls", json={"title": "x", "place_ids": [mine, mine]}, headers=h).status_code == 422
    assert client.post("/api/polls", json={"title": "x", "place_ids": [mine]}, headers=h).status_code == 422
    p = make(client, h, [mine, save(client, h, "Two")])
    # someone else can't read, vote as owner in, close or delete it through the app API
    for call in (lambda: client.get(f"/api/polls/{p['id']}", headers=other),
                 lambda: client.post(f"/api/polls/{p['id']}/close", headers=other),
                 lambda: client.post(f"/api/polls/{p['id']}/vote", json={"choices": [0]}, headers=other),
                 lambda: client.delete(f"/api/polls/{p['id']}", headers=other)):
        assert call().status_code == 404


def test_bad_votes_are_refused(client):
    h, _ = person(client, "Asha")
    p = make(client, h, [save(client, h, "A"), save(client, h, "B")])
    code = p["code"]
    assert client.post(f"/v/{code}/vote", json={"token": "short", "name": "x", "choices": [0]}).status_code == 422
    assert client.post(f"/v/{code}/vote", json={"token": "user:1234567890ab", "name": "x", "choices": [0]}).status_code == 422
    assert client.post(f"/v/{code}/vote", json={"token": T1, "name": "   ", "choices": [0]}).status_code == 422
    # out-of-range picks are ignored
    d = client.post(f"/v/{code}/vote", json={"token": T1, "name": "x", "choices": [5, -1, 1]}).json()
    assert d["my_picks"] == [1]
    assert client.get("/v/nope!!").status_code == 404 and client.get("/v/zzzzzzzzzz/data").status_code == 404


def test_voter_cap(client, monkeypatch):
    monkeypatch.setattr(polls, "MAX_VOTERS", 2)
    h, _ = person(client, "Asha")
    code = make(client, h, [save(client, h, "A"), save(client, h, "B")])["code"]
    assert client.post(f"/v/{code}/vote", json={"token": T1, "name": "1", "choices": [0]}).status_code == 200
    assert client.post(f"/v/{code}/vote", json={"token": T2, "name": "2", "choices": [0]}).status_code == 200
    assert client.post(f"/v/{code}/vote", json={"token": T3, "name": "3", "choices": [0]}).status_code == 409
    # people already in can still change their picks
    assert client.post(f"/v/{code}/vote", json={"token": T1, "name": "1", "choices": [1]}).status_code == 200


def test_page_escapes_and_card(client):
    h, _ = person(client, "Asha")
    p = make(client, h, [save(client, h, "</script><b>x"), save(client, h, "B")], title="<img src=x onerror=alert(1)>")
    page = client.get(f"/v/{p['code']}")
    assert page.status_code == 200 and "og:image" in page.text
    assert "<img src=x" not in page.text and "</script><b>" not in page.text
    img = client.get(f"/v/{p['code']}/card.jpg")
    assert img.status_code == 200 and img.headers["content-type"] == "image/jpeg"
    assert client.delete(f"/api/polls/{p['id']}", headers=h).status_code == 204
    assert client.get(f"/v/{p['code']}").status_code == 404


def test_page_script_parses(client, tmp_path):
    """The page's script is built inside a Python string, where escapes change meaning: run it through a JS parser."""
    import re
    import shutil
    import subprocess
    node = shutil.which("node")
    if not node:
        pytest.skip("node is not installed")
    h, _ = person(client, "Asha")
    p = make(client, h, [save(client, h, "Café 'Quote'"), save(client, h, 'B "two"')], title="It's \\ on </script>")
    for closed in (False, True):
        if closed:
            client.post(f"/api/polls/{p['id']}/close", headers=h)
        page = client.get(f"/v/{p['code']}").text
        scripts = re.findall(r"<script>(.*?)</script>", page, re.S)
        assert len(scripts) == 1
        f = tmp_path / f"page{int(closed)}.js"
        f.write_text(scripts[0])
        r = subprocess.run([node, "--check", str(f)], capture_output=True, text=True)
        assert r.returncode == 0, r.stderr
