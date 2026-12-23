"""Terms, blocking, reporting, and the page where reports are acted on. Google Play asks for all of these."""
import json
import os
import re
import tempfile

os.environ.setdefault("SPOTLIST_DB", os.path.join(tempfile.mkdtemp(), "test.db"))
os.environ["SPOTLIST_IMPORT_WORKER"] = "0"

import pytest
from fastapi.testclient import TestClient

from app import admin, db, legal, main, safety

PASSWORD = "correct horse 9"


@pytest.fixture(autouse=True)
def quiet(monkeypatch):
    for k in ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "APIFY_TOKEN", "SPOTLIST_ADMINS", "RESEND_API_KEY",
              "SPOTLIST_PLAY_URL"):
        monkeypatch.delenv(k, raising=False)
    with db.session() as c:  # the limits count per network, and every test comes from the same one
        c.execute("DELETE FROM rate_events")
        c.execute("DELETE FROM reports")


@pytest.fixture()
def client():
    return TestClient(main.app)


def person(client, name, username=None, **extra):
    r = client.post("/api/auth/register", json={"display_name": name, **extra})
    h = {"Authorization": f"Bearer {r.json()['token']}"}
    if username:
        assert client.patch("/api/me", json={"username": username}, headers=h).status_code == 200
    return h, r.json()["id"]


def save(client, h, name, city="Bengaluru"):
    r = client.post("/api/places", json={"name": name, "lat": 12.97, "lng": 77.59, "city": city, "country": "India",
                                          "primary_type": "restaurant"}, headers=h)
    return r.json()["id"]


def code_of(client, h):
    return client.get("/api/friends", headers=h).json()["code"]


def befriend(client, a, b):
    assert client.post(f"/api/friends/code/{code_of(client, b)}", headers=a).status_code == 200


def new_list(client, h, title, *pids):
    d = client.post("/api/collections", json={"title": title}, headers=h).json()
    if pids:
        client.post(f"/api/collections/{d['id']}/items", json={"place_ids": list(pids)}, headers=h)
    return d["id"], d["invite_code"]


def reports():
    with db.session() as c:
        return [dict(r) for r in c.execute("SELECT * FROM reports ORDER BY id")]


# ------------------------------------------------------------------ the terms
def test_agreeing_to_the_terms_is_kept_with_the_account(client):
    old, _ = person(client, "Old app")  # versions before 1.3 don't ask
    assert client.get("/api/me", headers=old).json()["terms_ok"] is False
    assert client.get("/api/places", headers=old).status_code == 200  # and carry on working
    assert client.post("/api/me/terms", headers=old).json()["terms_ok"] is True
    assert client.get("/api/me", headers=old).json()["terms_ok"] is True
    new, uid = person(client, "New app", accept_terms=True)
    assert client.get("/api/me", headers=new).json()["terms_ok"] is True
    with db.session() as c:
        assert c.execute("SELECT terms_at FROM users WHERE id = ?", (uid,)).fetchone()[0]
    r = client.post("/api/auth/signup", json={"display_name": "Mail", "email": "terms@example.com", "password": PASSWORD,
                                              "accept_terms": True})
    assert r.json()["terms_ok"] is True


def test_new_terms_are_asked_about_again(client, monkeypatch):
    h, _ = person(client, "Asha", accept_terms=True)
    monkeypatch.setattr(safety, "TERMS_VERSION", "2030-01-01")
    assert client.get("/api/me", headers=h).json()["terms_ok"] is False


def test_the_public_pages_say_what_the_stores_ask_for(client, monkeypatch):
    monkeypatch.setattr(main, "CONTACT_EMAIL", "hello@example.com")
    terms = client.get("/terms").text
    for must in ("18 or older", "sexualises, exploits or endangers a child", "harassment", "hate", "report", "block",
                 "suspend", "hello@example.com", "permission"):
        assert must in terms, must
    child = client.get("/child-safety").text
    for must in ("Spotlist", "child sexual abuse", "Report", "hello@example.com", "authorities"):
        assert must in child, must
    gone = client.get("/account/delete").text
    for must in ("Spotlist account", "What is deleted", "What stays", "mailto:hello@example.com", "within 30 days"):
        assert must in gone, must
    privacy = client.get("/privacy").text
    for must in ("aged 18 and over", "who you blocked", "keep a report for a year", "encrypted connection"):
        assert must in privacy, must
    for page in (terms, child, gone, privacy):
        assert "\u2014" not in page and "gradient" not in page
        for link in ("/privacy", "/terms", "/help", "/child-safety", "/account/delete"):
            assert f'href="{link}"' in page


