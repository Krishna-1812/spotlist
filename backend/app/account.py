"""Passwords, sign-in sessions and abuse limits.

An account starts as a random token on one phone. Setting a username and password lets the person sign in on a
new phone; each sign-in gets its own session token, so signing out on one phone doesn't sign out the others, and
changing the password signs out every other phone.

Limits are counted per network address. The address is never stored: only a keyed hash of it, kept for a day.
"""
import base64
import hashlib
import hmac
import os
import secrets
import sqlite3
import threading

from fastapi import Request

from . import db

# scrypt: 16 MiB and about 50 ms per check, which is plenty against guessing once the attempts are limited too.
_N, _R, _P = 2**14, 8, 1
MIN_PASSWORD = 8
MAX_PASSWORD = 128

# How many times something may happen per network address (or per username) within a window of seconds.
LIMITS = {
    "register_hour": (int(os.environ.get("SPOTLIST_SIGNUPS_HOURLY", "10")), 3600.0),
    "register_day": (int(os.environ.get("SPOTLIST_SIGNUPS_DAILY", "40")), 86400.0),
    "login_ip": (30, 900.0),        # failed sign-ins from one address in 15 minutes
    "login_user": (10, 900.0),      # failed sign-ins for one username in 15 minutes
    "code_email": (5, 3600.0),      # emailed codes to one address in an hour
    "code_ip": (20, 3600.0),        # emailed codes asked for from one address in an hour
    "share_key_ip": (20, 3600.0),   # unknown share keys from one address in an hour
    "report_user": (30, 86400.0),   # reports sent by one person in a day
    "report_ip": (10, 3600.0),      # reports sent from the web page from one address in an hour
    "live_user": (300, 86400.0),    # live place details (a paid Google call) per person per day
}


def hash_password(password: str) -> str:
    salt = secrets.token_bytes(16)
    key = hashlib.scrypt(password.encode(), salt=salt, n=_N, r=_R, p=_P, dklen=32)
    b64 = lambda b: base64.b64encode(b).decode()  # noqa: E731
    return f"scrypt${_N}${_R}${_P}${b64(salt)}${b64(key)}"


def check_password(password: str, stored: str | None) -> bool:
    if not stored:
        # Spend the same time as a real check, so timing doesn't tell which usernames have a password.
        hashlib.scrypt(password.encode(), salt=b"spotlist-dummy-s", n=_N, r=_R, p=_P, dklen=32)
        return False
    try:
        algo, n, r, p, salt, key = stored.split("$")
        if algo != "scrypt":
            return False
        got = hashlib.scrypt(password.encode(), salt=base64.b64decode(salt), n=int(n), r=int(r), p=int(p),
                             dklen=len(base64.b64decode(key)))
        return hmac.compare_digest(got, base64.b64decode(key))
    except (ValueError, TypeError):
        return False


# ------------------------------------------------------------------ sessions
def user_for_token(c: sqlite3.Connection, token: str) -> sqlite3.Row | None:
    u = c.execute("SELECT * FROM users WHERE token = ?", (token,)).fetchone()
    if u:
        return u
    return c.execute("SELECT u.* FROM sessions s JOIN users u ON u.id = s.user_id WHERE s.token = ?",
                     (token,)).fetchone()


def new_session(c: sqlite3.Connection, user_id: int, device: str = "") -> str:
    token = secrets.token_urlsafe(32)
    c.execute("INSERT INTO sessions (token, user_id, device, created_at) VALUES (?,?,?,?)",
              (token, user_id, device[:80], db.now()))
    return token


def end_session(c: sqlite3.Connection, user_id: int, token: str) -> None:
    """Make this token useless. The account's first token can't be deleted, so it is replaced instead."""
    c.execute("DELETE FROM sessions WHERE token = ? AND user_id = ?", (token, user_id))
    c.execute("UPDATE users SET token = ? WHERE id = ? AND token = ?", (secrets.token_urlsafe(32), user_id, token))


