"""Who someone is beyond this phone: an email address, a Google account, and the one-time codes we email.

Google: the app gets an ID token from Google's own sign-in sheet and sends it here. We check its signature
against Google's published keys, that it was made for one of our client IDs, and that it hasn't expired.
We keep Google's account number ("sub"), the email and the name. Nothing else, and never a Google password.

Email codes: six digits, kept only as a keyed hash, good for 15 minutes and 5 guesses. They prove someone can
read that inbox (to verify an address or reset a password). Sending needs a mail service: Resend's HTTP API
(RESEND_API_KEY) or any SMTP server (SPOTLIST_SMTP_*). With neither, codes are switched off and the app says so.
"""
import logging
import os
import re
import secrets
import smtplib
import sqlite3
import threading
from email.message import EmailMessage

import httpx
import jwt

from . import account, db

log = logging.getLogger("spotlist")

# ------------------------------------------------------------------ email addresses
_EMAIL = re.compile(r"^[^@\s]{1,64}@[^@\s]+\.[^@\s]{2,}$")


def clean_email(raw: str) -> str | None:
    """The address in the form we store it (trimmed, lower case), or None if it can't be one."""
    e = (raw or "").strip().lower()
    return e if len(e) <= 254 and _EMAIL.match(e) else None


# ------------------------------------------------------------------ Google
GOOGLE_CERTS = "https://www.googleapis.com/oauth2/v3/certs"
_ISSUERS = {"accounts.google.com", "https://accounts.google.com"}


def google_client_ids() -> dict[str, str]:
    """Our OAuth client IDs from Google Cloud: web (also what Android asks for), iOS and Android."""
    ids = {
        "web": os.environ.get("SPOTLIST_GOOGLE_WEB_CLIENT_ID", "").strip(),
        "ios": os.environ.get("SPOTLIST_GOOGLE_IOS_CLIENT_ID", "").strip(),
        "android": os.environ.get("SPOTLIST_GOOGLE_ANDROID_CLIENT_ID", "").strip(),
    }
    return {k: v for k, v in ids.items() if v}


def google_enabled() -> bool:
    return "web" in google_client_ids()


_jwks: jwt.PyJWKClient | None = None
_jwks_lock = threading.Lock()


def _keys() -> jwt.PyJWKClient:
    global _jwks
    with _jwks_lock:
        if _jwks is None:
            _jwks = jwt.PyJWKClient(GOOGLE_CERTS, cache_keys=True, lifespan=3600, timeout=10)
        return _jwks


class GoogleTokenError(Exception):
    pass


def verify_google(id_token: str) -> dict:
    """The checked claims of a Google ID token: sub, email, email_verified, name. Raises GoogleTokenError."""
    audiences = list(google_client_ids().values())
    if not audiences:
        raise GoogleTokenError("Google sign-in isn't set up")
    try:
        key = _keys().get_signing_key_from_jwt(id_token).key
        claims = jwt.decode(id_token, key, algorithms=["RS256"], audience=audiences,
                            options={"require": ["exp", "iat", "iss", "aud", "sub"]}, leeway=60)
    except jwt.PyJWKClientError as e:  # couldn't fetch Google's keys
        log.warning("google keys unavailable: %s", type(e).__name__)
        raise GoogleTokenError("Couldn't reach Google. Try again in a moment.") from e
    except jwt.InvalidTokenError as e:
        log.info("google token refused: %s", type(e).__name__)
        raise GoogleTokenError("Google sign-in didn't go through. Try again.") from e
    if claims.get("iss") not in _ISSUERS:
        raise GoogleTokenError("Google sign-in didn't go through. Try again.")
    return claims


# ------------------------------------------------------------------ mail
def mail_enabled() -> bool:
    has_service = os.environ.get("RESEND_API_KEY") or os.environ.get("SPOTLIST_SMTP_HOST")
    return bool(has_service and _sender())


def _sender() -> str:
    """Who the email is from, e.g. "Spotlist <hello@yourdomain.com>". The domain must be one the service allows."""
    return os.environ.get("SPOTLIST_MAIL_FROM", "").strip()