# ------------------------------------------------------------------ blocking
def test_blocking_ends_everything_between_two_people(client):
    asha, asha_id = person(client, "Asha", "asha_b")
    ben, ben_id = person(client, "Ben", "ben_b")
    befriend(client, asha, ben)
    pid = save(client, ben, "Ben's cafe")
    mine, code = new_list(client, asha, "Asha's list")
    theirs, their_code = new_list(client, ben, "Ben's list")
    assert client.post(f"/api/collections/join/{code}", headers=ben).status_code == 200
    assert client.post(f"/api/collections/join/{their_code}", headers=asha).status_code == 200

    assert client.put(f"/api/blocks/{ben_id}", headers=asha).status_code == 204
    assert [b["display_name"] for b in client.get("/api/blocks", headers=asha).json()] == ["Ben"]
    assert client.get("/api/blocks", headers=ben).json() == []  # and isn't told
    for h in (asha, ben):
        assert client.get("/api/friends", headers=h).json()["friends"] == []
        assert client.get("/api/feed", headers=h).json() == []
    assert client.get(f"/api/friends/{ben_id}/places", headers=asha).status_code == 404
    assert client.get(f"/api/places/{pid}", headers=asha).status_code == 404
    assert client.get(f"/api/collections/{mine}", headers=ben).status_code == 404
    assert client.get(f"/api/collections/{theirs}", headers=asha).status_code == 404

    # to Ben, Asha looks like nobody; Asha is told what's in the way
    assert client.post("/api/friends/request", json={"username": "asha_b"}, headers=ben).status_code == 404
    assert client.post(f"/api/friends/code/{code_of(client, asha)}", headers=ben).status_code == 404
    assert client.post(f"/api/collections/join/{code}", headers=ben).status_code == 404
    for r in (client.post("/api/friends/request", json={"username": "ben_b"}, headers=asha),
              client.post(f"/api/friends/code/{code_of(client, ben)}", headers=asha),
              client.post(f"/api/collections/join/{their_code}", headers=asha)):
        assert r.status_code == 409 and "Unblock" in r.json()["detail"]

    assert client.delete(f"/api/blocks/{ben_id}", headers=asha).status_code == 204
    assert client.post("/api/friends/request", json={"username": "asha_b"}, headers=ben).json()["status"] == "sent"


def test_a_blocked_person_disappears_from_a_list_somebody_else_shares(client):
    owner, _ = person(client, "Owner")
    asha, _ = person(client, "Asha")
    ben, ben_id = person(client, "Ben")
    cid, code = new_list(client, owner, "Trip", save(client, owner, "One"))
    for h, name in ((asha, "Two"), (ben, "Three")):
        client.post(f"/api/collections/join/{code}", headers=h)
        client.post(f"/api/collections/{cid}/items", json={"place_ids": [save(client, h, name)]}, headers=h)
    client.put(f"/api/blocks/{ben_id}", headers=asha)
    seen = client.get(f"/api/collections/{cid}", headers=asha).json()
    assert {i["name"] for i in seen["items"]} == {"One", "Two"} and seen["count"] == 2
    assert [m["display_name"] for m in seen["members"]] == ["Owner", "Asha"]
    assert client.get(f"/api/collections/{cid}", headers=owner).json()["count"] == 3  # nobody else is affected


def test_strangers_cannot_be_blocked_or_reported_by_number(client):
    asha, asha_id = person(client, "Asha")
    _, stranger = person(client, "Stranger")
    assert client.put(f"/api/blocks/{stranger}", headers=asha).status_code == 404
    assert client.put(f"/api/blocks/{asha_id}", headers=asha).status_code == 409
    r = client.post("/api/reports", json={"kind": "person", "id": stranger, "reason": "spam"}, headers=asha)
    assert r.status_code == 404 and reports() == []


