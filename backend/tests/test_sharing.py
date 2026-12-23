"""What other people can and can't see or lose: chats, copied places, shared lists, deleted accounts, logs."""
import io
import json
import logging
import os
import tempfile
import time
from types import SimpleNamespace

os.environ.setdefault("SPOTLIST_DB", os.path.join(tempfile.mkdtemp(), "test.db"))

import anthropic
import httpx
import pytest
from fastapi.testclient import TestClient
from PIL import Image

from app import autolist, backup, chat, db, importer, legal, main, places


@pytest.fixture(autouse=True)
def no_real_services(monkeypatch):
    for k in ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "APIFY_TOKEN"):
        monkeypatch.delenv(k, raising=False)


@pytest.fixture()
def client():
    return TestClient(main.app)


def person(client, name):
    r = client.post("/api/auth/register", json={"display_name": name}).json()
    h = {"Authorization": f"Bearer {r['token']}"}
    return h, client.get("/api/me", headers=h).json()["id"]


def save(client, h, name, lat=12.97, lng=77.59, **kw):
    return client.post("/api/places", json={"name": name, "lat": lat, "lng": lng, "city": "Bengaluru", **kw}, headers=h).json()["id"]


def shared_list(client, owner, *members, title="Weekend"):
    col = client.post("/api/collections", json={"title": title}, headers=owner).json()
    for m in members:
        client.post(f"/api/collections/join/{col['invite_code']}", headers=m)
    return client.get(f"/api/collections/{col['id']}", headers=owner).json()


def add(client, h, cid, *pids):
    r = client.post(f"/api/collections/{cid}/items", json={"place_ids": list(pids)}, headers=h)
    assert r.status_code < 300, r.text


def add_source(uid, pid, kind="instagram", thumb=None, url=None, evidence=None):
    with db.session() as c:
        sid = c.execute("INSERT INTO sources (user_id, url, kind, status, thumbnail_url, created_at) VALUES (?,?,?,'done',?,?)",
                        (uid, url or f"https://www.instagram.com/reel/{time.monotonic_ns()}/", kind, thumb, db.now())).lastrowid
        c.execute("INSERT INTO place_sources (place_id, source_id, evidence) VALUES (?,?,?)", (pid, sid, evidence))
    return sid


# ------------------------------------------------------------------ Ask
def test_ask_never_sees_or_shows_what_friends_think_of_their_places(client):
    asha, asha_id = person(client, "Asha")
    ben, ben_id = person(client, "Ben")
    theirs = save(client, asha, "Toit")
    client.patch(f"/api/places/{theirs}", json={"note": "Priya hated it", "liked": True, "visited": True}, headers=asha)
    col = shared_list(client, asha, ben)
    add(client, asha, col["id"], theirs)
    mine = save(client, ben, "Truffles")
    client.patch(f"/api/places/{mine}", json={"note": "Ask for Ravi", "liked": True, "visited": True}, headers=ben)

    lib, total = chat.library(ben_id)
    line = {n: next(b for b in lib.split("\n[") if n in b) for n in ("Toit", "Truffles")}
    assert total == 1 and "Priya" not in lib and "liked" not in line["Toit"] and "has been there" not in line["Toit"]
    assert "Ask for Ravi" in line["Truffles"] and "liked" in line["Truffles"] and "has been there" in line["Truffles"]
    assert "Priya hated it" in chat.library(asha_id)[0]

    cards = {p["name"]: p for p in chat.places_by_id(ben_id, [theirs, mine])}
    assert cards["Toit"]["note"] == "" and "verdict" not in cards["Toit"] and "rank" not in cards["Toit"]
    assert cards["Truffles"]["note"] == "Ask for Ravi"


def ask_api(monkeypatch, *answers):
    """Ask's API: each call takes the next answer, a string or an exception. Returns the requests made."""
    calls, left = [], list(answers)

    class Stream:
        def __init__(self, text):
            self.text = text

        def __enter__(self):
            return self

        def __exit__(self, *a):
            return False

        def __iter__(self):
            yield SimpleNamespace(type="content_block_delta", delta=SimpleNamespace(type="text_delta", text=self.text))

        def get_final_message(self):
            return SimpleNamespace(stop_reason="end_turn", content=[])

    def stream(**params):
        calls.append(params)
        a = left.pop(0)
        if isinstance(a, Exception):
            raise a
        return Stream(a)
    monkeypatch.setenv("ANTHROPIC_API_KEY", "test")
    monkeypatch.setattr(chat.anthropic, "Anthropic",
                        lambda: SimpleNamespace(beta=SimpleNamespace(messages=SimpleNamespace(stream=stream))))
    return calls


