"""Email accounts, Google sign-in and emailed codes."""
import time

import jwt
import pytest
from cryptography.hazmat.primitives.asymmetric import rsa
from fastapi.testclient import TestClient

from app import identity, main
from tests.test_account import fresh_name, h, register

WEB_ID = "web-123.apps.googleusercontent.com"


@pytest.fixture()
def client():
    return TestClient(main.app)


@pytest.fixture()
def google(monkeypatch):
    """Google switched on, with verify_google answering from a dict of token -> claims."""
    monkeypatch.setenv("SPOTLIST_GOOGLE_WEB_CLIENT_ID", WEB_ID)
    tokens = {}
    def fake(tok):
        if tok not in tokens:
            raise identity.GoogleTokenError("Google sign-in didn't go through. Try again.")
        return tokens[tok]
    monkeypatch.setattr(identity, "verify_google", fake)
    return tokens


@pytest.fixture()
def mailbox(monkeypatch):
    monkeypatch.setenv("RESEND_API_KEY", "test-key")
    monkeypatch.setenv("SPOTLIST_MAIL_FROM", "Spotlist <hi@spotlist.test>")
    sent = []
    monkeypatch.setattr(identity, "send_mail", lambda to, subject, text: sent.append((to, subject, text)))
    return sent


def code_in(mail) -> str:
    return mail[2].split("Your code is ")[1][:6]


def email():
    return f"{fresh_name('e')}@Example.com"


def signup(client, addr, password="sunset-walks-9", ip="10.1.0.1"):
    return client.post("/api/auth/signup", headers={"X-Real-IP": ip},
                       json={"display_name": "Mira", "email": addr, "password": password})


def test_sign_up_with_email_then_sign_in_anywhere(client):
    addr = email()
    r = signup(client, addr)
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["email"] == addr.lower() and body["has_password"] and not body["email_verified"]
    assert body["code_sent"] is False  # no mail service in this test
    r = client.post("/api/auth/login", json={"username": f"  {addr.upper()} ", "password": "sunset-walks-9"})
    assert r.status_code == 200 and r.json()["id"] == body["id"]
    assert client.get("/api/me", headers=h(r.json()["token"])).json()["email"] == addr.lower()


def test_sign_up_refuses_bad_input_and_taken_addresses(client):
    assert signup(client, "not-an-email").status_code == 400
    assert signup(client, email(), password="short").status_code == 400
    addr = email()
    assert signup(client, addr).status_code == 200
    r = signup(client, addr.lower())
    assert r.status_code == 409 and "Sign in" in r.json()["detail"]


def test_wrong_email_password_and_unknown_email_look_the_same(client):
    addr = email()
    signup(client, addr)
    a = client.post("/api/auth/login", json={"username": addr, "password": "wrong-wrong-1"})
    b = client.post("/api/auth/login", json={"username": email(), "password": "wrong-wrong-1"})
    assert a.status_code == b.status_code == 401 and a.json() == b.json()


def test_google_creates_an_account_and_signs_back_in(client, google):
    sub, addr = fresh_name("g"), email().lower()
    google["t1"] = {"sub": sub, "email": addr, "email_verified": True, "name": "Ravi Kumar"}
    r = client.post("/api/auth/google", json={"id_token": "t1" * 10}, headers={"X-Real-IP": "10.2.0.1"})
    assert r.status_code == 401  # not a token Google gave us
    google["t1" * 10] = google.pop("t1")
    r = client.post("/api/auth/google", json={"id_token": "t1" * 10}, headers={"X-Real-IP": "10.2.0.1"})
    assert r.status_code == 200, r.text
    first = r.json()
    assert first["created"] and first["google"] and first["email"] == addr and first["email_verified"]
    assert first["display_name"] == "Ravi Kumar" and not first["has_password"]
    r = client.post("/api/auth/google", json={"id_token": "t1" * 10})
    assert r.json()["id"] == first["id"] and not r.json()["created"] and r.json()["token"] != first["token"]