# ------------------------------------------------------------------ reporting
def test_everything_people_share_can_be_reported(client):
    asha, _ = person(client, "Asha")
    ben, ben_id = person(client, "Ben", "ben_r")
    befriend(client, asha, ben)
    pid = save(client, ben, "Rude name")
    cid, code = new_list(client, ben, "Rude list", pid)
    client.post(f"/api/collections/join/{code}", headers=asha)
    vote = client.post("/api/polls", json={"title": "Where?", "place_ids": [save(client, asha, "A"), save(client, asha, "B")]},
                       headers=asha).json()
    client.post(f"/v/{vote['code']}/vote", json={"token": "x" * 24, "name": "Rude voter", "choices": [0]})
    with db.session() as c:
        uid = client.get("/api/me", headers=asha).json()["id"]
        chat = c.execute("INSERT INTO chats (user_id, title, created_at, updated_at) VALUES (?,?,1,1)", (uid, "x")).lastrowid
        c.execute("INSERT INTO chat_messages (chat_id, role, text, created_at) VALUES (?,'user','My question',1)", (chat,))
        answer = c.execute("INSERT INTO chat_messages (chat_id, role, text, created_at) VALUES (?,'assistant','Bad answer',2)",
                           (chat,)).lastrowid
    for kind, i in (("person", ben_id), ("place", pid), ("list", cid), ("vote", vote["id"]), ("answer", answer)):
        r = client.post("/api/reports", json={"kind": kind, "id": i, "reason": "abuse", "note": " look "}, headers=asha)
        assert r.status_code == 201, (kind, r.text)
    got = {r["kind"]: (r, json.loads(r["snapshot"])) for r in reports()}
    assert len(got) == 5 and got["person"][0]["note"] == "look"
    assert got["person"][0]["person_id"] == got["place"][0]["person_id"] == got["list"][0]["person_id"] == ben_id
    assert got["place"][1]["title"] == "Rude name" and got["list"][1]["items"] == ["Rude name"]
    assert "Rude voter" in got["vote"][1]["names"]
    assert got["answer"][1] == {"question": "My question", "text": "Bad answer"} and got["answer"][0]["person_id"] is None
    # somebody else's answer, my own place, and a reason that isn't one
    assert client.post("/api/reports", json={"kind": "answer", "id": answer, "reason": "wrong"}, headers=ben).status_code == 404
    assert client.post("/api/reports", json={"kind": "place", "id": pid, "reason": "spam"}, headers=ben).status_code == 409
    assert client.post("/api/reports", json={"kind": "place", "id": pid, "reason": "nope"}, headers=asha).status_code == 422
    # the same thing twice is one report
    client.post("/api/reports", json={"kind": "place", "id": pid, "reason": "spam"}, headers=asha)
    assert len(reports()) == 5


def test_a_report_never_holds_private_notes(client):
    asha, _ = person(client, "Asha")
    ben, _ = person(client, "Ben")
    befriend(client, asha, ben)
    pid = save(client, ben, "Cafe")
    client.patch(f"/api/places/{pid}", json={"note": "my secret"}, headers=ben)
    client.post("/api/reports", json={"kind": "place", "id": pid, "reason": "spam"}, headers=asha)
    assert "my secret" not in reports()[0]["snapshot"]


def test_reports_are_limited_per_day(client, monkeypatch):
    monkeypatch.setitem(main.account.LIMITS, "report_user", (2, 86400.0))
    asha, _ = person(client, "Asha")
    ben, ben_id = person(client, "Ben")
    befriend(client, asha, ben)
    send = lambda: client.post("/api/reports", json={"kind": "person", "id": ben_id, "reason": "spam"}, headers=asha)  # noqa: E731
    assert [send().status_code for _ in range(3)] == [201, 201, 429]


def test_shared_pages_can_be_reported_without_the_app(client):
    asha, _ = person(client, "Asha <b>")
    cid, code = new_list(client, asha, "Trip")
    vote = client.post("/api/polls", json={"title": "Where?", "place_ids": [save(client, asha, "A"), save(client, asha, "B")]},
                       headers=asha).json()
    for what, c_, kind in (("i", code, "list"), ("v", vote["code"], "vote"), ("f", code_of(client, asha), "person")):
        assert f'href="/report/{what}/{c_}"' in client.get(f"/{what}/{c_}").text
        assert client.get(f"/report/{what}/{c_}").status_code == 200
        assert client.post(f"/report/{what}/{c_}", data={"note": "hm"}).status_code == 400
        r = client.post(f"/report/{what}/{c_}", data={"reason": "spam", "note": "<script>"})
        assert r.status_code == 200 and "Thank you" in r.text
        last = reports()[-1]
        assert last["kind"] == kind and last["reporter_id"] is None and last["note"] == "<script>"
    assert client.get("/report/v/nothere12345").status_code == 404
    assert client.get("/report/zz/abc").status_code == 404
    assert "/terms" in client.get(f"/v/{vote['code']}").text