def api_error(cls, status, message):
    return cls(message, response=httpx.Response(status, request=httpx.Request("POST", "https://api.anthropic.com/")), body=None)


def ask(client, h, **body):
    r = client.post("/api/ask", json=body, headers=h)
    assert r.status_code == 200, r.text
    ev = [json.loads(x[6:]) for x in r.text.splitlines() if x.startswith("data: ")]
    return ev


def test_ask_says_so_when_it_is_down_and_does_not_count_the_question(client, monkeypatch):
    h, uid = person(client, "Asha")
    monkeypatch.setattr(chat, "CHAT_DAILY", 2)
    down = api_error(anthropic.BadRequestError, 400, "Your credit balance is too low to access the Anthropic API.")
    ask_api(monkeypatch, down, down, down, "Toit!")
    for _ in range(3):
        last = ask(client, h, text="beer?")[-1]
        assert last["t"] == "error" and "down right now" in last["message"] and len(last["message"]) < 120
        assert not any(w in last["message"] for w in ("AI", "Claude", "credit", "model"))
    assert client.get("/api/health").json()["ai_problem"] == "credit"
    with db.session() as c:
        assert c.execute("SELECT COUNT(*) FROM chat_log WHERE user_id = ?", (uid,)).fetchone()[0] == 0
    assert ask(client, h, text="beer?")[-1]["t"] == "done"
    assert client.get("/api/health").json()["ai_problem"] is None


PDF = b"%PDF-1.4\n1 0 obj << /Type /Page >> endobj"


def test_a_file_that_cannot_be_read_does_not_break_the_chat(client, monkeypatch):
    h, _ = person(client, "Asha")
    pic = io.BytesIO()
    Image.new("RGB", (60, 60), "red").save(pic, "PNG")
    up = lambda name, data: client.post(f"/api/chat/files?name={name}", content=data, headers=h).json()["id"]
    good, bad = up("menu.png", pic.getvalue()), up("broken.pdf", PDF)
    calls = ask_api(monkeypatch, api_error(anthropic.BadRequestError, 400,
                    "messages.0.content.1.document.source.base64.data: The PDF specified was not valid."), "Nice menu.")
    ev = ask(client, h, text="What's good?", file_ids=[good, bad])
    assert ev[-1]["t"] == "error" and "broken.pdf" in ev[-1]["message"] and "menu.png" not in ev[-1]["message"]
    ev = ask(client, h, text="And now?", chat_id=ev[0]["id"])
    assert ev[-1]["t"] == "done"
    kinds = [b["type"] for m in calls[1]["messages"] if isinstance(m["content"], list) for b in m["content"]]
    assert "image" in kinds and "document" not in kinds and "broken.pdf, which couldn't be opened" in json.dumps(calls[1])


def test_a_refused_file_with_no_clue_which_sets_the_newest_aside(client, monkeypatch):
    h, _ = person(client, "Asha")
    up = lambda name: client.post(f"/api/chat/files?name={name}", content=PDF, headers=h).json()["id"]
    calls = ask_api(monkeypatch, "Fine.", api_error(anthropic.APIStatusError, 413, "request too large"), "Still here.")
    cid = ask(client, h, text="one", file_ids=[up("one.pdf")])[0]["id"]
    ev = ask(client, h, text="two", chat_id=cid, file_ids=[up("two.pdf")])
    assert "two.pdf" in ev[-1]["message"]
    ask(client, h, text="three", chat_id=cid)
    docs = [b["title"] for m in calls[2]["messages"] if isinstance(m["content"], list) for b in m["content"] if b["type"] == "document"]
    assert docs == ["one.pdf"]


