import os
import sqlite3
import tempfile

os.environ.setdefault("SPOTLIST_DB", os.path.join(tempfile.mkdtemp(), "test.db"))

import pytest
from fastapi.testclient import TestClient

from app import account, backup, db, main


@pytest.fixture()
def client():
    return TestClient(main.app)


def register(client, name="Asha", ip="10.0.0.1"):
    r = client.post("/api/auth/register", json={"display_name": name}, headers={"X-Real-IP": ip})
    assert r.status_code == 200, r.text
    return r.json()["token"]


def h(token):
    return {"Authorization": f"Bearer {token}"}


def fresh_name(prefix="u"):
    return f"{prefix}{os.urandom(4).hex()}"


def test_password_hash_round_trip():
    stored = account.hash_password("correct horse")
    assert stored.startswith("scrypt$") and "correct horse" not in stored
    assert account.check_password("correct horse", stored)
    assert not account.check_password("correct hors", stored)
    assert not account.check_password("anything", None)
    assert not account.check_password("anything", "garbage")


def test_password_rules():
    assert account.password_problem("short") is not None
    assert account.password_problem("aaaaaaaaaa") is not None  # too few different characters
    assert account.password_problem("x" * 129) is not None
    assert account.password_problem("sunset-walks-9") is None


def test_set_password_needs_a_username_and_then_signs_in(client):
    tok = register(client)
    r = client.post("/api/me/password", json={"password": "sunset-walks-9"}, headers=h(tok))
    assert r.status_code == 400 and "email" in r.json()["detail"]
    name = fresh_name()
    r = client.post("/api/me/password", json={"password": "sunset-walks-9", "username": name}, headers=h(tok))
    assert r.status_code == 200 and r.json()["has_password"] is True and r.json()["username"] == name
    assert client.get("/api/me", headers=h(tok)).json()["has_password"] is True

    # a new phone: sign in with the username (any case, with or without @)
    r = client.post("/api/auth/login", json={"username": f"@{name.upper()}", "password": "sunset-walks-9"})
    assert r.status_code == 200
    phone2 = r.json()["token"]
    assert phone2 != tok and r.json()["username"] == name
    assert client.get("/api/me", headers=h(phone2)).status_code == 200
    assert client.get("/api/me", headers=h(tok)).status_code == 200  # the first phone stays signed in


def test_wrong_password_and_unknown_user_look_the_same(client):
    tok = register(client)
    name = fresh_name()
    client.post("/api/me/password", json={"password": "sunset-walks-9", "username": name}, headers=h(tok))
    a = client.post("/api/auth/login", json={"username": name, "password": "nope-nope-1"})
    b = client.post("/api/auth/login", json={"username": fresh_name("ghost"), "password": "nope-nope-1"})
    assert a.status_code == b.status_code == 401 and a.json() == b.json()


def test_sign_in_attempts_are_limited_per_username(client):
    tok = register(client)
    name = fresh_name()
    client.post("/api/me/password", json={"password": "sunset-walks-9", "username": name}, headers=h(tok))
    for i in range(10):
        r = client.post("/api/auth/login", json={"username": name, "password": f"wrong-{i}-xyz"},
                        headers={"X-Real-IP": f"10.9.{i}.1"})
        assert r.status_code == 401
    # even the right password waits now, from any address
    r = client.post("/api/auth/login", json={"username": name, "password": "sunset-walks-9"},
                    headers={"X-Real-IP": "10.9.99.1"})
    assert r.status_code == 429


def test_sign_out_ends_only_that_phone(client):
    tok = register(client)
    name = fresh_name()
    client.post("/api/me/password", json={"password": "sunset-walks-9", "username": name}, headers=h(tok))
    p2 = client.post("/api/auth/login", json={"username": name, "password": "sunset-walks-9"}).json()["token"]
    assert client.post("/api/auth/signout", headers=h(p2)).status_code == 204
    assert client.get("/api/me", headers=h(p2)).status_code == 401
    assert client.get("/api/me", headers=h(tok)).status_code == 200
    # the account's first token can be signed out too
    assert client.post("/api/auth/signout", headers=h(tok)).status_code == 204
    assert client.get("/api/me", headers=h(tok)).status_code == 401
    assert client.post("/api/auth/login", json={"username": name, "password": "sunset-walks-9"}).status_code == 200