def test_settled_reports_go_after_a_year_and_open_ones_wait(client):
    with db.session() as c:
        for handled in (None, 5.0):
            c.execute("INSERT INTO reports (kind, target_id, reason, snapshot, created_at, handled_at) "
                      "VALUES ('place', 1, 'spam', '{}', 1, ?)", (handled,))
        safety.prune(c)
        assert [r["handled_at"] for r in c.execute("SELECT handled_at FROM reports")] == [None]


# ------------------------------------------------------------------ acting on reports
def an_admin(client, monkeypatch, name="boss_1"):
    h, uid = person(client, "Boss")
    assert client.post("/api/me/password", json={"username": name, "password": PASSWORD}, headers=h).status_code == 200
    monkeypatch.setenv("SPOTLIST_ADMINS", f"@{name.upper()}, someone.else")
    web = TestClient(main.app, base_url="https://testserver")
    r = web.post("/admin/signin", data={"username": name, "password": PASSWORD}, follow_redirects=False)
    assert r.status_code == 303, r.text
    assert "HttpOnly" in r.headers["set-cookie"] and "Secure" in r.headers["set-cookie"]
    assert "samesite=strict" in r.headers["set-cookie"].lower()
    return web, h, uid


def key_of(page):
    return re.search(r'name="key" value="([0-9a-f]+)"', page).group(1)


def test_only_named_people_get_in(client, monkeypatch):
    assert "SPOTLIST_ADMINS" in client.get("/admin").text  # nobody yet
    h, _ = person(client, "Nobody")
    client.post("/api/me/password", json={"username": "nobody_1", "password": PASSWORD}, headers=h)
    monkeypatch.setenv("SPOTLIST_ADMINS", "boss_0, taken@example.com")
    r = client.post("/admin/signin", data={"username": "nobody_1", "password": PASSWORD})
    assert r.status_code == 403 and "set-cookie" not in r.headers
    assert client.post("/admin/act", data={"do": "remove", "report": "1"}).status_code == 403
    assert "Sign in" in client.get("/admin", headers={"Cookie": "spotlist_admin=1.99999999999.abc"}).text
    # a name on the list can't be snapped up, and an unconfirmed email doesn't count
    assert client.patch("/api/me", json={"username": "boss_0"}, headers=h).status_code == 409
    assert client.get("/api/usernames/Boss_0").json() == {"available": False}
    client.post("/api/auth/signup", json={"display_name": "Sneaky", "email": "taken@example.com", "password": PASSWORD})
    assert client.post("/admin/signin", data={"username": "taken@example.com", "password": PASSWORD}).status_code == 403


