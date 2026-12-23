"""The share sheet's key: an iPhone share extension can't read the app's sign-in, so it saves links with a key the
app registered. The key only adds links, says nothing about the account, and dies with the sign-in behind it."""
import os
import tempfile

os.environ.setdefault("SPOTLIST_DB", os.path.join(tempfile.mkdtemp(), "test.db"))
os.environ["SPOTLIST_IMPORT_WORKER"] = "0"

import uuid

import pytest
from fastapi.testclient import TestClient

from app import account, db, main


@pytest.fixture(autouse=True)
def no_reading(monkeypatch):
    for k in ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "APIFY_TOKEN"):
        monkeypatch.delenv(k, raising=False)

    def done(sid, *a, **k):  # reading a link is tested elsewhere; here it just finishes
        with db.session() as c:
            uid = c.execute("SELECT user_id FROM sources WHERE id = ?", (sid,)).fetchone()[0]
            pid = c.execute("INSERT INTO places (user_id, name, created_at) VALUES (?, 'Toit', ?)", (uid, db.now())).lastrowid
            c.execute("INSERT INTO place_sources (place_id, source_id) VALUES (?, ?)", (pid, sid))
            c.execute("UPDATE sources SET status = 'done' WHERE id = ?", (sid,))
    monkeypatch.setattr(main, "process_source", done)


@pytest.fixture()
def client():
    return TestClient(main.app)


def person(client, name="Asha"):
    r = client.post("/api/auth/register", json={"display_name": name})
    return {"Authorization": f"Bearer {r.json()['token']}"}


def share(client, key, url="Look at this https://www.instagram.com/reel/Cx1/?igsh=abc", ip="10.9.0.1"):
    return client.post("/api/share", json={"url": url}, headers={"X-Share-Key": key, "X-Real-IP": ip})


def test_a_registered_key_saves_links_and_says_nothing_else(client):
    h = person(client)
    key = str(uuid.uuid4()).upper()
    assert share(client, key).status_code == 401                    # not set up yet: the extension opens the app
    assert client.put("/api/me/share-key", json={"key": key}, headers=h).status_code == 204
    r = share(client, key)
    assert r.status_code == 202 and r.json() == {"saving": True, "already_saved": False}
    links = client.get("/api/links", headers=h).json()
    assert [l["url"] for l in links] == ["https://www.instagram.com/reel/Cx1/"]
    # the same reel again (a new ?igsh= each time) is the save already made
    assert share(client, key, "https://www.instagram.com/reel/Cx1/?igsh=zzz").json()["already_saved"] is True
    assert len(client.get("/api/links", headers=h).json()) == 1
    assert share(client, key, "no link here").status_code == 422
    # only a hash is kept
    with db.session() as c:
        assert c.execute("SELECT COUNT(*) FROM share_keys WHERE key_hash = ?", (key,)).fetchone()[0] == 0


def test_the_key_dies_with_its_sign_in(client):
    h = person(client)
    key = str(uuid.uuid4())
    client.put("/api/me/share-key", json={"key": key}, headers=h)
    assert share(client, key).status_code == 202
    client.post("/api/auth/signout", headers=h)
    assert share(client, key, ip="10.9.0.2").status_code == 401
    with db.session() as c:  # and the dead key is cleared away
        assert c.execute("SELECT COUNT(*) FROM share_keys WHERE key_hash = ?", (main._key_hash(key),)).fetchone()[0] == 0


def test_the_key_follows_whoever_signs_in_on_that_phone_and_goes_with_the_account(client):
    a, b = person(client, "Asha"), person(client, "Ben")
    key = str(uuid.uuid4())
    client.put("/api/me/share-key", json={"key": key}, headers=a)
    client.put("/api/me/share-key", json={"key": key}, headers=b)
    share(client, key)
    assert client.get("/api/links", headers=a).json() == []
    assert len(client.get("/api/links", headers=b).json()) == 1
    # registering again from the same sign-in replaces its old key
    key2 = str(uuid.uuid4())
    client.put("/api/me/share-key", json={"key": key2}, headers=b)
    assert share(client, key, ip="10.9.0.3").status_code == 401
    assert share(client, key2, "https://www.instagram.com/reel/Other/").status_code == 202
    client.delete("/api/me", headers=b)
    assert share(client, key2, ip="10.9.0.4").status_code == 401


def test_short_keys_and_guessing(client, monkeypatch):
    h = person(client)
    assert client.put("/api/me/share-key", json={"key": "short"}, headers=h).status_code == 422
    assert client.put("/api/me/share-key", json={"key": str(uuid.uuid4())}).status_code == 401   # needs a sign-in
    assert share(client, "").status_code == 401
    monkeypatch.setitem(account.LIMITS, "share_key_ip", (3, 3600.0))
    codes = [share(client, str(uuid.uuid4()), ip="10.9.9.9").status_code for _ in range(5)]
    assert codes == [401, 401, 401, 429, 429]
    assert share(client, str(uuid.uuid4()), ip="10.9.9.8").status_code == 401   # another address isn't held up