def test_changing_the_password_needs_the_old_one_and_signs_out_other_phones(client):
    tok = register(client)
    name = fresh_name()
    client.post("/api/me/password", json={"password": "sunset-walks-9", "username": name}, headers=h(tok))
    p2 = client.post("/api/auth/login", json={"username": name, "password": "sunset-walks-9"}).json()["token"]
    r = client.post("/api/me/password", json={"password": "beach-days-22"}, headers=h(p2))
    assert r.status_code == 403
    r = client.post("/api/me/password", json={"password": "beach-days-22", "current_password": "sunset-walks-9"},
                    headers=h(p2))
    assert r.status_code == 200
    assert client.get("/api/me", headers=h(p2)).status_code == 200   # the phone that changed it
    assert client.get("/api/me", headers=h(tok)).status_code == 401  # every other phone
    assert client.post("/api/auth/login", json={"username": name, "password": "sunset-walks-9"}).status_code == 401
    assert client.post("/api/auth/login", json={"username": name, "password": "beach-days-22"}).status_code == 200


def test_sign_ups_are_limited_per_network(client, monkeypatch):
    monkeypatch.setitem(account.LIMITS, "register_hour", (3, 3600.0))
    for i in range(3):
        register(client, f"Bot {i}", ip="10.66.0.1")
    r = client.post("/api/auth/register", json={"display_name": "Bot 4"}, headers={"X-Real-IP": "10.66.0.1"})
    assert r.status_code == 429 and "network" in r.json()["detail"]
    register(client, "Someone else", ip="10.66.0.2")  # other networks are unaffected
    with db.session() as c:
        keys = [r["key"] for r in c.execute("SELECT key FROM rate_events")]
    assert keys and not any("10.66" in k for k in keys)  # only hashes are stored


def test_delete_account_on_the_web(client):
    assert "Delete my account" in client.get("/account/delete").text
    tok = register(client)
    name = fresh_name()
    client.post("/api/me/password", json={"password": "sunset-walks-9", "username": name}, headers=h(tok))
    r = client.post("/account/delete", data={"username": name, "password": "wrong-pass-1"})
    assert r.status_code == 401 and "don&#x27;t match" in r.text and name in r.text
    assert client.get("/api/me", headers=h(tok)).status_code == 200
    r = client.post("/account/delete", data={"username": name, "password": "sunset-walks-9"})
    assert r.status_code == 200 and "deleted" in r.text
    assert client.get("/api/me", headers=h(tok)).status_code == 401
    assert r.headers["cache-control"] == "no-store"


def test_privacy_page_names_who_gets_what(client, monkeypatch):
    text = client.get("/privacy").text
    for must in ("Anthropic", "Apify", "Nominatim", "OpenStreetMap", "Railway", "/account/delete", "18 and over",
                 "your saves with their notes"):
        assert must in text, must
    assert "never your name or your other saves" not in text  # the old promise Ask Spotlist broke
    assert "Questions" not in text  # no contact section until an address is configured
    monkeypatch.setattr(main, "CONTACT_EMAIL", "hello@example.com")
    assert "mailto:hello@example.com" in client.get("/privacy").text


def test_backup_writes_a_checked_copy_and_keeps_the_newest(monkeypatch, tmp_path):
    src = tmp_path / "live.db"
    with sqlite3.connect(src) as c:
        c.execute("CREATE TABLE t (x)")
        c.execute("INSERT INTO t VALUES (42)")
    monkeypatch.setattr(db, "DB_PATH", str(src))
    monkeypatch.setattr(backup, "KEEP", 2)
    made = []
    for i in range(3):
        monkeypatch.setattr(backup.time, "gmtime", lambda *_a, i=i: (2026, 12, 14, 3, 0, i, 0, 348, 0))
        made.append(backup.make_copy())
    assert all(made)
    left = backup.copies()
    assert [os.path.basename(p) for p in left] == [os.path.basename(made[1]), os.path.basename(made[2])]
    with sqlite3.connect(left[-1]) as c:
        assert c.execute("SELECT x FROM t").fetchone()[0] == 42
    assert backup.last_age_hours() is not None