def test_reports_can_be_dismissed_removed_or_end_in_a_suspension(client, monkeypatch):
    web, _, _ = an_admin(client, monkeypatch, "boss_2")
    asha, _ = person(client, "Asha")
    ben, ben_id = person(client, "Ben <i>", "ben_s")
    befriend(client, asha, ben)
    pid = save(client, ben, "Rude place")
    cid, code = new_list(client, ben, "Shared", pid)
    client.post(f"/api/collections/join/{code}", headers=asha)
    friend_link = f"/f/{code_of(client, ben)}"
    assert client.get(friend_link).status_code == 200
    for kind, i in (("place", pid), ("list", cid), ("person", ben_id)):
        client.post("/api/reports", json={"kind": kind, "id": i, "reason": "abuse", "note": "<b>x</b>"}, headers=asha)
    page = web.get("/admin")
    assert "Rude place" in page.text and "Ben &lt;i&gt;" in page.text and "<b>x</b>" not in page.text
    assert "frame-ancestors 'none'" in page.headers["content-security-policy"]
    key = key_of(page.text)
    ids = {r["kind"]: r["id"] for r in reports()}
    # another website can't press the buttons
    assert web.post("/admin/act", data={"do": "remove", "report": ids["place"]}).status_code == 403
    assert client.get(f"/api/places/{pid}", headers=ben).status_code == 200

    assert "Settled" in web.post("/admin/act", data={"key": key, "do": "dismiss", "report": ids["list"]}).text
    assert client.get(f"/api/collections/{cid}", headers=ben).status_code == 200
    assert "Removed" in web.post("/admin/act", data={"key": key, "do": "remove", "report": ids["place"]}).text
    assert client.get(f"/api/places/{pid}", headers=ben).status_code == 404
    assert "already settled" in web.post("/admin/act", data={"key": key, "do": "remove", "report": ids["place"]}).text

    assert "Suspended" in web.post("/admin/act", data={"key": key, "do": "suspend", "report": ids["person"]}).text
    r = client.get("/api/places", headers=ben)
    assert r.status_code == 403 and "suspended" in r.json()["detail"]
    assert client.get(f"/i/{code}").status_code == 404 and client.get(friend_link).status_code == 404
    assert client.get("/api/feed", headers=asha).json() == []
    assert client.get("/api/friends", headers=asha).json()["friends"][0]["places"] == 0
    assert "Ben" not in json.dumps(client.get(f"/api/collections/{cid}", headers=asha).json()["members"])

    assert "again" in web.post("/admin/lift", data={"key": key, "person": ben_id}).text
    assert client.get("/api/places", headers=ben).status_code == 200 and client.get(friend_link).status_code == 200


def test_a_suspended_person_can_still_delete_their_account(client):
    h, uid = person(client, "Ben")
    client.post("/api/me/password", json={"username": "ben_gone", "password": PASSWORD}, headers=h)
    with db.session() as c:
        safety.suspend(c, uid)
    r = client.post("/api/auth/login", json={"username": "ben_gone", "password": PASSWORD})
    assert r.status_code == 403 and "suspended" in r.json()["detail"]
    assert client.delete("/api/me", headers=h).status_code == 204
    with db.session() as c:
        assert not c.execute("SELECT 1 FROM users WHERE id = ?", (uid,)).fetchone()


def test_resetting_a_name_leaves_a_way_to_sign_in(client, monkeypatch):
    web, _, _ = an_admin(client, monkeypatch, "boss_3")
    asha, _ = person(client, "Asha")
    ben, ben_id = person(client, "Rude", "rude_name")
    befriend(client, asha, ben)
    client.post("/api/reports", json={"kind": "person", "id": ben_id, "reason": "abuse"}, headers=asha)
    key = key_of(web.get("/admin").text)
    web.post("/admin/act", data={"key": key, "do": "remove", "report": reports()[0]["id"]})
    me = client.get("/api/me", headers=ben).json()
    assert me["display_name"] == "Friend" and me["username"] and me["username"] != "rude_name"


def test_a_new_password_ends_the_admin_sign_in(client, monkeypatch):
    web, h, uid = an_admin(client, monkeypatch, "boss_4")
    assert "Nothing waiting" in web.get("/admin").text
    client.post("/api/me/password", json={"password": "another one 7", "current_password": PASSWORD}, headers=h)
    assert "Sign in" in web.get("/admin").text


def test_deleting_an_account_keeps_the_report_but_not_the_link_to_it(client):
    asha, _ = person(client, "Asha")
    ben, ben_id = person(client, "Ben")
    befriend(client, asha, ben)
    client.post("/api/reports", json={"kind": "person", "id": ben_id, "reason": "abuse"}, headers=asha)
    client.delete("/api/me", headers=asha)
    client.delete("/api/me", headers=ben)
    r = reports()[0]
    assert r["reporter_id"] is None and r["person_id"] is None


def test_shared_pages_point_to_the_store_once_there_is_one(client, monkeypatch):
    h, _ = person(client, "Asha")
    page = lambda: client.get(f"/f/{code_of(client, h)}").text  # noqa: E731
    assert "invite-only" in page()
    monkeypatch.setenv("SPOTLIST_PLAY_URL", "https://play.google.com/store/apps/details?id=app.spotlist.spotlist")
    assert "Google Play" in page() and "invite-only" not in page()
    monkeypatch.setenv("SPOTLIST_PLAY_URL", "https://evil.example/app")
    assert "evil" not in page()