# ------------------------------------------------------------------ copied places
def test_a_friends_copy_never_shows_up_under_your_link(client):
    asha, asha_id = person(client, "Asha")
    ben, ben_id = person(client, "Ben")
    toit = save(client, asha, "Toit")
    sid = add_source(asha_id, toit)
    col = shared_list(client, asha, ben)
    add(client, asha, col["id"], toit)
    copy = client.post(f"/api/places/{toit}/copy", headers=ben).json()["id"]
    client.patch(f"/api/places/{copy}", json={"note": "Ben's secret"}, headers=ben)
    for link in (client.get(f"/api/links/{sid}", headers=asha).json(), client.get("/api/links", headers=asha).json()[0]):
        assert [p["id"] for p in link["places"]] == [toit] and "secret" not in json.dumps(link)
        assert not set(main._SOURCE_PRIVATE) & set(link)
    with db.session() as c:  # the import page counts and shows only the person's own too
        iid = c.execute("INSERT INTO imports (user_id, kind, status, created_at) VALUES (?, 'links', 'done', ?)",
                        (asha_id, db.now())).lastrowid
        c.execute("UPDATE sources SET import_id = ? WHERE id = ?", (iid, sid))
    imp = client.get(f"/api/imports/{iid}", headers=asha).json()
    assert imp["places"] == 1 and [p["id"] for p in imp["recent"]] == [toit]


def test_friends_never_get_a_screenshot_as_the_picture(client):
    asha, asha_id = person(client, "Asha")
    ben, _ = person(client, "Ben")
    toit = save(client, asha, "Toit")
    t1, t2 = "a" * 24, "b" * 24
    add_source(asha_id, toit, thumb=f"/m/{t1}.jpg")
    add_source(asha_id, toit, kind="screenshot", url=f"screenshot:{t2}", thumb=f"/m/{t2}.jpg")
    col = shared_list(client, asha, ben)
    add(client, asha, col["id"], toit)
    item = lambda h: client.get(f"/api/collections/{col['id']}", headers=h).json()["items"][0]
    assert item(asha)["photo"] == f"http://testserver/m/{t2}.jpg"
    assert item(ben)["photo"] == f"http://testserver/m/{t1}.jpg"
    assert client.get(f"/api/places/{toit}", headers=ben).json()["photo"] == f"http://testserver/m/{t1}.jpg"
    shot, shot_id = save(client, asha, "Only a screenshot", 12.5, 77.1), None
    add_source(asha_id, shot, kind="screenshot", url="screenshot:" + "c" * 24, thumb="/m/" + "c" * 24 + ".jpg")
    add(client, asha, col["id"], shot)
    r = client.get(f"/api/collections/{col['id']}", headers=ben).text
    assert "c" * 24 not in r and t2 not in r


# ------------------------------------------------------------------ deleting an account
def test_places_added_to_someone_elses_list_stay_as_theirs(client):
    asha, asha_id = person(client, "Asha")
    ben, _ = person(client, "Ben")
    col = shared_list(client, asha, ben)
    own = save(client, asha, "Truffles", 12.9716, 77.6010)  # Asha has this one already
    new, same = save(client, ben, "Toit", 12.9791, 77.6408), save(client, ben, "Truffles", 12.9716, 77.6010)
    client.patch(f"/api/places/{new}", json={"note": "private", "liked": True, "visited": True}, headers=ben)
    client.post(f"/api/places/{new}/rate", json={"verdict": "loved"}, headers=ben)
    with db.session() as c:
        c.execute("UPDATE places SET summary = 'Good beer', unsure = 1 WHERE id = ?", (new,))
    add(client, ben, col["id"], new, same)
    before = client.get(f"/api/collections/{col['id']}", headers=asha).json()
    r = client.request("DELETE", "/api/me", headers=ben)
    assert r.status_code < 300, r.text
    after = client.get(f"/api/collections/{col['id']}", headers=asha).json()
    assert [p["name"] for p in after["items"]] == [p["name"] for p in before["items"]] and after["count"] == 2
    got = {p["name"]: p for p in after["items"]}
    assert got["Truffles"]["id"] == own  # not a second copy of what she has
    t = got["Toit"]
    assert (t["note"] or "", t["liked"], t["visited"], t.get("verdict") or "", t["summary"], t["unsure"]) == (
        "", False, False, "", "Good beer", True)
    with db.session() as c:
        assert [r[0] for r in c.execute("SELECT DISTINCT user_id FROM places WHERE id IN (?, ?)", (t["id"], own))] == [asha_id]
        assert {r[0] for r in c.execute("SELECT added_by FROM collection_items WHERE collection_id = ?", (col["id"],))} == {asha_id}