def end_other_sessions(c: sqlite3.Connection, user_id: int, keep: str) -> None:
    c.execute("DELETE FROM sessions WHERE user_id = ? AND token != ?", (user_id, keep))
    c.execute("UPDATE users SET token = ? WHERE id = ? AND token != ?", (secrets.token_urlsafe(32), user_id, keep))


# ------------------------------------------------------------------ limits
_secret_lock = threading.Lock()
_secret: bytes | None = None


def _key_secret() -> bytes:
    """The key for hashing addresses: from SPOTLIST_SECRET, or made once and kept in the database."""
    global _secret
    with _secret_lock:
        if _secret is None:
            env = os.environ.get("SPOTLIST_SECRET", "")
            if env:
                _secret = env.encode()
            else:
                with db.session() as c:
                    row = c.execute("SELECT value FROM meta WHERE key = 'limit_secret'").fetchone()
                    if not row:
                        c.execute("INSERT OR IGNORE INTO meta (key, value) VALUES ('limit_secret', ?)",
                                  (secrets.token_hex(32),))
                        row = c.execute("SELECT value FROM meta WHERE key = 'limit_secret'").fetchone()
                _secret = row["value"].encode()
        return _secret


def client_ip(request: Request) -> str:
    """The caller's address. Railway's edge puts it in X-Real-IP, overwriting anything the caller sent;
    X-Forwarded-For's first entry is only a fallback for other hosts, as callers can write it themselves."""
    real = request.headers.get("x-real-ip", "").strip()
    if real:
        return real
    fwd = request.headers.get("x-forwarded-for", "")
    if fwd:
        return fwd.split(",")[0].strip()
    return request.client.host if request.client else "unknown"


def subject(kind: str, value: str) -> str:
    return hmac.new(_key_secret(), f"{kind}:{value}".encode(), hashlib.sha256).hexdigest()[:32]


def over_limit(c: sqlite3.Connection, kind: str, key: str) -> bool:
    limit, window = LIMITS[kind]
    n = c.execute("SELECT COUNT(*) FROM rate_events WHERE kind = ? AND key = ? AND at > ?",
                  (kind, key, db.now() - window)).fetchone()[0]
    return n >= limit


def record(c: sqlite3.Connection, kind: str, key: str) -> None:
    c.execute("INSERT INTO rate_events (kind, key, at) VALUES (?,?,?)", (kind, key, db.now()))
    c.execute("DELETE FROM rate_events WHERE at < ?", (db.now() - 86400.0,))  # nothing is kept longer than a day


def used_today(c: sqlite3.Connection, kind: str, key: str) -> int:
    return c.execute("SELECT COUNT(*) FROM rate_events WHERE kind = ? AND key = ? AND at > ?",
                     (kind, key, db.now() - 86400.0)).fetchone()[0]


def spend(c: sqlite3.Connection, kind: str, key: str, mine: int, everyone: int | None) -> str | None:
    """Count one costly thing (a link read, a deep search) against the daily limits: this person's, and everyone's
    together (None: this one costs nothing, so only the person's own limit applies). Returns the limit that is used
    up, "mine" or "everyone", or None when there was room. Counted here rather than by the rows they leave, so
    deleting a link doesn't give the count back. Call inside BEGIN IMMEDIATE so two at once can't share the last one.
    key is subject(kind, user id), worked out before the transaction starts."""
    if used_today(c, kind, key) >= mine:
        return "mine"
    if everyone is not None and used_today(c, kind, "everyone") >= everyone:
        return "everyone"
    record(c, kind, key)
    if everyone is not None:
        record(c, kind, "everyone")
    return None


def clear(c: sqlite3.Connection, kind: str, key: str) -> None:
    c.execute("DELETE FROM rate_events WHERE kind = ? AND key = ?", (kind, key))


def password_problem(password: str) -> str | None:
    if len(password) < MIN_PASSWORD:
        return f"Use at least {MIN_PASSWORD} characters"
    if len(password) > MAX_PASSWORD:
        return f"Use at most {MAX_PASSWORD} characters"
    if password.strip() == "" or len(set(password)) < 3:
        return "That password is too easy to guess"
    return None