def send_mail(to: str, subject: str, text: str) -> None:
    """Sends a plain text email. Raises on failure so the caller can say the code didn't go out."""
    if key := os.environ.get("RESEND_API_KEY"):
        r = httpx.post("https://api.resend.com/emails", timeout=15,
                       headers={"Authorization": f"Bearer {key}"},
                       json={"from": _sender(), "to": [to], "subject": subject, "text": text})
        if r.status_code >= 300:
            log.warning("mail service refused a message: %s", r.status_code)
            raise RuntimeError("mail service refused the message")
        return
    host = os.environ.get("SPOTLIST_SMTP_HOST")
    if not host:
        raise RuntimeError("no mail service set up")
    msg = EmailMessage()
    msg["From"], msg["To"], msg["Subject"] = _sender(), to, subject
    msg.set_content(text)
    port = int(os.environ.get("SPOTLIST_SMTP_PORT", "587"))
    with (smtplib.SMTP_SSL(host, port, timeout=15) if port == 465 else smtplib.SMTP(host, port, timeout=15)) as s:
        if port != 465:
            s.starttls()
        if user := os.environ.get("SPOTLIST_SMTP_USER"):
            s.login(user, os.environ.get("SPOTLIST_SMTP_PASSWORD", ""))
        s.send_message(msg)


# ------------------------------------------------------------------ one-time codes
CODE_TTL = 15 * 60
CODE_TRIES = 5


def _code_hash(purpose: str, email: str, code: str) -> str:
    return account.subject(f"code:{purpose}", f"{email}:{code}")


def new_code(c: sqlite3.Connection, email: str, purpose: str) -> str:
    """Makes a fresh code for this address and purpose (any older one stops working) and returns it."""
    code = f"{secrets.randbelow(1_000_000):06d}"
    c.execute("DELETE FROM auth_codes WHERE email = ? AND purpose = ?", (email, purpose))
    c.execute("INSERT INTO auth_codes (email, purpose, code_hash, expires_at, tries) VALUES (?,?,?,?,0)",
              (email, purpose, _code_hash(purpose, email, code), db.now() + CODE_TTL))
    return code


def use_code(c: sqlite3.Connection, email: str, purpose: str, code: str) -> bool:
    """True once, if the code is right and fresh. Wrong guesses count; the fifth one kills the code."""
    row = c.execute("SELECT * FROM auth_codes WHERE email = ? AND purpose = ?", (email, purpose)).fetchone()
    if not row or row["expires_at"] < db.now() or row["tries"] >= CODE_TRIES:
        return False
    if not secrets.compare_digest(row["code_hash"], _code_hash(purpose, email, re.sub(r"\D", "", code))):
        c.execute("UPDATE auth_codes SET tries = tries + 1 WHERE email = ? AND purpose = ?", (email, purpose))
        return False
    c.execute("DELETE FROM auth_codes WHERE email = ? AND purpose = ?", (email, purpose))
    return True


_TEXTS = {
    "verify": ("Your Spotlist code: {code}",
               "Your code is {code}\n\nType it in Spotlist to confirm this is your email address. "
               "It works for 15 minutes.\n\nIf you didn't ask for this, you can ignore this email."),
    "reset": ("Reset your Spotlist password: {code}",
              "Your code is {code}\n\nType it in Spotlist to choose a new password. It works for 15 minutes, "
              "and signs you out on your other phones.\n\nIf you didn't ask for this, ignore this email: "
              "your password stays as it is."),
}


def email_code(to: str, purpose: str, code: str) -> None:
    subject, body = _TEXTS[purpose]
    send_mail(to, subject.format(code=code), body.format(code=code))


def options() -> dict:
    """What the app may offer on its sign-in page."""
    ids = google_client_ids()
    return {
        "google": {"web_client_id": ids["web"], "ios_client_id": ids.get("ios", "")} if "web" in ids else None,
        "email_codes": mail_enabled(),
    }