# ------------------------------------------------------------------ lists
def test_a_shared_list_says_who_added_each_place(client):
    asha, asha_id = person(client, "Asha")
    ben, ben_id = person(client, "Ben")
    col = shared_list(client, asha, ben)
    add(client, asha, col["id"], save(client, asha, "Truffles"))
    add(client, ben, col["id"], save(client, ben, "Toit", 12.9791, 77.6408))
    for h in (asha, ben):
        items = client.get(f"/api/collections/{col['id']}", headers=h).json()["items"]
        assert {p["name"]: p["added_by"] for p in items} == {"Truffles": asha_id, "Toit": ben_id}


def test_new_saves_are_never_filed_into_a_list_others_can_see(client):
    asha, asha_id = person(client, "Asha")
    ben, _ = person(client, "Ben")
    col = shared_list(client, asha, ben, title="Bengaluru Eats")
    toit = save(client, asha, "Toit")
    with db.session() as c:
        assert col["id"] not in [x["id"] for x in autolist._owned_lists(c, asha_id)]
        for pick in ({"id": col["id"], "title": "Bengaluru Eats", "emoji": "x"}, {"id": None, "title": "bengaluru eats", "emoji": "x"}):
            cid = autolist.file_into(c, asha_id, pick, [toit])
            assert cid != col["id"]
    assert client.get(f"/api/collections/{col['id']}", headers=asha).json()["count"] == 0


def test_owner_removes_a_member_and_resets_the_invite(client):
    asha, asha_id = person(client, "Asha")
    ben, ben_id = person(client, "Ben")
    cara, cara_id = person(client, "Cara")
    col = shared_list(client, asha, ben, cara)
    url = f"/api/collections/{col['id']}"
    add(client, ben, col["id"], save(client, ben, "Toit"))
    # only the owner
    assert client.delete(f"{url}/members/{cara_id}", headers=ben).status_code in (403, 404)
    assert client.post(f"{url}/invite/reset", headers=ben).status_code in (403, 404)
    assert client.delete(f"{url}/members/{asha_id}", headers=asha).status_code == 400
    r = client.delete(f"{url}/members/{ben_id}", headers=asha)
    assert r.status_code == 204 and r.content == b""
    assert client.delete(f"{url}/members/{ben_id}", headers=asha).status_code == 404
    assert client.get(url, headers=ben).status_code == 404
    now = client.get(url, headers=asha).json()
    assert {m["id"] for m in now["members"]} == {asha_id, cara_id} and now["count"] == 1
    # the old link lets no one in any more, the new one does, and Cara is still there
    new = client.post(f"{url}/invite/reset", headers=asha).json()
    assert new["id"] == col["id"] and new["invite_code"] != col["invite_code"]
    assert client.post(f"/api/collections/join/{col['invite_code']}", headers=ben).status_code == 404
    assert client.get(url, headers=cara).status_code == 200
    assert client.post(f"/api/collections/join/{new['invite_code']}", headers=ben).status_code < 300


def test_lists_say_how_many_cities(client):
    h, _ = person(client, "Asha")
    col = shared_list(client, h)
    assert col["city_count"] == 0
    ids = [client.post("/api/places", json={"name": f"P{i}", "lat": 10 + i, "lng": 70, "city": x}, headers=h).json()["id"]
           for i, x in enumerate(["Goa", "Goa", "Pune", "Delhi", "Agra", ""])]
    add(client, h, col["id"], *ids)
    assert client.get(f"/api/collections/{col['id']}", headers=h).json()["city_count"] == 4
    assert client.get("/api/collections", headers=h).json()[0]["city_count"] == 4


# ------------------------------------------------------------------ the server's own record
def test_the_request_log_holds_nothing_personal(client, caplog):
    h, uid = person(client, "Asha")
    col = shared_list(client, h)
    caplog.clear()
    with caplog.at_level(logging.INFO, logger="spotlist.web"):
        client.get("/api/nearby?lat=12.9791&lng=77.6408", headers=h)
        client.get("/api/places/nearby?lat=12.9791&lng=77.6408", headers=h)
        client.get(f"/i/{col['invite_code']}")
        client.get("/api/usernames/asha.travels")
        client.get(f"/api/collections/{col['id']}", headers=h)
        client.get(f"/wp-admin/{col['invite_code']}")
        client.get("/api/health")
    lines = [r.getMessage() for r in caplog.records if r.name == "spotlist.web"]
    text = "\n".join(lines)
    for secret in ("12.97", "77.64", "lat", "?", col["invite_code"], "asha.travels", "testclient", "127.0.0.1", "Bearer"):
        assert secret not in text
    assert any(x.startswith("GET /i/* 200 ") and x.endswith("ms") for x in lines)
    assert any(x.startswith(f"GET /api/collections/{col['id']} 200 ") for x in lines) and "/api/health" not in text
    assert any(x.startswith("GET /wp-admin/... 404 ") for x in lines)