def test_google_takes_over_an_unconfirmed_email_account_safely(client, google):
    addr = email()
    squat = signup(client, addr).json()  # anyone could have typed this address
    google["tok-takeover-1234567"] = {"sub": fresh_name("g"), "email": addr.lower(), "email_verified": True}
    r = client.post("/api/auth/google", json={"id_token": "tok-takeover-1234567"})
    assert r.status_code == 200
    assert r.json()["id"] == squat["id"] and r.json()["password_off"] and not r.json()["has_password"]
    assert client.get("/api/me", headers=h(squat["token"])).status_code == 401  # their phone is signed out
    assert client.post("/api/auth/login", json={"username": addr, "password": "sunset-walks-9"}).status_code == 401
    assert client.get("/api/me", headers=h(r.json()["token"])).json()["email_verified"] is True


def test_google_joins_a_confirmed_email_account_and_keeps_its_password(client, google, mailbox):
    addr = email()
    acct = signup(client, addr).json()
    r = client.post("/api/me/email/verify", json={"code": code_in(mailbox[-1])}, headers=h(acct["token"]))
    assert r.status_code == 200 and r.json()["email_verified"]
    google["tok-join-12345678901"] = {"sub": fresh_name("g"), "email": addr.lower(), "email_verified": True}
    r = client.post("/api/auth/google", json={"id_token": "tok-join-12345678901"})
    assert r.json()["id"] == acct["id"] and not r.json()["password_off"] and r.json()["has_password"]
    assert client.get("/api/me", headers=h(acct["token"])).status_code == 200


def test_google_without_a_confirmed_email_never_joins_by_address(client, google):
    addr = email()
    acct = signup(client, addr).json()
    google["tok-unverified-12345"] = {"sub": fresh_name("g"), "email": addr.lower(), "email_verified": False}
    r = client.post("/api/auth/google", json={"id_token": "tok-unverified-12345"})
    assert r.status_code == 200 and r.json()["created"] and r.json()["id"] != acct["id"]
    assert r.json()["email"] is None


def test_adding_google_to_this_phones_account(client, google):
    tok = register(client)
    addr = email().lower()
    google["tok-link-12345678901"] = {"sub": fresh_name("g"), "email": addr, "email_verified": True}
    r = client.post("/api/auth/google", json={"id_token": "tok-link-12345678901"}, headers=h(tok))
    assert r.status_code == 200 and r.json()["linked"] and r.json()["google"] and r.json()["email"] == addr
    other = register(client)
    r = client.post("/api/auth/google", json={"id_token": "tok-link-12345678901"}, headers=h(other))
    assert r.status_code == 409


def test_google_is_refused_when_not_switched_on(client, monkeypatch):
    monkeypatch.delenv("SPOTLIST_GOOGLE_WEB_CLIENT_ID", raising=False)
    assert client.post("/api/auth/google", json={"id_token": "x" * 40}).status_code == 503
    assert client.get("/api/auth/options").json() == {"google": None, "email_codes": False}


def test_options_tell_the_app_what_to_show(client, monkeypatch, mailbox):
    monkeypatch.setenv("SPOTLIST_GOOGLE_WEB_CLIENT_ID", WEB_ID)
    monkeypatch.setenv("SPOTLIST_GOOGLE_IOS_CLIENT_ID", "ios-9.apps.googleusercontent.com")
    assert client.get("/api/auth/options").json() == {
        "google": {"web_client_id": WEB_ID, "ios_client_id": "ios-9.apps.googleusercontent.com"},
        "email_codes": True}


# ---- the real token check, against a key we made
@pytest.fixture()
def signing_key(monkeypatch):
    monkeypatch.setenv("SPOTLIST_GOOGLE_WEB_CLIENT_ID", WEB_ID)
    key = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    class Keys:
        def get_signing_key_from_jwt(self, token):
            return type("K", (), {"key": key.public_key()})()
    monkeypatch.setattr(identity, "_keys", lambda: Keys())
    return key


def make_token(key, **over):
    now = int(time.time())
    claims = {"iss": "https://accounts.google.com", "aud": WEB_ID, "sub": "1234", "email": "a@b.com",
              "email_verified": True, "iat": now, "exp": now + 600, **over}
    return jwt.encode(claims, key, algorithm="RS256")