def test_the_real_start_command_keeps_uvicorns_request_log_off():
    with open(os.path.join(os.path.dirname(__file__), "..", "Dockerfile")) as f:
        cmd = next(x for x in f if x.startswith("CMD"))
    assert "--no-access-log" in cmd and "app.main:app" in cmd


def test_crashes_are_logged_and_answered(monkeypatch, caplog):
    monkeypatch.setattr(places, "provider_name", lambda: 1 / 0)
    with caplog.at_level(logging.INFO, logger="spotlist.web"):
        r = TestClient(main.app, raise_server_exceptions=False).get("/api/health")
    assert r.status_code == 500 and "/api/health 500" in caplog.text


@pytest.mark.parametrize("path", ["/docs", "/redoc", "/openapi.json"])
def test_no_public_description_of_the_api(client, path):
    assert client.get(path).status_code == 404


# ------------------------------------------------------------------ what the privacy page promises
def test_copies_of_the_database_are_gone_within_a_week(tmp_path, monkeypatch):
    monkeypatch.setattr(backup, "folder", lambda: str(tmp_path))
    ages = {"spotlist-1.db": 6.95, "spotlist-2.db": 6.5, "spotlist-3.db": 0.5, "spotlist-9.db.part": 0.2}
    for name, days in ages.items():
        (tmp_path / name).write_text("x")
        os.utime(tmp_path / name, (time.time() - days * 86400,) * 2)
    backup.prune()
    assert sorted(p.name for p in tmp_path.iterdir()) == ["spotlist-2.db", "spotlist-3.db"]


def test_deleted_rows_are_wiped_from_the_file():
    with db.session() as c:
        assert c.execute("PRAGMA secure_delete").fetchone()[0] == 1


def test_privacy_page_matches_what_we_keep():
    page = legal.privacy("x@example.com")
    for promise in ("small copy of its cover picture", "cover pictures and screenshots", "about 10 km",
                    "holds no internet addresses", "gone from those copies within 7 days"):
        assert promise in page
    assert "\u2014" not in page


def test_map_searches_get_only_a_rough_position(monkeypatch):
    asked = []
    monkeypatch.setattr(places, "GOOGLE_KEY", "")
    monkeypatch.setattr(places, "_nominatim", lambda path, params: asked.append(params) or [])
    places.search("toit", near=(12.97913, 77.64082))
    assert asked and "12.979" not in json.dumps(asked) and "77.640" not in json.dumps(asked)


# ------------------------------------------------------------------ speed
def test_lookups_by_link_and_by_place_use_an_index():
    with db.session() as c:
        for q in ("SELECT * FROM place_sources WHERE source_id = 1", "SELECT * FROM collection_items WHERE place_id = 1"):
            plan = " ".join(r["detail"] for r in c.execute("EXPLAIN QUERY PLAN " + q))
            assert "USING" in plan and "INDEX" in plan and "SCAN" not in plan


def test_pictures_are_shrunk_away_from_the_thread_that_answers_everyone(client, monkeypatch):
    import threading
    h, _ = person(client, "Asha")
    seen = {}

    async def loop_thread(request, *a):
        seen["loop"] = threading.current_thread().name
        return await real_body(request, *a)
    monkeypatch.setenv("ANTHROPIC_API_KEY", "test")
    real_body = main._read_body
    monkeypatch.setattr(main, "_read_body", loop_thread)
    for module, fn in ((importer, "add_screenshot"), (chat, "store_file")):
        real = getattr(module, fn)
        monkeypatch.setattr(module, fn, lambda *a, _r=real, _f=fn: seen.update({_f: threading.current_thread().name}) or _r(*a))
    pic = io.BytesIO()
    Image.new("RGB", (400, 700), "blue").save(pic, "PNG")
    r = client.post("/api/imports/screenshots", content=pic.getvalue(), headers=h)
    assert r.status_code < 300, r.text
    assert seen["add_screenshot"] != seen["loop"]
    assert client.post("/api/chat/files?name=a.png", content=pic.getvalue(), headers=h).status_code < 300
    assert seen["store_file"] != seen["loop"]