def test_verify_google_accepts_a_good_token(signing_key):
    assert identity.verify_google(make_token(signing_key))["sub"] == "1234"


@pytest.mark.parametrize("over", [
    {"aud": "someone-elses-app.apps.googleusercontent.com"},
    {"iss": "https://evil.example.com"},
    {"exp": int(time.time()) - 3600},
])
def test_verify_google_refuses_bad_tokens(signing_key, over):
    with pytest.raises(identity.GoogleTokenError):
        identity.verify_google(make_token(signing_key, **over))


def test_verify_google_refuses_a_token_signed_by_another_key(signing_key):
    other = rsa.generate_private_key(public_exponent=65537, key_size=2048)
    with pytest.raises(identity.GoogleTokenError):
        identity.verify_google(make_token(other))


# ---- emailed codes
def test_reset_password_with_an_emailed_code(client, mailbox):
    addr = email()
    acct = signup(client, addr).json()
    assert len(mailbox) == 1 and "confirm" in mailbox[0][2]
    r = client.post("/api/auth/password/forgot", json={"email": addr}, headers={"X-Real-IP": "10.3.0.1"})
    assert r.json() == {"sent": True} and mailbox[-1][0] == addr.lower()
    code = code_in(mailbox[-1])
    wrong = "000000" if code != "000000" else "111111"
    r = client.post("/api/auth/password/reset", json={"email": addr, "code": wrong, "password": "new-pass-77"})
    assert r.status_code == 400
    r = client.post("/api/auth/password/reset", json={"email": addr, "code": code, "password": "new-pass-77"})
    assert r.status_code == 200 and r.json()["email_verified"]
    assert client.get("/api/me", headers=h(acct["token"])).status_code == 401  # other phones signed out
    assert client.get("/api/me", headers=h(r.json()["token"])).status_code == 200
    assert client.post("/api/auth/login", json={"username": addr, "password": "new-pass-77"}).status_code == 200
    r = client.post("/api/auth/password/reset", json={"email": addr, "code": code, "password": "again-pass-88"})
    assert r.status_code == 400  # a code works once


def test_forgot_password_says_the_same_for_unknown_addresses(client, mailbox):
    r = client.post("/api/auth/password/forgot", json={"email": email()}, headers={"X-Real-IP": "10.3.0.2"})
    assert r.json() == {"sent": True} and mailbox == []


def test_a_code_dies_after_five_wrong_guesses(client, mailbox):
    addr = email()
    signup(client, addr)
    client.post("/api/auth/password/forgot", json={"email": addr}, headers={"X-Real-IP": "10.3.0.3"})
    code = code_in(mailbox[-1])
    wrong = "000000" if code != "000000" else "111111"
    for _ in range(5):
        client.post("/api/auth/password/reset", json={"email": addr, "code": wrong, "password": "new-pass-77"})
    r = client.post("/api/auth/password/reset", json={"email": addr, "code": code, "password": "new-pass-77"})
    assert r.status_code == 400


def test_codes_are_limited_per_address(client, mailbox):
    addr = email()
    signup(client, addr)
    codes = [client.post("/api/auth/password/forgot", json={"email": addr},
                         headers={"X-Real-IP": f"10.4.0.{i}"}).status_code for i in range(6)]
    assert codes[:5] == [200] * 5 and codes[5] == 429


def test_reset_is_refused_without_a_mail_service(client, monkeypatch):
    monkeypatch.delenv("RESEND_API_KEY", raising=False)
    monkeypatch.delenv("SPOTLIST_SMTP_HOST", raising=False)
    assert client.post("/api/auth/password/forgot", json={"email": email()}).status_code == 503


def test_a_phone_only_account_can_add_an_email_and_password(client, mailbox):
    tok = register(client)
    addr = email()
    r = client.post("/api/me/password", json={"password": "sunset-walks-9", "email": addr}, headers=h(tok))
    assert r.status_code == 200 and r.json()["email"] == addr.lower() and mailbox[-1][0] == addr.lower()
    r = client.post("/api/auth/login", json={"username": addr, "password": "sunset-walks-9"})
    assert r.status_code == 200
