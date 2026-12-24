"""Spotlist API: save places from shared links, organise them into lists, map them."""
import datetime as dt
import hashlib
import json
import math
import logging
import os
import re
import threading
import time
import secrets
import sqlite3
import zipfile

import httpx
from typing import Literal

from fastapi import BackgroundTasks, Depends, FastAPI, Header, HTTPException, Query, Request
from fastapi.responses import HTMLResponse, Response, StreamingResponse
from pydantic import BaseModel, Field
from starlette.concurrency import run_in_threadpool
from starlette.datastructures import MutableHeaders

from . import (account, admin, autolist, backup, chat, db, export, extract, friends, identity, importer, invite, legal,
               locate, maptiles, netguard, places, plans, polls, ratings, reader, safety)

# No public description of the API: the app is its only user.
app = FastAPI(title="Spotlist API", version="0.1.0", docs_url=None, redoc_url=None, openapi_url=None)

log = logging.getLogger("spotlist")
if not log.handlers:  # uvicorn only sets up its own loggers
    _h = logging.StreamHandler()
    _h.setFormatter(logging.Formatter("%(levelname)s %(name)s: %(message)s"))
    log.addHandler(_h)
    log.setLevel(logging.INFO)
web_log = logging.getLogger("spotlist.web")

_SECURITY_HEADERS = {
    "X-Content-Type-Options": "nosniff",
    "Referrer-Policy": "strict-origin-when-cross-origin",
    "X-Frame-Options": "DENY",  # the invite, vote and account pages are never meant to be framed
}


def _loggable_path(scope) -> str:
    """The path with secret codes (invite, vote, friend and picture links) and usernames left out."""
    path = scope.get("path", "")
    if "endpoint" not in scope:  # no such page: anything could be in there
        return "/" + path.strip("/").split("/")[0][:20] + "/..."
    for v in (scope.get("path_params") or {}).values():
        if not str(v).isdigit():
            path = path.replace(str(v), "*")
    return path[:120]


class Edge:
    """Wraps every request: security headers, the server's own address for picture links, and one log line without
    anything personal. Uvicorn's own request log is off (see the Dockerfile): it writes down internet addresses and
    whole addresses, which hold people's coordinates and search words."""

    def __init__(self, app):
        self.app = app

    async def __call__(self, scope, receive, send):
        if scope["type"] != "http":
            return await self.app(scope, receive, send)
        began, status = time.monotonic(), 500
        db.media_base.set(str(Request(scope).base_url).rstrip("/"))

        async def send_on(message):
            nonlocal status
            if message["type"] == "http.response.start":
                status = message["status"]
                headers = MutableHeaders(scope=message)
                for k, v in _SECURITY_HEADERS.items():
                    headers.setdefault(k, v)
            await send(message)

        try:
            await self.app(scope, receive, send_on)
        finally:
            if scope["path"] != "/api/health" or status != 200:
                web_log.info("%s %s %s %dms", scope["method"], _loggable_path(scope), status,
                             (time.monotonic() - began) * 1000)


app.add_middleware(Edge)
db.init()

# Spend guards. A "deep search" is a paid lookup (Instagram comments via Apify, then a Claude web search), run
# only for posts that hide the place: about $0.10 each.
DIG_DAILY = int(os.environ.get("SPOTLIST_DIG_DAILY", "15"))           # per person, rolling 24 hours
DIG_DAILY_ALL = int(os.environ.get("SPOTLIST_DIG_DAILY_ALL", "300"))  # everyone together
LINKS_DAILY = int(os.environ.get("SPOTLIST_LINKS_DAILY", "100"))      # links read per person (each one calls Claude)
LINKS_DAILY_ALL = int(os.environ.get("SPOTLIST_LINKS_DAILY_ALL", "1500"))  # everyone together (Maps links don't count)
DAY = 86400.0
CONTACT_EMAIL = os.environ.get("SPOTLIST_CONTACT_EMAIL", "")  # shown on the privacy and delete pages when set
OPERATOR = os.environ.get("SPOTLIST_OPERATOR", "")            # who runs Spotlist, e.g. a company name

# ------------------------------------------------------------------ auth
def _bearer(authorization: str) -> str:
    return authorization.removeprefix("Bearer ").strip()


def _suspended() -> HTTPException:
    return HTTPException(403, safety.SUSPENDED + (f" If you think that's a mistake, write to {CONTACT_EMAIL}."
                                                  if CONTACT_EMAIL else ""))


def anyone_signed_in(authorization: str = Header(default="")) -> sqlite3.Row:
    """Suspended people too: they can still delete their account."""
    token = _bearer(authorization)
    if not token:
        raise HTTPException(401, "Sign in first")
    with db.session() as c:
        u = account.user_for_token(c, token)
    if not u:
        raise HTTPException(401, "You were signed out. Sign in again to carry on.")
    return u


def current_user(u=Depends(anyone_signed_in)) -> sqlite3.Row:
    if u["suspended_at"]:
        raise _suspended()
    return u


def user_out(u: sqlite3.Row, with_token: bool = False) -> dict:
    keys = u.keys()
    d = {"id": u["id"], "display_name": u["display_name"], "username": u["username"],
         "auto_lists": bool(u["auto_lists"]) if "auto_lists" in keys else True,
         "share_mode": u["share_mode"] if "share_mode" in keys else "all",
         "share_chosen": bool(u["share_chosen"]) if "share_chosen" in keys else False,
         "has_password": bool(u["password_hash"]) if "password_hash" in keys else False,
         "email": u["email"] if "email" in keys else None,
         "email_verified": bool(u["email_verified"]) if "email_verified" in keys else False,
         "google": bool(u["google_sub"]) if "google_sub" in keys else False,
         "terms_ok": safety.accepted(u)}  # older app versions don't read it and carry on as before
    if with_token:
        d["token"] = u["token"]
    return d


def _signup_allowed(c, request: Request) -> None:
    """Counts a new account against this network's allowance, or refuses it."""
    ip = account.subject("ip", account.client_ip(request))
    if account.over_limit(c, "register_hour", ip) or account.over_limit(c, "register_day", ip):
        log.warning("sign-up limit reached for one network")
        raise HTTPException(429, "Too many new accounts from this network today. Try again tomorrow.")
    account.record(c, "register_hour", ip)
    account.record(c, "register_day", ip)


def _new_user(c, display_name: str, **cols) -> sqlite3.Row:
    fields = {"token": secrets.token_urlsafe(32), "display_name": display_name.strip()[:60] or "Friend",
              "created_at": db.now(), **cols}
    cur = c.execute(f"INSERT INTO users ({', '.join(fields)}) VALUES ({', '.join('?' * len(fields))})",
                    tuple(fields.values()))
    return c.execute("SELECT * FROM users WHERE id = ?", (cur.lastrowid,)).fetchone()


def _agreed(yes: bool) -> dict:
    """The columns that record someone agreeing to the terms as they join."""
    return {"terms_version": safety.TERMS_VERSION, "terms_at": db.now()} if yes else {}


class RegisterIn(BaseModel):
    display_name: str = Field(min_length=1, max_length=60)
    accept_terms: bool = False  # they ticked the box; app versions before 1.3 don't send it


@app.post("/api/auth/register")
def register(body: RegisterIn, request: Request):
    """An account that lives on this phone only, until they add an email, a password or Google."""
    with db.session() as c:
        _signup_allowed(c, request)
        u = _new_user(c, body.display_name, **_agreed(body.accept_terms))
    return user_out(u, with_token=True)


@app.get("/api/auth/options")
def auth_options():
    """What the sign-in page can offer: Google (with the client IDs the app needs) and emailed codes."""
    return identity.options()


class SignupIn(BaseModel):
    display_name: str = Field(min_length=1, max_length=60)
    email: str = Field(min_length=3, max_length=254)
    password: str = Field(min_length=1, max_length=account.MAX_PASSWORD)
    device: str = Field(default="", max_length=80)
    accept_terms: bool = False


def _send_code_soon(background: BackgroundTasks, email: str, purpose: str, code: str) -> None:
    def go():
        try:
            identity.email_code(email, purpose, code)
        except Exception as e:
            log.warning("couldn't email a %s code: %s", purpose, type(e).__name__)
    background.add_task(go)


@app.post("/api/auth/signup")
def signup(body: SignupIn, request: Request, background: BackgroundTasks):
    """A new account with an email and password. If email is set up, a code goes out to confirm the address."""
    email = identity.clean_email(body.email)
    if not email:
        raise HTTPException(400, "That email address doesn't look right")
    if problem := account.password_problem(body.password):
        raise HTTPException(400, problem)
    code = None
    with db.session() as c:
        if c.execute("SELECT 1 FROM users WHERE email = ?", (email,)).fetchone():
            raise HTTPException(409, "That email already has an account. Sign in instead.")
        _signup_allowed(c, request)
        u = _new_user(c, body.display_name, email=email, password_hash=account.hash_password(body.password),
                      **_agreed(body.accept_terms))
        token = account.new_session(c, u["id"], body.device)
        if identity.mail_enabled():
            code = identity.new_code(c, email, "verify")
    if code:
        _send_code_soon(background, email, "verify", code)
    return {**user_out(u), "token": token, "code_sent": bool(code)}


def _check_login(c, login: str, password: str, request: Request) -> sqlite3.Row:
    """The account for this email or username and password, or a 4xx. Failed tries are limited per address
    and per account name."""
    name = login.strip().lstrip("@").lower()
    ip = account.subject("ip", account.client_ip(request))
    who = account.subject("user", name)
    if account.over_limit(c, "login_ip", ip) or account.over_limit(c, "login_user", who):
        raise HTTPException(429, "Too many tries. Wait 15 minutes, then try again.")
    col = "email" if "@" in name else "username"
    u = c.execute(f"SELECT * FROM users WHERE {col} = ?", (name,)).fetchone()
    if not account.check_password(password, u["password_hash"] if u else None):
        account.record(c, "login_ip", ip)
        account.record(c, "login_user", who)
        c.commit()  # the caller's session rolls back on the error below; the failed try must still count
        raise HTTPException(401, "Those details don't match. Check them and try again.")
    account.clear(c, "login_user", who)
    return u


class LoginIn(BaseModel):
    username: str = Field(min_length=1, max_length=254)  # an email address or a username
    password: str = Field(min_length=1, max_length=account.MAX_PASSWORD)
    device: str = Field(default="", max_length=80)


@app.post("/api/auth/login")
def login(body: LoginIn, request: Request):
    with db.session() as c:
        u = _check_login(c, body.username, body.password, request)
        if u["suspended_at"]:
            raise _suspended()
        token = account.new_session(c, u["id"], body.device)
    return {**user_out(u), "token": token}


class GoogleIn(BaseModel):
    id_token: str = Field(min_length=20, max_length=4096)
    accept_terms: bool = False
    device: str = Field(default="", max_length=80)


@app.post("/api/auth/google")
def google_sign_in(body: GoogleIn, request: Request, authorization: str = Header(default="")):
    """Signs in with Google, or adds Google to the account this phone is signed in to (when it sends its token).

    An account whose email matches but was never confirmed is only joined after its password is switched off
    and its other phones are signed out: anyone could have typed that address, and Google has now proved
    whose it is."""
    if not identity.google_enabled():
        raise HTTPException(503, "Google sign-in isn't switched on yet")
    try:
        claims = identity.verify_google(body.id_token)
    except identity.GoogleTokenError as e:
        raise HTTPException(401, str(e)) from e
    sub = str(claims["sub"])
    email = identity.clean_email(claims.get("email", "")) if claims.get("email_verified") else None
    name = (claims.get("name") or (email or "").split("@")[0] or "Friend")[:60]
    token = _bearer(authorization)
    password_off = False
    with db.session() as c:
        me = account.user_for_token(c, token) if token else None
        owner = c.execute("SELECT * FROM users WHERE google_sub = ?", (sub,)).fetchone()
        if me:  # adding Google to this account
            if owner and owner["id"] != me["id"]:
                raise HTTPException(409, "That Google account already has its own Spotlist account")
            c.execute("UPDATE users SET google_sub = ? WHERE id = ?", (sub, me["id"]))
            if email and not me["email"] and not c.execute("SELECT 1 FROM users WHERE email = ?", (email,)).fetchone():
                c.execute("UPDATE users SET email = ?, email_verified = 1 WHERE id = ?", (email, me["id"]))
            elif email and me["email"] == email:
                c.execute("UPDATE users SET email_verified = 1 WHERE id = ?", (me["id"],))
            u = c.execute("SELECT * FROM users WHERE id = ?", (me["id"],)).fetchone()
            return {**user_out(u), "token": token, "linked": True}
        u = owner
        if not u and email:
            u = c.execute("SELECT * FROM users WHERE email = ?", (email,)).fetchone()
            if u:
                if not u["email_verified"] and u["password_hash"]:
                    c.execute("UPDATE users SET password_hash = NULL WHERE id = ?", (u["id"],))
                    c.execute("DELETE FROM sessions WHERE user_id = ?", (u["id"],))
                    c.execute("UPDATE users SET token = ? WHERE id = ?", (secrets.token_urlsafe(32), u["id"]))
                    password_off = True
                c.execute("UPDATE users SET google_sub = ?, email_verified = 1 WHERE id = ?", (sub, u["id"]))
                u = c.execute("SELECT * FROM users WHERE id = ?", (u["id"],)).fetchone()
        created = False
        if not u:
            _signup_allowed(c, request)
            u = _new_user(c, name, google_sub=sub, email=email, email_verified=1 if email else 0,
                          **_agreed(body.accept_terms))
            created = True
        if u["suspended_at"]:
            raise _suspended()
        session = account.new_session(c, u["id"], body.device)
    return {**user_out(u), "token": session, "created": created, "password_off": password_off}


class CodeIn(BaseModel):
    email: str = Field(min_length=3, max_length=254)


def _code_allowed(c, email: str, request: Request) -> None:
    ip = account.subject("ip", account.client_ip(request))
    who = account.subject("email", email)
    if account.over_limit(c, "code_email", who) or account.over_limit(c, "code_ip", ip):
        raise HTTPException(429, "Too many codes asked for. Wait an hour, then try again.")
    account.record(c, "code_email", who)
    account.record(c, "code_ip", ip)


@app.post("/api/auth/password/forgot")
def forgot_password(body: CodeIn, request: Request, background: BackgroundTasks):
    """Emails a reset code if the address has an account. The reply is the same either way, so this can't be
    used to find out who has an account."""
    if not identity.mail_enabled():
        raise HTTPException(503, "Password reset by email isn't switched on yet")
    email = identity.clean_email(body.email)
    if not email:
        raise HTTPException(400, "That email address doesn't look right")
    code = None
    with db.session() as c:
        _code_allowed(c, email, request)
        if c.execute("SELECT 1 FROM users WHERE email = ?", (email,)).fetchone():
            code = identity.new_code(c, email, "reset")
    if code:
        _send_code_soon(background, email, "reset", code)
    return {"sent": True}


class ResetIn(BaseModel):
    email: str = Field(min_length=3, max_length=254)
    code: str = Field(min_length=4, max_length=12)
    password: str = Field(min_length=1, max_length=account.MAX_PASSWORD)
    device: str = Field(default="", max_length=80)


@app.post("/api/auth/password/reset")
def reset_password(body: ResetIn):
    """Sets a new password with an emailed code. Every other phone is signed out; this one is signed in."""
    email = identity.clean_email(body.email)
    if problem := account.password_problem(body.password):
        raise HTTPException(400, problem)
    with db.session() as c:
        u = c.execute("SELECT * FROM users WHERE email = ?", (email,)).fetchone() if email else None
        ok = bool(u) and identity.use_code(c, email, "reset", body.code)
        if not ok:
            c.commit()  # a wrong guess still counts
            raise HTTPException(400, "That code isn't right, or it has run out. Ask for a new one.")
        c.execute("UPDATE users SET password_hash = ?, email_verified = 1, token = ? WHERE id = ?",
                  (account.hash_password(body.password), secrets.token_urlsafe(32), u["id"]))
        c.execute("DELETE FROM sessions WHERE user_id = ?", (u["id"],))
        if u["suspended_at"]:
            c.commit()  # the new password stands, so they can still delete their account on the web page
            raise _suspended()
        token = account.new_session(c, u["id"], body.device)
        u = c.execute("SELECT * FROM users WHERE id = ?", (u["id"],)).fetchone()
    return {**user_out(u), "token": token}


@app.post("/api/me/email/code")
def send_verify_code(request: Request, background: BackgroundTasks, u=Depends(current_user)):
    """Emails a code to confirm the address on this account."""
    if not identity.mail_enabled():
        raise HTTPException(503, "Email codes aren't switched on yet")
    if not u["email"]:
        raise HTTPException(400, "Add an email address first")
    if u["email_verified"]:
        return {"sent": False, "verified": True}
    with db.session() as c:
        _code_allowed(c, u["email"], request)
        code = identity.new_code(c, u["email"], "verify")
    _send_code_soon(background, u["email"], "verify", code)
    return {"sent": True}


class VerifyIn(BaseModel):
    code: str = Field(min_length=4, max_length=12)


@app.post("/api/me/email/verify")
def verify_email(body: VerifyIn, u=Depends(current_user)):
    with db.session() as c:
        if not u["email"] or not identity.use_code(c, u["email"], "verify", body.code):
            c.commit()
            raise HTTPException(400, "That code isn't right, or it has run out. Ask for a new one.")
        c.execute("UPDATE users SET email_verified = 1 WHERE id = ?", (u["id"],))
        u2 = c.execute("SELECT * FROM users WHERE id = ?", (u["id"],)).fetchone()
    return user_out(u2)


@app.post("/api/auth/signout", status_code=204)
def sign_out(u=Depends(current_user), authorization: str = Header(default="")):
    with db.session() as c:
        account.end_session(c, u["id"], _bearer(authorization))
    return Response(status_code=204)


class PasswordIn(BaseModel):
    password: str = Field(min_length=1, max_length=account.MAX_PASSWORD)
    current_password: str | None = Field(default=None, max_length=account.MAX_PASSWORD)
    username: str | None = Field(default=None, pattern=r"^[a-z0-9_.]{3,24}$")  # set both at once on first use
    email: str | None = Field(default=None, max_length=254)                    # or an email to sign in with


@app.post("/api/me/password")
def set_password(body: PasswordIn, request: Request, background: BackgroundTasks, u=Depends(current_user),
                 authorization: str = Header(default="")):
    """Set or change the password, adding an email or username to sign in with if there's neither yet.
    Changing an existing password signs out every other phone."""
    if problem := account.password_problem(body.password):
        raise HTTPException(400, problem)
    code = None
    with db.session() as c:
        if u["password_hash"]:
            who = account.subject("user", u["username"] or u["email"] or str(u["id"]))
            if account.over_limit(c, "login_user", who):
                raise HTTPException(429, "Too many tries. Wait 15 minutes, then try again.")
            if not account.check_password(body.current_password or "", u["password_hash"]):
                account.record(c, "login_user", who)
                c.commit()
                raise HTTPException(403, "Your current password isn't right")
        username, email = u["username"], u["email"]
        if body.username and body.username != username:
            if safety.reserved(body.username) or c.execute("SELECT 1 FROM users WHERE username = ? AND id != ?", (body.username, u["id"])).fetchone():
                raise HTTPException(409, "That username is taken")
            username = body.username
        if body.email and not email:
            email = identity.clean_email(body.email)
            if not email:
                raise HTTPException(400, "That email address doesn't look right")
            if c.execute("SELECT 1 FROM users WHERE email = ? AND id != ?", (email, u["id"])).fetchone():
                raise HTTPException(409, "That email already has an account")
            if identity.mail_enabled():
                code = identity.new_code(c, email, "verify")
        if not username and not email:
            raise HTTPException(400, "Add your email first. It's what you'll sign in with.")
        c.execute("UPDATE users SET username = ?, email = ?, password_hash = ? WHERE id = ?",
                  (username, email, account.hash_password(body.password), u["id"]))
        if u["password_hash"]:
            account.end_other_sessions(c, u["id"], _bearer(authorization))
        u2 = c.execute("SELECT * FROM users WHERE id = ?", (u["id"],)).fetchone()
    if code:
        _send_code_soon(background, email, "verify", code)
    return user_out(u2)


@app.get("/api/me")
def me(u=Depends(current_user)):
    with db.session() as c:
        stats = c.execute(
            "SELECT COUNT(*) n, COUNT(DISTINCT city) cities, COUNT(DISTINCT country) countries, "
            "SUM(visited) visited FROM places WHERE user_id = ?", (u["id"],)).fetchone()
    return {**user_out(u), "stats": {k: stats[k] or 0 for k in ("n", "cities", "countries", "visited")}}


@app.post("/api/me/terms")
def accept_terms(u=Depends(current_user)):
    """They read the terms as they are now and agreed."""
    with db.session() as c:
        safety.accept(c, u["id"])
        return user_out(c.execute("SELECT * FROM users WHERE id = ?", (u["id"],)).fetchone())


@app.get("/api/me/export")
def export_places(format: Literal["csv", "kml"] = "csv", u=Depends(current_user)):
    """Everything they saved, as a file to keep or take elsewhere."""
    with db.session() as c:
        rows = export.rows(c, u["id"])
    data, kind = ((export.to_kml(rows, u["display_name"] or "My places"), "application/vnd.google-earth.kml+xml")
                  if format == "kml" else (export.to_csv(rows), "text/csv; charset=utf-8"))
    return Response(data, media_type=kind, headers={
        "Content-Disposition": f'attachment; filename="spotlist-places.{format}"', "Cache-Control": "private, no-store"})


@app.delete("/api/me", status_code=204)
def delete_me(u=Depends(anyone_signed_in)):
    """Deletes the account and everything in it: saves, lists, screenshots, votes, friendships.
    Places this person added to someone else's shared list stay there, as that list's owner's own."""
    with db.session() as c:
        _delete_user(c, u["id"])
    return Response(status_code=204)


PLACE_FACTS = ("name", "type", "lat", "lng", "address", "city", "country", "country_code", "provider",
               "provider_id", "rating", "rating_count", "price_level", "website", "phone", "maps_url",
               "opening_hours", "summary", "details", "unsure")


def _copy_place_to(c, p: sqlite3.Row, uid: int) -> int:
    """A new save of the same place for someone else: what is known about it, nothing its owner thinks of it."""
    return c.execute(f"INSERT INTO places (user_id, {', '.join(PLACE_FACTS)}, created_at) "
                     f"VALUES (?, {', '.join('?' * len(PLACE_FACTS))}, ?)",
                     (uid, *[p[k] for k in PLACE_FACTS], db.now())).lastrowid


def _delete_user(c, uid: int) -> None:
    # Their places in other people's lists would go with them: hand each to the list's owner first.
    for r in c.execute("SELECT ci.collection_id, ci.created_at AS added_at, k.owner_id, p.* FROM collection_items ci "
                       "JOIN collections k ON k.id = ci.collection_id JOIN places p ON p.id = ci.place_id "
                       "WHERE p.user_id = ? AND k.owner_id != ?", (uid, uid)).fetchall():
        copy = friends.mine_matching(c, r["owner_id"], r) or _copy_place_to(c, r, r["owner_id"])
        c.execute("INSERT OR IGNORE INTO collection_items VALUES (?,?,?,?)",
                  (r["collection_id"], copy, r["owner_id"], r["added_at"]))
        plans.hand_over(c, r["collection_id"], r["id"], copy)
    c.execute("UPDATE collection_items SET added_by = (SELECT owner_id FROM collections k "
              "WHERE k.id = collection_items.collection_id) WHERE added_by = ?", (uid,))
    c.execute("DELETE FROM users WHERE id = ?", (uid,))


class MeIn(BaseModel):
    display_name: str | None = Field(default=None, min_length=1, max_length=60)
    username: str | None = Field(default=None, pattern=r"^[a-z0-9_.]{3,24}$")
    auto_lists: bool | None = None
    share_mode: Literal["all", "lists", "none"] | None = None


@app.patch("/api/me")
def update_me(body: MeIn, u=Depends(current_user)):
    with db.session() as c:
        if body.username is not None:
            taken = c.execute("SELECT 1 FROM users WHERE username = ? AND id != ?", (body.username, u["id"])).fetchone()
            if taken or (body.username != u["username"] and safety.reserved(body.username)):
                raise HTTPException(409, "That username is taken")
            c.execute("UPDATE users SET username = ? WHERE id = ?", (body.username, u["id"]))
        if body.display_name is not None:
            c.execute("UPDATE users SET display_name = ? WHERE id = ?", (body.display_name.strip(), u["id"]))
        if body.auto_lists is not None:
            c.execute("UPDATE users SET auto_lists = ? WHERE id = ?", (int(body.auto_lists), u["id"]))
        if body.share_mode is not None:
            c.execute("UPDATE users SET share_mode = ?, share_chosen = 1 WHERE id = ?", (body.share_mode, u["id"]))
        u2 = c.execute("SELECT * FROM users WHERE id = ?", (u["id"],)).fetchone()
    return user_out(u2)


@app.get("/api/usernames/{name}")
def username_available(name: str):
    with db.session() as c:
        return {"available": not safety.reserved(name) and
                c.execute("SELECT 1 FROM users WHERE username = ?", (name.lower(),)).fetchone() is None}


# ------------------------------------------------------------------ links -> places
class LinkIn(BaseModel):
    url: str = Field(min_length=4, max_length=2000)   # may be a whole shared text containing a URL
    text: str = Field(default="", max_length=10000)   # optional pasted caption


# Bookkeeping the app has no use for.
_SOURCE_PRIVATE = ("user_id", "pasted", "started_at", "resumed", "retry_at", "retry_since", "alias")


def _source_out(c, s: sqlite3.Row) -> dict:
    d = dict(s)
    d["retrying"] = s["status"] == "failed" and s["retry_at"] is not None
    d["missed"] = json.loads(s["missed"]) if s["missed"] else []
    d["thumbnail_url"] = db.media_url(s["thumbnail_url"])
    for k in _SOURCE_PRIVATE:
        d.pop(k, None)
    # Only the person's own: a friend who copied one of these places has a row here too, with their own note.
    rows = c.execute(
        "SELECT p.*, ps.evidence AS _evidence FROM places p JOIN place_sources ps ON ps.place_id = p.id "
        "WHERE ps.source_id = ? AND p.user_id = ? ORDER BY p.id", (s["id"], s["user_id"])).fetchall()
    d["checked"] = json.loads(d["checked"]) if d.get("checked") else []
    d["list"] = None
    if d.get("list_id"):
        col = c.execute("SELECT c.id, c.title, c.emoji, c.auto, c.tone FROM collections c JOIN collection_members cm "
                        "ON cm.collection_id = c.id AND cm.user_id = ? WHERE c.id = ?",
                        (s["user_id"], d["list_id"])).fetchone()
        d["list"] = {**dict(col), "auto": bool(col["auto"])} if col else None
    d["places"] = db.own_places(c, rows)
    for out in d["places"]:
        ev = out.pop("_evidence", None)
        out["evidence"] = json.loads(ev) if ev else {}
    return d


def _still_reading(s: sqlite3.Row) -> bool:
    """False for a link whose reading was cut off (a crash, a restart): it would say "reading" for ever."""
    return s["status"] == "processing" and (
        reader.busy(s["id"]) or (s["started_at"] or s["created_at"]) > db.now() - reader.DEAD_AFTER)


def _has_places(c, s: sqlite3.Row) -> bool:
    return c.execute("SELECT 1 FROM place_sources ps JOIN places p ON p.id = ps.place_id AND p.user_id = ? "
                     "WHERE ps.source_id = ? LIMIT 1", (s["user_id"], s["id"])).fetchone() is not None


def _save_link(uid: int, body: LinkIn) -> dict:
    """Start reading a shared link in the background, or return the save it already became."""
    raw = extract.first_url(body.url) or extract.first_url(body.text)
    if not raw:
        raise HTTPException(422, "That doesn't look like a link")
    pasted = body.text.strip() if body.text and body.text.strip() != raw else ""
    url = extract.normalize_url(raw)
    kind = extract.classify(url)
    key = account.subject("link", str(uid))
    with db.session() as c:
        c.execute("BEGIN IMMEDIATE")  # the same link sent twice at once is read once
        had = c.execute("SELECT * FROM sources WHERE user_id = ? AND (url = ? OR alias = ?) ORDER BY id DESC",
                        (uid, url, url)).fetchall()
        # The same post shared again (a new ?igsh=... each time) returns the save already made, or the one still
        # being read, instead of paying to read it twice. Typed text means "try again with this", so it runs.
        if not pasted:
            for dup in had:
                saved = dup["status"] == "done" and _has_places(c, dup)
                if saved or _still_reading(dup) or reader.busy(dup["id"]):
                    return {**_source_out(c, dup), "already_saved": saved}
        over = account.spend(c, "link", key, LINKS_DAILY, None if kind == "google_maps" else LINKS_DAILY_ALL)
        if over == "mine":
            raise HTTPException(429, f"You've saved {LINKS_DAILY} links in the last day. Try again tomorrow.")
        if over:
            raise HTTPException(429, "Spotlist has read as many links as it can today. Google Maps links still work, "
                                     "and the rest will again tomorrow.")
        now = db.now()
        # A link that failed, was cut off or had its places deleted is read again in its own row: one post, one row.
        again = next((r for r in had if r["import_id"] is None and not _still_reading(r)
                      and not reader.busy(r["id"])), None)
        if again:
            sid = again["id"]
            c.execute("UPDATE sources SET status = 'processing', stage = NULL, error = NULL, checked = NULL, missed = NULL, "
                      "summary = NULL, pasted = ?, created_at = ?, started_at = ?, completed_at = NULL, resumed = 0, "
                      "retry_at = NULL, retry_since = NULL, dug_at = NULL WHERE id = ?", (pasted or None, now, now, sid))
        else:
            sid = c.execute("INSERT INTO sources (user_id, url, kind, status, pasted, created_at, started_at) "
                            "VALUES (?,?,?,?,?,?,?)", (uid, url, kind, "processing", pasted or None, now, now)).lastrowid
        out = _source_out(c, c.execute("SELECT * FROM sources WHERE id = ?", (sid,)).fetchone())
    reader.submit(uid, sid, lambda: process_source(sid))
    return {**out, "already_saved": False}


@app.post("/api/links", status_code=202)
def add_link(body: LinkIn, u=Depends(current_user)):
    return _save_link(u["id"], body)


# The iPhone share sheet can't read the app's sign-in, so it saves links with a random key that it shares with the app
# (through the keychain: app/ios/Shared/ShareKey.swift). The app registers the key here whenever someone is signed in.
# The key can only add links to the account (it reads nothing), only a hash of it is kept, and it stops working when
# the sign-in that set it up does (signing out, a new password, deleting the account). Each sign-in has one key: a new
# one replaces the old, so a key slipped in through a crafted spotlist:// link lasts only until the app's next start.
class ShareKeyIn(BaseModel):
    key: str = Field(min_length=16, max_length=100)


def _key_hash(key: str) -> str:
    return hashlib.sha256(key.strip().encode()).hexdigest()


@app.put("/api/me/share-key", status_code=204)
def set_share_key(body: ShareKeyIn, u=Depends(current_user), authorization: str = Header(default="")):
    with db.session() as c:
        c.execute("DELETE FROM share_keys WHERE key_hash = ? OR (user_id = ? AND token = ?)",
                  (_key_hash(body.key), u["id"], _bearer(authorization)))
        c.execute("INSERT INTO share_keys (key_hash, user_id, token, created_at) VALUES (?,?,?,?)",
                  (_key_hash(body.key), u["id"], _bearer(authorization), db.now()))
    return Response(status_code=204)


@app.post("/api/share", status_code=202)
def share_link(body: LinkIn, request: Request, x_share_key: str = Header(default="")):
    """A link from the share sheet. Answers only whether it's being saved, never anything about the account."""
    with db.session() as c:
        ip = account.subject("ip", account.client_ip(request))
        if account.over_limit(c, "share_key_ip", ip):
            raise HTTPException(429, "Too many tries. Open Spotlist to save this link.")
        row = c.execute("SELECT * FROM share_keys WHERE key_hash = ?",
                        (_key_hash(x_share_key),)).fetchone() if len(x_share_key.strip()) >= 16 else None
        u = account.user_for_token(c, row["token"]) if row else None
        if u and u["suspended_at"]:
            raise _suspended()
        if not u or u["id"] != row["user_id"]:
            if row:
                c.execute("DELETE FROM share_keys WHERE key_hash = ?", (row["key_hash"],))
            account.record(c, "share_key_ip", ip)
            c.commit()  # the session rolls back on the error below; the failed try must still count
            raise HTTPException(401, "Open Spotlist to save this link.")
    return {"saving": True, "already_saved": _save_link(u["id"], body)["already_saved"]}


@app.get("/api/links")
def list_links(u=Depends(current_user)):
    with db.session() as c:
        # Import items show up here once they've saved something; until then they live on the import's own page.
        rows = c.execute("SELECT * FROM sources WHERE user_id = ? AND (import_id IS NULL OR status = 'done') "
                         "ORDER BY created_at DESC", (u["id"],)).fetchall()
        return [_source_out(c, r) for r in rows]


@app.get("/api/links/{sid}")
def get_link(sid: int, u=Depends(current_user)):
    with db.session() as c:
        s = c.execute("SELECT * FROM sources WHERE id = ? AND user_id = ?", (sid, u["id"])).fetchone()
        if not s:
            raise HTTPException(404, "Not found")
        return _source_out(c, s)


@app.delete("/api/links/{sid}", status_code=204)
def delete_link(sid: int, u=Depends(current_user)):
    with db.session() as c:
        db.drop_sources(c, "id = ? AND user_id = ?", (sid, u["id"]))


def _haversine_m(a_lat, a_lng, b_lat, b_lng) -> float:
    r = 6371000.0
    p1, p2 = math.radians(a_lat), math.radians(b_lat)
    dp, dl = p2 - p1, math.radians(b_lng - a_lng)
    h = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.asin(math.sqrt(h))


def _upsert_place(c, user_id: int, m: places.Match, ptype: str, why: str, details: dict,
                  created_at: float | None = None) -> int:
    """Insert a place, or return the user's existing copy of the same place."""
    if ptype == "other":
        ptype = places.kind_of(m.primary_type, m.name)
    if m.provider_id:
        row = c.execute("SELECT id FROM places WHERE user_id = ? AND provider = ? AND provider_id = ?",
                        (user_id, m.provider, m.provider_id)).fetchone()
        if row:
            if not m.unsure:  # found again, this time beyond doubt
                c.execute("UPDATE places SET unsure = 0 WHERE id = ?", (row["id"],))
            return row["id"]
    # Same name ignoring spaces, case, accents and punctuation ("Bala ji Chole Kulche" = "Balaji Chole Kulche"), close by.
    key = places.name_key(m.name)
    if m.lat is not None and key:
        for row in c.execute("SELECT id, name, lat, lng FROM places WHERE user_id = ? AND lat BETWEEN ? AND ?",
                             (user_id, m.lat - 0.002, m.lat + 0.002)):
            if places.name_key(row["name"]) == key and _haversine_m(row["lat"], row["lng"], m.lat, m.lng) < 150:
                return row["id"]
    cur = c.execute(
        """INSERT INTO places (user_id, name, type, lat, lng, address, city, country, country_code, provider,
           provider_id, rating, rating_count, price_level, website, phone, maps_url, opening_hours, summary,
           details, unsure, created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)""",
        (user_id, m.name, ptype, m.lat, m.lng, m.address, m.city, m.country, m.country_code, m.provider,
         m.provider_id, m.rating, m.rating_count, m.price_level, m.website, m.phone, m.maps_url,
         extract.dumps(m.opening_hours), why or m.summary, extract.dumps(details), int(m.unsure), created_at or db.now()))
    return cur.lastrowid


def _progress(source_id: int, *, stage: str | None = None, checked: list | None = None, meta: dict | None = None) -> None:
    """Publish what the reader is doing, so the app can show live steps and the post's cover early."""
    sets, args = [], []
    if stage is not None:
        sets.append("stage=?"); args.append(stage)
    if checked is not None:
        sets.append("checked=?"); args.append(extract.dumps(checked))
    for k in ("title", "caption", "author", "thumbnail_url"):
        if meta and k in meta:
            sets.append(f"{k}=?"); args.append(meta[k])
    if sets:
        with db.session() as c:
            c.execute(f"UPDATE sources SET {', '.join(sets)} WHERE id=?", (*args, source_id))


def _locate(p: extract.ExtractedPlace, anchor, *, use_address: bool = False) -> tuple[places.Match | None, str]:
    """Find a named place on the map. With use_address, fall back to pinning the address given for it
    (street stalls are often not on the map). The second value is what an approximate pin sits at, else "".
    Raises httpx.HTTPError when the map search itself didn't work."""
    m = places.find(p.name, p.city, p.country, p.address_hint, near=anchor, kind=p.type)
    pinned_at = ""
    if m is None and use_address and p.address_hint.strip():
        hit = places.pin_address(p.address_hint, p.city, p.country, anchor)
        if hit:
            a, pinned_at = hit  # the spot's own listing data (phone, rating...) isn't the place's: keep only location
            m = places.Match(name=p.name, lat=a.lat, lng=a.lng, address=p.address_hint, city=a.city or p.city,
                             country=a.country or p.country, country_code=a.country_code, provider="address", unsure=a.unsure)
    if m is None:
        return None, ""
    if not pinned_at:
        m.name = p.name if len(p.name) <= len(m.name) + 10 else m.name
    m.city = m.city or p.city
    m.country = m.country or p.country
    return m, pinned_at


MAP_DOWN = "The map search isn't answering right now. We've kept this link and will pin it as soon as it does."


def _locate_all(named: list, anchor, *, use_address: bool = False) -> tuple[list, list[str], int, tuple | None]:
    """Look up every place a post names, one by one: a slow or failed lookup loses that one place, not the save.
    named is (place, evidence maker) pairs. Returns what was found, the names that weren't, how many lookups failed
    outright, and the anchor for the next search."""
    hits, missed, down = [], [], 0
    for p, evidence in named:
        if not p.name.strip():
            continue
        try:
            # An area alone isn't worth a pin in the middle of it, but a street, a number or a landmark is.
            m, approx = _locate(p, anchor, use_address=use_address or places.names_a_spot(p.address_hint))
        except httpx.HTTPError as e:
            log.warning("a map search failed: %s", type(e).__name__)
            m, approx, down = None, "", down + 1
        if m is None:
            missed.append(p.name.strip())
            continue
        anchor = anchor or (m.lat, m.lng)
        hits.append((m, p.type, p.why, _details(p), evidence(approx)))
    return hits, list(dict.fromkeys(missed)), down, anchor


def _details(p: extract.ExtractedPlace) -> dict:
    return {"recommended": p.recommended, "price_hint": p.price_hint}


def _claim_deep_search(source_id: int, user_id: int) -> bool:
    """Count one deep search against the daily limits, if there's room."""
    key = account.subject("dig", str(user_id))
    with db.session() as c:
        c.execute("BEGIN IMMEDIATE")  # two posts read at the same moment can't both take the last slot
        if account.spend(c, "dig", key, DIG_DAILY, DIG_DAILY_ALL):
            return False
        c.execute("UPDATE sources SET dug_at = ? WHERE id = ?", (db.now(), source_id))
        return True


def _not_found_message(result, checked: list[dict], hidden: bool) -> str:
    steps = {c["step"]: c for c in checked}
    if "limit" in steps:
        return (f"This post hides the place in its comments. Digging for it is limited to {DIG_DAILY} posts a day "
                "per person, and you've reached that today. Try again tomorrow, or type the place name below.")
    looked = []
    if "comments" in steps and "count" in steps["comments"]:
        n = steps["comments"]["count"]
        looked.append(f"{n} comment{'s' if n != 1 else ''}" if n else "the comments (there were none)")
    if "web" in steps and "error" not in steps["web"]:
        looked.append("the web")
    retry = "If you know it, type its name below and try again."
    if looked:
        where = "the caption, " + " and ".join(looked) if len(looked) > 1 else "the caption and " + looked[0]
        lead = "The creator keeps the place for the comments. " if hidden and "comments" not in steps else ""
        if hidden and "comments" in steps and "count" not in steps["comments"]:
            lead = f"The creator keeps the place for the comments, and we couldn't read them ({steps['comments']['error'].rstrip('.')}). "
        return f"{lead}We checked {where}, but couldn't tell which place this is. {retry}"
    if result.places:
        return "We found places in this post but couldn't locate them on the map."
    if hidden:
        return ("This post doesn't name the place: the creator asks you to comment or message for it. "
                "Once you know it, type the place name below and try again.")
    return "No places found in this post. If you know the place, type its name below and try again."


def _keep_cover(http: httpx.Client, url: str) -> bytes | None:
    """The post's cover, small, for keeping: the address a post gives for it stops working after a few days."""
    got = extract.fetch_image(http, url or "")
    return importer.shrink_cover(got[1]) if got else None


SAME_SPOT_M = 300  # a listing further than this from an exact pin is another place, whatever its name


def _maps_place(url: str, hint: dict, http: httpx.Client) -> places.Match:
    """The place a Google Maps link (or a Takeout entry: name, coordinates, address) points at.

    An exact pin is the truth: it is never moved, and a listing is only used for its details when it is right there.
    Without one (only the middle of the map, a rough area or nothing), the place is looked up by name near it."""
    pin = None
    try:
        pin = extract.parse_google_maps(url, http)
    except (extract.ExtractError, httpx.HTTPError, httpx.InvalidURL):
        if not hint.get("name"):
            raise
    name = hint.get("name") or (pin.name if pin else "")
    address = hint.get("address") or (pin.address if pin else "")
    exact = near = None
    if hint.get("lat") is not None and hint.get("lng") is not None:
        exact = (hint["lat"], hint["lng"])
    elif pin and pin.lat is not None:
        if pin.exact:
            exact = (pin.lat, pin.lng)
        else:
            near = (pin.lat, pin.lng)
    down = False

    def ask(fn, *args, **kw):
        """A map search that counts "slow or down" as "nothing found": the link's own pin may be enough."""
        nonlocal down
        try:
            return fn(*args, **kw)
        except httpx.HTTPError as e:
            down = True
            log.warning("map search failed, using the link's own pin: %s", type(e).__name__)
            return None

    def only_where(m: places.Match) -> places.Match:
        """Keep a listing's position and address, not the details: they belong to the building, not to our place."""
        m.provider_id = m.website = m.phone = m.summary = m.price_level = m.maps_url = ""
        m.rating = m.rating_count = None
        m.opening_hours = []
        return m

    if exact:
        m = ask(places.find, name, address_hint=address, near=exact, within_km=0.4) if name else None
        if m is not None and (m.lat is None or _haversine_m(m.lat, m.lng, *exact) > SAME_SPOT_M):
            m = None
        if m is None:
            m = ask(places.reverse, *exact)
            m = only_where(m) if m else places.Match(name, *exact, address=address, provider="import")
            m.name = name or m.name or "Dropped pin"
            m.primary_type = "" if name else m.primary_type
        m.name = name or m.name  # what the link calls it, not the nearest likeness ("Nandi Hills", not its playground)
        m.lat, m.lng = exact
        m.unsure = False
    else:
        m = ask(places.find, name, near=near, within_km=pin.rough_km) if near else None
        if m is None:
            m = ask(places.find, name, address_hint=address, near=near)
            if m and near and m.lat is not None and _haversine_m(m.lat, m.lng, *near) > 25_000:
                m = None  # a namesake in another town
            elif m and not address:
                m.unsure = True  # the first place of that name in the world: probably, but not surely, theirs
        if m is None and address:
            hit = ask(places.pin_address, address, "", "", near)
            if hit:
                m = only_where(hit[0])
                m.name, m.address, m.provider, m.primary_type, m.unsure = name, address, "address", "", True
        if m is None and near and not (down and pin.rough_km > 3):  # too rough to settle for while the map may be back
            m = ask(places.reverse, *near)
            m = only_where(m) if m else places.Match(name, *near, provider="import")
            m.name = name or m.name or "Dropped pin"
            m.primary_type = "" if name else m.primary_type
            m.lat, m.lng = near
            m.unsure = True
    if m is None:
        if down:
            raise extract.TryLater(MAP_DOWN)
        raise extract.ExtractError("We couldn't find this place on the map." if hint
                                   else "We couldn't find that place on the map.")
    if name and len(name) <= len(m.name) + 10 and hint:
        m.name = name
    if address and not m.address:
        m.address = address
    return m


def process_source(source_id: int, pasted: str | None = None, *, dig: bool = True) -> str:
    """Background job: read the link, find places, save them. Never raises.

    Order of looking, cheapest first: the caption (and any text the user typed); then, only for posts that
    clearly feature one place they don't name, the comments (Instagram, via Apify) and finally the web.
    dig=False skips those paid steps (imports read hundreds of posts at once).

    Returns how it went: done | failed | later (kept, to be tried again) | outage (the same, and any other link
    would fail too) | gone (deleted meanwhile)."""
    with db.session() as c:
        s = c.execute("SELECT * FROM sources WHERE id = ?", (source_id,)).fetchone()
    if not s:
        return "gone"
    if pasted is None:
        pasted = s["pasted"] or ""
    hint = json.loads(s["hint"]) if s["hint"] else {}
    retry = s["retry_since"] is not None
    found: list[tuple[places.Match, str, str, dict, locate.Evidence]] = []
    missed: list[str] = []
    down = 0  # map searches that didn't work, as opposed to finding nothing
    meta: dict = {}
    checked: list[dict] = []
    cover = None
    post_url = s["url"]

    def seen(via: str, **kw):
        return lambda approx: locate.Evidence(via=via, approximate=bool(approx), pinned_at=approx, **kw)

    try:
        # Every request, redirects included, must stay on the public internet (see netguard).
        with httpx.Client(timeout=httpx.Timeout(15, connect=8), max_redirects=8, headers={"User-Agent": extract.BROWSER_UA},
                          event_hooks={"request": [netguard.guard]}) as http:
            if s["kind"] == "google_maps":
                m = _maps_place(s["url"], hint, http)
                found.append((m, "other", "", {}, locate.Evidence(via="maps")))
                meta = {"title": hint.get("name") or m.name}
            elif s["kind"] == "screenshot":
                meta = {"title": "Screenshot", "thumbnail_url": s["thumbnail_url"]}
                _progress(source_id, stage="caption")
                result = importer.read_screenshot(s["url"].split(":", 1)[1])
                meta["summary"] = result.summary
                found, missed, down, _ = _locate_all([(p, seen("screenshot")) for p in result.places], None,
                                                     use_address=True)
                checked.append({"step": "caption", "found": len(found)})
                if not found:
                    if down:
                        raise extract.TryLater(MAP_DOWN)
                    raise extract.ExtractError("We couldn't find places in this screenshot." if not result.places
                                               else "We read places in this screenshot but couldn't find them on the map.")
            else:
                if s["import_id"] and s["kind"] == "instagram":
                    importer.pace_instagram()
                digging_possible = s["kind"] == "instagram" and locate.comments_available()
                try:
                    content = extract.read_link(s["url"], s["kind"], http)
                except extract.ExtractError:
                    if not (pasted or digging_possible):  # nothing to go on
                        raise
                    content = extract.Content()  # the typed text, or the comments, may be enough
                post_url = content.url or s["url"]
                meta = {"title": content.title, "caption": content.caption, "author": content.author,
                        "thumbnail_url": content.thumbnail_url}
                _progress(source_id, stage="caption", meta=meta)

                # 1. caption and typed text
                unread = not (content.caption or content.title or content.body or content.extra or pasted)
                result = extract.Extraction(summary="", places=[]) if unread else extract.extract_places(
                    extract.content_to_prompt(s["kind"], post_url, content, pasted))
                meta["summary"] = result.summary
                via = "pasted" if pasted else "caption"
                found, missed, down, anchor = _locate_all([(p, seen(via)) for p in result.places], None,
                                                          use_address=bool(pasted))
                checked.append({"step": "caption", "found": len(found)})
                if not found and down:  # it names its places: no use digging, only the map is missing
                    raise extract.TryLater(MAP_DOWN)

                hidden = extract.hides_location(" ".join([content.caption, content.title, pasted]))
                worth_digging = dig and not found and (result.unnamed_place or hidden or bool(result.places) or unread)
                if retry and s["dug_at"]:
                    worth_digging = False  # already paid for on an earlier try
                if worth_digging and (digging_possible or extract.ai_available()):
                    if not _claim_deep_search(source_id, s["user_id"]):
                        worth_digging = False
                        checked.append({"step": "limit"})
                waiting: extract.TryLater | None = None

                # 2. comments
                if worth_digging and digging_possible:
                    _progress(source_id, stage="comments", checked=checked)
                    try:
                        comments = locate.fetch_instagram_comments(post_url, content.author, http)
                        named = [(p, seen("comment", author=cm.author, quote=cm.text[:600], is_creator=cm.is_creator))
                                 for p, cm in locate.places_from_comments(s["kind"], post_url, content, comments)]
                        found, more, down, anchor = _locate_all(named, anchor, use_address=True)
                        missed = more if found else list(dict.fromkeys(missed + more))
                        checked.append({"step": "comments", "count": len(comments), "found": len(found)})
                    except extract.TryLater as e:
                        waiting = e
                        checked.append({"step": "comments", "error": str(e)})
                    except (locate.LocateError, extract.ExtractError) as e:
                        checked.append({"step": "comments", "error": str(e)})

                # 3. the web (cover image + search)
                if worth_digging and not found and not waiting and extract.ai_available():
                    _progress(source_id, stage="web", checked=checked)
                    try:
                        w = locate.find_on_web(s["kind"], post_url, content, http)
                        if w:
                            p = extract.ExtractedPlace(name=w.name, type=w.type, city=w.city, country=w.country,
                                                       address_hint=w.address, why="", recommended=[], price_hint="")
                            found, more, broke, _ = _locate_all(
                                [(p, seen("web", url=w.evidence_url, note=w.evidence))], anchor, use_address=True)
                            missed = more if found else list(dict.fromkeys(missed + more))
                            down += broke
                        checked.append({"step": "web", "found": len(found)})
                    except extract.TryLater as e:
                        waiting = e
                        checked.append({"step": "web", "error": str(e)})
                    except extract.ExtractError as e:
                        checked.append({"step": "web", "error": str(e)})

                if not found:
                    if waiting or down:
                        if waiting:  # the deep search was cut short, so the next try may do it again
                            with db.session() as c:
                                c.execute("UPDATE sources SET dug_at = NULL WHERE id = ?", (source_id,))
                        raise waiting or extract.TryLater(MAP_DOWN)
                    if not dig and s["import_id"] and (result.unnamed_place or hidden or unread):
                        checked.append({"step": "skipped_dig"})  # the import can dig for these one at a time
                    raise extract.ExtractError(_not_found_message(result, checked, hidden))
                cover = _keep_cover(http, content.thumbnail_url)
        # File the save into a list (outside the write transaction: it may ask Claude). Saves imported from a
        # collection or Maps list go in a list of the same name.
        pick = None
        summary = [{"name": m.name, "type": ptype, "city": m.city, "country": m.country, "why": why}
                   for m, ptype, why, _d, _e in found]
        with db.session() as c:
            u = c.execute("SELECT auto_lists FROM users WHERE id = ?", (s["user_id"],)).fetchone()
        if s["list_hint"]:
            pick = {"id": None, "title": s["list_hint"], "emoji": autolist.fallback_pick(summary)[1], "auto": False}
        elif u and u["auto_lists"]:
            _progress(source_id, stage="sorting", checked=checked)
            pick = autolist.choose(s["user_id"], meta, summary)
        with db.session() as c:
            c.execute("BEGIN IMMEDIATE")
            old = c.execute("SELECT thumbnail_url FROM sources WHERE id = ?", (source_id,)).fetchone()
            if not old:  # they deleted the link while it was being read: it isn't wanted any more
                return "gone"
            pids = []
            for m, ptype, why, details, ev in found:
                pid = _upsert_place(c, s["user_id"], m, ptype, why, details, created_at=s["created_at"])
                pids.append(pid)
                c.execute("INSERT OR IGNORE INTO place_sources (place_id, source_id, evidence) VALUES (?,?,?)",
                          (pid, source_id, ev.to_json()))
                if hint.get("note"):
                    c.execute("UPDATE places SET note = ? WHERE id = ? AND (note IS NULL OR note = '')", (hint["note"], pid))
            list_id = autolist.file_into(c, s["user_id"], pick, pids) if pick else None
            thumb = meta.get("thumbnail_url")
            if cover:
                before = db.media_token(s["thumbnail_url"])  # our copy from an earlier reading of the same link
                if before and s["kind"] != "screenshot":
                    c.execute("DELETE FROM media WHERE token = ? AND user_id = ?", (before, s["user_id"]))
                thumb = importer.keep_picture(c, s["user_id"], cover)
            c.execute(
                "UPDATE sources SET status='done', stage=NULL, error=NULL, checked=?, missed=?, title=?, caption=?, author=?, "
                "thumbnail_url=?, summary=?, completed_at=?, list_id=?, retry_at=NULL, retry_since=NULL, url=?, "
                "alias=CASE WHEN url != ? THEN url ELSE alias END WHERE id=?",
                (extract.dumps(checked), extract.dumps(missed), meta.get("title"), meta.get("caption"), meta.get("author"),
                 thumb, meta.get("summary"), db.now(), list_id, post_url, post_url, source_id))
        return "done"
    except extract.TryLater as e:
        return _keep_for_later(source_id, e, meta, checked, missed)
    except extract.ExtractError as e:
        return _fail(source_id, str(e), meta, checked, missed)
    except httpx.InvalidURL:
        return _fail(source_id, "We couldn't read anything from that link.", meta, checked, missed)
    except httpx.HTTPError as e:  # a short link that wouldn't open, a site that hung up
        log.warning("reading source %s failed: %s", source_id, type(e).__name__)
        if isinstance(e, netguard.BlockedURL):
            return _fail(source_id, "We couldn't read anything from that link.", meta, checked, missed)
        return _keep_for_later(source_id, extract.SiteDown("That link isn't opening right now. We've kept it and will "
                                                           "try again soon."), meta, checked, missed)
    except Exception:  # noqa: BLE001 - background job must record every failure
        logging.getLogger("spotlist.links").exception("reading source %s failed", source_id)
        return _fail(source_id, "We couldn't read this link. Try again in a moment.", meta, checked, missed)


def _keep_for_later(source_id: int, e: extract.TryLater, meta: dict, checked: list, missed: list) -> str:
    """The post is fine but we couldn't read or place it just now: keep it, and try again by ourselves."""
    now = db.now()
    with db.session() as c:
        r = c.execute("SELECT retry_since FROM sources WHERE id = ?", (source_id,)).fetchone()
        if not r:
            return "gone"
    since = r["retry_since"] or now
    at = reader.next_try(since, now)
    if at is None:
        return _fail(source_id, reader.GAVE_UP, meta, checked, missed)
    if e.outage:
        at = now + reader.RETRY_FIRST  # it ends for all links at once, so look often
    if _fail(source_id, str(e), meta, checked, missed, retry=(at, since)) == "done":
        return "done"
    return "outage" if e.outage else "later"


def _fail(source_id: int, message: str, meta: dict, checked: list | None = None, missed: list | None = None,
          retry: tuple[float, float] | None = None) -> str:
    """Record a failure, keeping whatever was read, so the app can show the caption back and a retry has context.
    A link read again (with typed text, say) that already has places keeps them, and stays done."""
    with db.session() as c:
        s = c.execute("SELECT * FROM sources WHERE id = ?", (source_id,)).fetchone()
        if not s:
            return "gone"
        if _has_places(c, s):
            c.execute("UPDATE sources SET status='done', stage=NULL, error=NULL, retry_at=NULL, retry_since=NULL, "
                      "completed_at=? WHERE id=?", (db.now(), source_id))
            return "done"
        kept = {k: meta.get(k) or s[k] for k in ("title", "caption", "author", "thumbnail_url")}
        c.execute("UPDATE sources SET status='failed', stage=NULL, error=?, checked=?, missed=?, title=?, caption=?, author=?, "
                  "thumbnail_url=?, summary=?, completed_at=?, retry_at=?, retry_since=? WHERE id=?",
                  (message, extract.dumps(checked or []), extract.dumps(missed or []), kept["title"], kept["caption"],
                   kept["author"], kept["thumbnail_url"], meta.get("summary"), db.now(),
                   *(retry or (None, None)), source_id))
    return "failed"


# ------------------------------------------------------------------ places
def _can_see_place(c, user_id: int, pid: int) -> sqlite3.Row | None:
    """Your own place, one in a list you're a member of, or a friend's that they share with friends."""
    return c.execute(
        """SELECT p.* FROM places p WHERE p.id = ? AND (p.user_id = ? OR EXISTS (
             SELECT 1 FROM collection_items ci JOIN collection_members cm ON cm.collection_id = ci.collection_id
             WHERE ci.place_id = p.id AND cm.user_id = ?))""", (pid, user_id, user_id)).fetchone() \
        or friends.can_see(c, user_id, pid)


@app.get("/api/places")
def list_places(q: str = "", city: str = "", country: str = "", type: str = "", liked: bool | None = None,
                visited: bool | None = None, u=Depends(current_user)):
    sql, args = "SELECT * FROM places WHERE user_id = ?", [u["id"]]
    if q:
        sql += " AND (name LIKE ? OR city LIKE ? OR country LIKE ? OR summary LIKE ? OR note LIKE ?)"
        args += [f"%{q}%"] * 5
    for col, val in (("city", city), ("country", country), ("type", type)):
        if val:
            sql += f" AND {col} = ?"
            args.append(val)
    if liked is not None:
        sql += " AND liked = ?"
        args.append(int(liked))
    if visited is not None:
        sql += " AND visited = ?"
        args.append(int(visited))
    with db.session() as c:
        return db.own_places(c, c.execute(sql + " ORDER BY created_at DESC", args).fetchall())


@app.get("/api/places/cities")
def cities(u=Depends(current_user)):
    with db.session() as c:
        rows = c.execute(
            "SELECT country, country_code, city, COUNT(*) n, AVG(lat) lat, AVG(lng) lng FROM places "
            "WHERE user_id = ? GROUP BY country, city ORDER BY country, n DESC", (u["id"],)).fetchall()
    out: dict = {}
    for r in rows:
        k = r["country"] or "Unknown"
        g = out.setdefault(k, {"country": k, "country_code": r["country_code"] or "", "count": 0, "cities": []})
        g["count"] += r["n"]
        g["cities"].append({"city": r["city"] or "Unknown", "count": r["n"], "lat": r["lat"], "lng": r["lng"]})
    return sorted(out.values(), key=lambda g: -g["count"])


@app.get("/api/places/nearby")
def nearby(lat: float, lng: float, radius_m: float = 1500, u=Depends(current_user)):
    with db.session() as c:
        rows = c.execute("SELECT * FROM places WHERE user_id = ? AND lat IS NOT NULL", (u["id"],)).fetchall()
        far = {r["id"]: _haversine_m(lat, lng, r["lat"], r["lng"]) for r in rows}
        hits = db.own_places(c, [r for r in rows if far[r["id"]] <= radius_m])
    for h in hits:
        h["distance_m"] = round(far[h["id"]])
    return sorted(hits, key=lambda h: h["distance_m"])


@app.get("/api/places/search")
def search_places(q: str, lat: float | None = None, lng: float | None = None, u=Depends(current_user)):
    """Look up a place to save by hand (not from a link)."""
    near = (lat, lng) if lat is not None and lng is not None else None
    try:
        hits = places.search(q, near, 8)
    except httpx.HTTPError:
        raise HTTPException(502, "Place search is unavailable right now")
    seen, out = set(), []
    for h in hits:  # the map often has a place twice (the building and the point in it): two rows nobody can tell apart
        key = (places.name_key(h.name) or h.name, h.address or (h.lat, h.lng))
        if key not in seen:
            seen.add(key)
            out.append(places.public(h))
    return out


@app.get("/api/places/at")
def place_at(lat: float = Query(ge=-90, le=90), lng: float = Query(ge=-180, le=180), u=Depends(current_user)):
    """What the map says about a spot someone pressed: its address, and the name of what stands there, if anything."""
    m = _whats_at(lat, lng)
    if m is None:
        return {"name": "", "address": "", "city": "", "country": "", "country_code": ""}
    named = not m.nameless and m.category not in ("highway", "place", "boundary", "building", "landuse")
    address = ", ".join(x for x in (m.name, m.address) if x) if m.nameless else m.address  # a bench on Church Street
    return {"name": m.name if named else "", "address": address, "city": m.city, "country": m.country, "country_code": m.country_code}


def _whats_at(lat: float, lng: float) -> places.Match | None:
    try:
        return places.reverse(round(lat, 5), round(lng, 5))  # about a metre: the same spot asked twice is one question
    except httpx.HTTPError:
        return None


class ManualPlaceIn(BaseModel):
    name: str = Field(max_length=200)
    lat: float = Field(ge=-90, le=90)
    lng: float = Field(ge=-180, le=180)
    address: str = Field(default="", max_length=500)
    city: str = Field(default="", max_length=200)
    country: str = Field(default="", max_length=200)
    country_code: str = Field(default="", max_length=8)
    provider: str = Field(default="", max_length=20)  # "own": they put the pin there themselves
    provider_id: str = Field(default="", max_length=300)
    primary_type: str = Field(default="", max_length=60)
    type: extract.PlaceType | None = None
    note: str = Field(default="", max_length=2000)


@app.post("/api/places", status_code=201)
def save_place(body: ManualPlaceIn, u=Depends(current_user)):
    if not body.name.strip():
        raise HTTPException(422, "Give the place a name")
    m = places.Match(**body.model_dump(exclude={"type", "note"}))
    m.name = m.name.strip()
    if m.provider == "own" and not m.city and (at := _whats_at(m.lat, m.lng)):  # without a city it sorts under none
        m.address, m.city, m.country, m.country_code = m.address or at.address, at.city, at.country, at.country_code
    with db.session() as c:
        pid = _upsert_place(c, u["id"], m, body.type or "other", "", {})
        if body.note.strip():
            c.execute("UPDATE places SET note = ? WHERE id = ? AND COALESCE(note, '') = ''", (body.note.strip(), pid))
        return db.own_place(c, c.execute("SELECT * FROM places WHERE id = ?", (pid,)).fetchone())


def _pin_is_right(c, pid: int) -> None:
    """The person has said where it is, so its posts no longer call the pin approximate."""
    for r in c.execute("SELECT source_id, evidence FROM place_sources WHERE place_id = ?", (pid,)).fetchall():
        ev = json.loads(r["evidence"]) if r["evidence"] else {}
        if ev.pop("approximate", None) or "pinned_at" in ev:
            ev.pop("pinned_at", None)
            c.execute("UPDATE place_sources SET evidence = ? WHERE place_id = ? AND source_id = ?",
                      (extract.dumps(ev), pid, r["source_id"]))


@app.post("/api/places/{pid}/relocate")
def relocate_place(pid: int, body: ManualPlaceIn, u=Depends(current_user)):
    """Move a save to the spot the person picked, for when we pinned the wrong branch or only guessed. It stays the
    same save: name, note, lists, rating and the posts it came from are kept. What the old spot's listing said goes."""
    with db.session() as c:
        p = c.execute("SELECT * FROM places WHERE id = ? AND user_id = ?", (pid, u["id"])).fetchone()
        if not p:
            raise HTTPException(404, "Not found")
        kind = p["type"] if p["type"] != "other" else places.kind_of(body.primary_type, p["name"])
        c.execute("UPDATE places SET name = ?, type = ?, lat = ?, lng = ?, address = ?, city = ?, country = ?, "
                  "country_code = ?, provider = ?, provider_id = ?, rating = NULL, rating_count = NULL, price_level = '', "
                  "website = '', phone = '', maps_url = '', opening_hours = '[]', unsure = 0 WHERE id = ?",
                  (p["name"].strip() or body.name.strip() or "Saved place", kind, body.lat, body.lng, body.address,
                   body.city, body.country, body.country_code, body.provider, body.provider_id, pid))
        _pin_is_right(c, pid)
        return db.own_place(c, c.execute("SELECT * FROM places WHERE id = ?", (pid,)).fetchone())


@app.get("/api/places/{pid}")
def get_place(pid: int, u=Depends(current_user)):
    with db.session() as c:
        p = _can_see_place(c, u["id"], pid)
        if not p:
            raise HTTPException(404, "Not found")
        mine = p["user_id"] == u["id"]
        out = db.own_place(c, p) if mine else friends.public_places(c, [p])[0]
        out["mine"] = mine
        # another person's imported screenshots can show their chats or photos: only the owner sees those
        out["sources"] = [dict(r) for r in c.execute(
            "SELECT s.id, s.url, s.kind, s.title, s.author, s.thumbnail_url, ps.evidence FROM sources s "
            "JOIN place_sources ps ON ps.source_id = s.id WHERE ps.place_id = ?" + ("" if mine else
            " AND s.kind != 'screenshot'") + " ORDER BY s.created_at, s.id", (pid,))]
        for src in out["sources"]:
            src["evidence"] = json.loads(src["evidence"]) if src["evidence"] else {}
            src["thumbnail_url"] = db.media_url(src["thumbnail_url"])
        out["collections"] = [dict(r) for r in c.execute(
            "SELECT c.id, c.title, c.emoji, c.tone FROM collections c JOIN collection_items ci ON ci.collection_id = c.id "
            "JOIN collection_members cm ON cm.collection_id = c.id AND cm.user_id = ? WHERE ci.place_id = ?",
            (u["id"], pid))]
        out["friends"] = friends.friends_with(c, u["id"], p)
        if not mine:
            owner = c.execute("SELECT id, display_name FROM users WHERE id = ?", (p["user_id"],)).fetchone()
            out["owner"] = {"id": owner["id"], "display_name": owner["display_name"]}
            out["my_copy"] = friends.mine_matching(c, u["id"], p)
    return out


@app.get("/api/places/{pid}/live")
def place_live(pid: int, u=Depends(current_user)):
    """Rating, opening hours, phone and website, fetched fresh from Google when the place is opened: Google's
    terms don't allow keeping them. Empty for places that aren't Google's, or when the daily allowance is used."""
    with db.session() as c:
        p = _can_see_place(c, u["id"], pid)
        if not p:
            raise HTTPException(404, "Not found")
        if p["provider"] != "google" or not p["provider_id"] or places.provider_name() != "google":
            return {}
        who = account.subject("user", str(u["id"]))
        if account.over_limit(c, "live_user", who):
            return {}
        account.record(c, "live_user", who)
    try:
        return places.live_details(p["provider_id"])
    except httpx.HTTPError:
        return {}


GOOGLE_PIN_DAYS = 25  # Google lets us keep a place's coordinates for 30 days; renew them before that


def refresh_google_places(batch: int = 500) -> int:
    """Renews the pins of Google places last checked GOOGLE_PIN_DAYS ago or more. Returns how many it renewed."""
    if places.provider_name() != "google":
        return 0
    with db.session() as c:
        due = c.execute(
            "SELECT id, provider_id FROM places WHERE provider = 'google' AND provider_id != '' "
            "AND COALESCE(provider_checked_at, created_at) < ? ORDER BY COALESCE(provider_checked_at, created_at) "
            "LIMIT ?", (db.now() - GOOGLE_PIN_DAYS * DAY, batch)).fetchall()
    done = 0
    for row in due:
        try:
            fresh = places.refresh_location(row["provider_id"])
        except httpx.HTTPError:
            continue  # try again tomorrow
        with db.session() as c:
            if fresh:
                lat, lng, address = fresh
                c.execute("UPDATE places SET lat = ?, lng = ?, address = COALESCE(NULLIF(?, ''), address), "
                          "provider_checked_at = ? WHERE id = ?", (lat, lng, address, db.now(), row["id"]))
            else:
                c.execute("UPDATE places SET provider_checked_at = ? WHERE id = ?", (db.now(), row["id"]))
        done += 1
    return done


def _refresh_loop() -> None:
    time.sleep(600)  # let the server settle after a deploy
    while True:
        try:
            n = refresh_google_places()
            if n:
                log.info("renewed %d Google place pins", n)
        except Exception:
            log.exception("renewing Google place pins failed")
        time.sleep(DAY)


class PlacePatch(BaseModel):
    liked: bool | None = None
    visited: bool | None = None
    note: str | None = Field(default=None, max_length=5000)
    type: extract.PlaceType | None = None
    unsure: Literal[False] | None = None  # "yes, that's the right spot"


@app.patch("/api/places/{pid}")
def patch_place(pid: int, body: PlacePatch, u=Depends(current_user)):
    fields = body.model_dump(exclude_none=True)
    with db.session() as c:
        if not c.execute("SELECT 1 FROM places WHERE id = ? AND user_id = ?", (pid, u["id"])).fetchone():
            raise HTTPException(404, "Not found")
        for k, v in fields.items():
            c.execute(f"UPDATE places SET {k} = ? WHERE id = ?", (int(v) if isinstance(v, bool) else v, pid))
        if "unsure" in fields:
            _pin_is_right(c, pid)
        if "visited" in fields:
            c.execute("UPDATE places SET visited_at = CASE WHEN visited = 1 THEN COALESCE(visited_at, ?) END "
                      "WHERE id = ?", (db.now(), pid))
            if not fields["visited"]:
                ratings.clear(c, pid)  # not been after all: no verdict either
        return db.own_place(c, c.execute("SELECT * FROM places WHERE id = ?", (pid,)).fetchone())


class RateIn(BaseModel):
    verdict: Literal["loved", "fine", "meh"]
    position: int = Field(ge=0, le=100000)  # 0 = better than every other place with this verdict


@app.post("/api/places/{pid}/rate")
def rate_place(pid: int, body: RateIn, u=Depends(current_user)):
    with db.session() as c:
        if not c.execute("SELECT 1 FROM places WHERE id = ? AND user_id = ?", (pid, u["id"])).fetchone():
            raise HTTPException(404, "Not found")
        ratings.rate(c, u["id"], pid, body.verdict, body.position)
        return db.own_place(c, c.execute("SELECT * FROM places WHERE id = ?", (pid,)).fetchone())


def _recap_args(year: int | None, tz: int) -> tuple[int, int]:
    tz = max(-14 * 60, min(14 * 60, tz))
    if year is None:
        year = time.gmtime(time.time() + tz * 60).tm_year
    if not 2000 <= year <= 2100:
        raise HTTPException(422, "year out of range")
    return year, tz


@app.get("/api/recap")
def get_recap(year: int | None = None, tz: int = 0, u=Depends(current_user)):
    year, tz = _recap_args(year, tz)
    with db.session() as c:
        return ratings.recap(c, u["id"], year, tz)


@app.get("/api/recap/card.jpg")
def recap_card(year: int | None = None, tz: int = 0, u=Depends(current_user)):
    year, tz = _recap_args(year, tz)
    with db.session() as c:
        d = ratings.recap(c, u["id"], year, tz)
    return Response(ratings.render_card(d, u["display_name"] or ""), media_type="image/jpeg",
                    headers={"Cache-Control": "private, no-store"})


@app.delete("/api/places/{pid}", status_code=204)
def delete_place(pid: int, u=Depends(current_user)):
    with db.session() as c:
        c.execute("DELETE FROM places WHERE id = ? AND user_id = ?", (pid, u["id"]))


# ------------------------------------------------------------------ collections (shared lists)
def _member_role(c, cid: int, uid: int) -> str | None:
    r = c.execute("SELECT role FROM collection_members WHERE collection_id = ? AND user_id = ?", (cid, uid)).fetchone()
    return r["role"] if r else None


# Whose names and places the viewer doesn't get in a list they share: people they blocked, and suspended people.
HIDDEN = "SELECT blocked_id FROM blocks WHERE user_id = ? UNION SELECT id FROM users WHERE suspended_at IS NOT NULL"


def _collection_out(c, col: sqlite3.Row, uid: int, with_items: bool = False) -> dict:
    d = dict(col)
    d["is_public"] = bool(d["is_public"])
    d["auto"] = bool(d.get("auto"))
    d["friends_visible"] = bool(d.get("friends_visible", 1))
    d["role"] = _member_role(c, col["id"], uid)
    if d["role"] != "owner":
        d.pop("invite_code", None)
    d["members"] = [dict(r) for r in c.execute(
        "SELECT u.id, u.display_name, u.username, cm.role FROM collection_members cm JOIN users u ON u.id = cm.user_id "
        f"WHERE cm.collection_id = ? AND u.id NOT IN ({HIDDEN}) ORDER BY cm.joined_at", (col["id"], uid))]
    d["count"] = c.execute(
        "SELECT COUNT(*) FROM collection_items ci JOIN places p ON p.id = ci.place_id WHERE ci.collection_id = ? "
        f"AND p.user_id NOT IN ({HIDDEN})", (col["id"], uid)).fetchone()[0]
    d["cities"] = [r[0] for r in c.execute(
        "SELECT p.city FROM collection_items ci JOIN places p ON p.id = ci.place_id WHERE ci.collection_id = ? "
        "AND p.city != '' GROUP BY p.city ORDER BY COUNT(*) DESC LIMIT 3", (col["id"],))]
    d["city_count"] = c.execute(
        "SELECT COUNT(DISTINCT p.city) FROM collection_items ci JOIN places p ON p.id = ci.place_id "
        "WHERE ci.collection_id = ? AND p.city != ''", (col["id"],)).fetchone()[0]
    days, start, rev = d.pop("plan_days"), d.pop("plan_start"), d.pop("plan_rev")
    d["plan"] = {"days": days, "start": start, "rev": rev} if days else None
    if with_items:
        rows = c.execute(
            "SELECT p.*, ci.added_by FROM collection_items ci JOIN places p ON p.id = ci.place_id "
            f"WHERE ci.collection_id = ? AND p.user_id NOT IN ({HIDDEN}) ORDER BY ci.created_at DESC",
            (col["id"], uid)).fetchall()
        mine = {p["id"]: p for p in db.own_places(c, [r for r in rows if r["user_id"] == uid])}
        theirs = {p["id"]: p for p in friends.public_places(c, [r for r in rows if r["user_id"] != uid])}
        d["items"] = [{**(mine.get(r["id"]) or theirs[r["id"]]), "added_by": r["added_by"]} for r in rows]
        if days:
            on = plans.stops(c, col["id"])
            for p in d["items"]:
                if s := on.get(p["id"]):
                    p["day"], p["pos"] = s["day"], s["pos"]
    return d


class CollectionIn(BaseModel):
    title: str = Field(min_length=1, max_length=80)
    emoji: str | None = Field(default=None, max_length=8)
    is_public: bool = False


@app.get("/api/collections")
def list_collections(u=Depends(current_user)):
    with db.session() as c:
        rows = c.execute(
            "SELECT c.* FROM collections c JOIN collection_members cm ON cm.collection_id = c.id "
            "WHERE cm.user_id = ? ORDER BY c.created_at DESC", (u["id"],)).fetchall()
        return [_collection_out(c, r, u["id"]) for r in rows]


@app.post("/api/collections", status_code=201)
def create_collection(body: CollectionIn, u=Depends(current_user)):
    with db.session() as c:
        cur = c.execute("INSERT INTO collections (owner_id, title, emoji, is_public, invite_code, created_at, tone) "
                        "VALUES (?,?,?,?,?,?,?)",
                        (u["id"], body.title.strip(), body.emoji, int(body.is_public), secrets.token_urlsafe(8), db.now(),
                         db.next_tone(c, u["id"])))
        c.execute("INSERT INTO collection_members VALUES (?,?,?,?)", (cur.lastrowid, u["id"], "owner", db.now()))
        return _collection_out(c, c.execute("SELECT * FROM collections WHERE id = ?", (cur.lastrowid,)).fetchone(), u["id"])


def _get_collection(c, cid: int, uid: int, need: str = "member") -> sqlite3.Row:
    col = c.execute("SELECT * FROM collections WHERE id = ?", (cid,)).fetchone()
    role = _member_role(c, cid, uid) if col else None
    if not col or (role is None and not (need == "view" and col["is_public"])):
        raise HTTPException(404, "Not found")
    if need == "owner" and role != "owner":
        raise HTTPException(403, "Only the owner can do that")
    return col


@app.get("/api/collections/{cid}")
def get_collection(cid: int, u=Depends(current_user)):
    with db.session() as c:
        return _collection_out(c, _get_collection(c, cid, u["id"], "view"), u["id"], with_items=True)


class CollectionPatch(BaseModel):
    title: str | None = Field(default=None, min_length=1, max_length=80)
    emoji: str | None = Field(default=None, max_length=8)
    is_public: bool | None = None
    friends_visible: bool | None = None


@app.patch("/api/collections/{cid}")
def patch_collection(cid: int, body: CollectionPatch, u=Depends(current_user)):
    with db.session() as c:
        _get_collection(c, cid, u["id"], "owner")
        for k, v in body.model_dump(exclude_none=True).items():
            c.execute(f"UPDATE collections SET {k} = ? WHERE id = ?", (int(v) if isinstance(v, bool) else v, cid))
        return _collection_out(c, _get_collection(c, cid, u["id"]), u["id"])


@app.delete("/api/collections/{cid}", status_code=204)
def delete_collection(cid: int, u=Depends(current_user)):
    with db.session() as c:
        _get_collection(c, cid, u["id"], "owner")
        c.execute("DELETE FROM collections WHERE id = ?", (cid,))


class ItemsIn(BaseModel):
    place_ids: list[int] = Field(min_length=1, max_length=500)


@app.post("/api/collections/{cid}/items")
def add_items(cid: int, body: ItemsIn, u=Depends(current_user)):
    with db.session() as c:
        _get_collection(c, cid, u["id"])
        added = 0
        for pid in body.place_ids:
            if not _can_see_place(c, u["id"], pid):
                raise HTTPException(404, f"Place {pid} not found")
            added += c.execute("INSERT OR IGNORE INTO collection_items VALUES (?,?,?,?)",
                               (cid, pid, u["id"], db.now())).rowcount
        return {"added": added}


@app.delete("/api/collections/{cid}/items/{pid}", status_code=204)
def remove_item(cid: int, pid: int, u=Depends(current_user)):
    with db.session() as c:
        _get_collection(c, cid, u["id"])
        c.execute("DELETE FROM collection_items WHERE collection_id = ? AND place_id = ?", (cid, pid))


class StopIn(BaseModel):
    place_id: int
    day: int = Field(ge=1, le=plans.MAX_DAYS)


class PlanIn(BaseModel):
    days: int = Field(ge=1, le=plans.MAX_DAYS)
    start: dt.date | None = None
    stops: list[StopIn] = Field(default_factory=list, max_length=1000)  # in visiting order
    rev: int | None = None  # the plan_rev this was made from; left out, it overwrites


@app.put("/api/collections/{cid}/plan")
def save_plan(cid: int, body: PlanIn, u=Depends(current_user)):
    """Plan the list as a trip, or change its plan. Anyone in the list can."""
    if any(s.day > body.days for s in body.stops):
        raise HTTPException(422, "That day isn't part of the trip")
    if body.start and not 2000 <= body.start.year <= 2100:
        raise HTTPException(422, "Pick a date closer to now")
    with db.session() as c:
        _get_collection(c, cid, u["id"])
        unseen = {r[0] for r in c.execute(
            "SELECT ci.place_id FROM collection_items ci JOIN places p ON p.id = ci.place_id WHERE ci.collection_id = ? "
            f"AND p.user_id IN ({HIDDEN})", (cid, u["id"]))}
        try:
            plans.save(c, cid, body.days, body.start, [(s.place_id, s.day) for s in body.stops], body.rev, unseen)
        except plans.Changed:
            raise HTTPException(409, "Someone just changed this plan. Here is the latest.")
        return _collection_out(c, _get_collection(c, cid, u["id"]), u["id"], with_items=True)


@app.delete("/api/collections/{cid}/plan")
def clear_plan(cid: int, u=Depends(current_user)):
    """Back to a plain list. The places stay."""
    with db.session() as c:
        _get_collection(c, cid, u["id"])
        plans.clear(c, cid)
        return _collection_out(c, _get_collection(c, cid, u["id"]), u["id"], with_items=True)


@app.post("/api/collections/join/{code}")
def join_collection(code: str, u=Depends(current_user)):
    with db.session() as c:
        col = c.execute("SELECT * FROM collections WHERE invite_code = ?", (code,)).fetchone()
        if not col or safety.blocks(c, col["owner_id"], u["id"]):  # being blocked looks like a link that ran out
            raise HTTPException(404, "This invite link isn't valid anymore")
        if safety.blocks(c, u["id"], col["owner_id"]):
            raise HTTPException(409, "You blocked the person whose list this is. Unblock them in Settings first.")
        c.execute("INSERT OR IGNORE INTO collection_members VALUES (?,?,?,?)", (col["id"], u["id"], "editor", db.now()))
        return _collection_out(c, col, u["id"])


@app.post("/api/collections/{cid}/leave", status_code=204)
def leave_collection(cid: int, u=Depends(current_user)):
    with db.session() as c:
        col = _get_collection(c, cid, u["id"])
        if col["owner_id"] == u["id"]:
            raise HTTPException(400, "The owner can't leave; delete the list instead")
        c.execute("DELETE FROM collection_members WHERE collection_id = ? AND user_id = ?", (cid, u["id"]))


@app.delete("/api/collections/{cid}/members/{uid}", status_code=204)
def remove_member(cid: int, uid: int, u=Depends(current_user)):
    """The owner takes someone off a shared list. What they added stays, as it does when they leave by themselves."""
    with db.session() as c:
        col = _get_collection(c, cid, u["id"], "owner")
        if uid == col["owner_id"]:
            raise HTTPException(400, "The owner can't be removed; delete the list instead")
        if not c.execute("DELETE FROM collection_members WHERE collection_id = ? AND user_id = ?", (cid, uid)).rowcount:
            raise HTTPException(404, "They aren't in this list")


@app.post("/api/collections/{cid}/invite/reset")
def reset_invite(cid: int, u=Depends(current_user)):
    """A new invite link. The old one stops working; everyone already in the list stays."""
    with db.session() as c:
        _get_collection(c, cid, u["id"], "owner")
        c.execute("UPDATE collections SET invite_code = ? WHERE id = ?", (secrets.token_urlsafe(8), cid))
        return _collection_out(c, _get_collection(c, cid, u["id"]), u["id"])


# ------------------------------------------------------------------ imports (old saves from elsewhere)
@app.on_event("startup")
def _start_background_work():
    importer.start_workers(process_source)
    reader.start(process_source)
    backup.start()
    threading.Thread(target=_refresh_loop, name="google-pins", daemon=True).start()


def _import_or_404(c, iid: int, uid: int):
    imp = c.execute("SELECT * FROM imports WHERE id = ? AND user_id = ?", (iid, uid)).fetchone()
    if not imp:
        raise HTTPException(404, "Not found")
    return imp


async def _read_body(request: Request, limit: int, too_big: str) -> str:
    """Stream the request body to a temporary file, refusing more than limit bytes. Returns the path."""
    import tempfile
    fd, path = tempfile.mkstemp(prefix="spotlist-import-")
    size = 0
    try:
        with os.fdopen(fd, "wb") as f:
            async for chunk in request.stream():
                size += len(chunk)
                if size > limit:
                    raise HTTPException(413, too_big)
                f.write(chunk)
    except BaseException:
        os.unlink(path)
        raise
    if size == 0:
        os.unlink(path)
        raise HTTPException(422, "That file is empty.")
    return path


def _take(path: str) -> bytes:
    """The contents of an uploaded file, which is then deleted."""
    try:
        with open(path, "rb") as f:
            return f.read()
    finally:
        os.unlink(path)


@app.post("/api/imports/file", status_code=201)
async def import_file(request: Request, name: str = "", u=Depends(current_user)):
    """An export file, as the raw request body: Instagram's or Google Takeout's .zip, or a file from inside one."""
    path = await _read_body(request, importer.MAX_UPLOAD,
                            "That file is over 300 MB. In Instagram's download, pick only Saved, in JSON, at low quality.")
    try:
        kind, items = await run_in_threadpool(importer.read_file, name or "upload", path)
    except importer.ImportError_ as e:
        raise HTTPException(422, str(e))
    except zipfile.BadZipFile:
        raise HTTPException(422, "That .zip file is damaged. Download it again and retry.")
    except Exception:
        logging.getLogger("spotlist.import").exception("couldn't read %s", name)
        raise HTTPException(422, "We couldn't read that file. Pick the .zip exactly as Instagram or Google sent it.")
    finally:
        os.unlink(path)
    if not items:
        raise HTTPException(422, "We couldn't find any saves in that file.")
    return await run_in_threadpool(_new_import, u["id"], kind, items)


def _new_import(uid: int, kind: str, items: list) -> dict:
    with db.session() as c:
        iid = importer.create(c, uid, kind, items)
        return importer.out(c, _import_or_404(c, iid, uid))


class ImportLinksIn(BaseModel):
    text: str = Field(min_length=4, max_length=500_000)


@app.post("/api/imports/links", status_code=201)
def import_links(body: ImportLinksIn, u=Depends(current_user)):
    items = importer.link_items(body.text)
    if not items:
        raise HTTPException(422, "We couldn't find any links in that text.")
    return _new_import(u["id"], "links", items)


@app.post("/api/imports/screenshots", status_code=201)
async def import_screenshot(request: Request, u=Depends(current_user)):
    """One screenshot, as the raw request body. It is read right away (within the daily import allowance)."""
    if not extract.ai_available():
        raise HTTPException(503, "Reading screenshots is switched off right now. Pasted links still work.")
    path = await _read_body(request, 25 * 1024 * 1024, "That picture is over 25 MB.")

    def keep() -> dict:  # shrinking a picture takes a moment: not on the thread that answers everyone
        with db.session() as c:
            try:
                iid = importer.add_screenshot(c, u["id"], _take(path))
            except importer.ImportError_ as e:
                raise HTTPException(422, str(e))
            return importer.out(c, _import_or_404(c, iid, u["id"]))
    return await run_in_threadpool(keep)


@app.get("/api/imports")
def list_imports(u=Depends(current_user)):
    with db.session() as c:
        rows = c.execute("SELECT * FROM imports WHERE user_id = ? AND status != 'cancelled' "
                         "ORDER BY id DESC LIMIT 12", (u["id"],)).fetchall()
        return [importer.out(c, r) for r in rows]


@app.get("/api/imports/{iid}")
def get_import(iid: int, u=Depends(current_user)):
    with db.session() as c:
        return importer.out(c, _import_or_404(c, iid, u["id"]), detail=True)


@app.post("/api/imports/{iid}/start")
def start_import(iid: int, u=Depends(current_user)):
    with db.session() as c:
        imp = _import_or_404(c, iid, u["id"])
        if imp["status"] == "cancelled":
            raise HTTPException(409, "This import was cancelled. Start a new one.")
        n = importer.start(c, u["id"], iid)
        waiting = n == 0 and c.execute("SELECT 1 FROM sources WHERE import_id = ? AND status = 'staged'",
                                       (iid,)).fetchone() is not None
        if waiting and imp["status"] == "preview":
            # Nothing left of today's allowance: keep it as a waiting import (the next one would wipe a preview),
            # so the app can offer Continue tomorrow.
            c.execute("UPDATE imports SET status = 'paused', started_at = COALESCE(started_at, ?) WHERE id = ?",
                      (db.now(), iid))
        elif waiting:
            raise HTTPException(429, f"You've brought in {importer.IMPORT_DAILY} saves in the last day. "
                                     "The rest wait here: come back tomorrow and tap Continue.")
        elif n == 0 and imp["status"] == "preview":
            c.execute("UPDATE imports SET status = 'done', finished_at = ? WHERE id = ?", (db.now(), iid))
        return importer.out(c, _import_or_404(c, iid, u["id"]), detail=True)


@app.post("/api/imports/{iid}/cancel")
def cancel_import(iid: int, u=Depends(current_user)):
    """Stop: whatever hasn't been read yet is dropped. Saves already made stay."""
    with db.session() as c:
        _import_or_404(c, iid, u["id"])
        db.drop_sources(c, "import_id = ? AND status IN ('staged', 'queued')", (iid,))
        c.execute("UPDATE sources SET retry_at = NULL, retry_since = NULL WHERE import_id = ? AND retry_at IS NOT NULL", (iid,))
        busy = c.execute("SELECT COUNT(*) FROM sources WHERE import_id = ? AND status = 'processing'", (iid,)).fetchone()[0]
        done = c.execute("SELECT COUNT(*) FROM sources WHERE import_id = ?", (iid,)).fetchone()[0]
        c.execute("UPDATE imports SET status = ?, finished_at = ? WHERE id = ?",
                  ("running" if busy else ("done" if done else "cancelled"), db.now(), iid))
        return importer.out(c, _import_or_404(c, iid, u["id"]), detail=True)


@app.post("/api/imports/items/{sid}/dig")
def dig_import_item(sid: int, u=Depends(current_user)):
    """Read one failed import item again, this time with the deep search (comments, then the web)."""
    with db.session() as c:
        s = c.execute("SELECT * FROM sources WHERE id = ? AND user_id = ? AND import_id IS NOT NULL", (sid, u["id"])).fetchone()
        if not s:
            raise HTTPException(404, "Not found")
        if s["status"] != "failed":
            raise HTTPException(409, "This one isn't waiting for a retry.")
        hint = json.loads(s["hint"]) if s["hint"] else {}
        hint["dig"] = True
        c.execute("UPDATE sources SET status = 'queued', error = NULL, stage = NULL, queued_at = COALESCE(queued_at, ?), "
                  "retry_at = NULL, retry_since = NULL, dug_at = NULL, hint = ? WHERE id = ?", (db.now(), extract.dumps(hint), sid))
        c.execute("UPDATE imports SET status = 'running', finished_at = NULL WHERE id = ?", (s["import_id"],))
    importer.wake()
    return {"ok": True}


@app.get("/m/{token}.jpg")
def media(token: str):
    data = importer.load_image(token)
    if not data:
        raise HTTPException(404, "Not found")
    return Response(data, media_type="image/jpeg", headers={"Cache-Control": "private, max-age=86400"})


# ------------------------------------------------------------------ friends
@app.get("/api/friends")
def list_friends(u=Depends(current_user)):
    with db.session() as c:
        return friends.overview(c, u["id"])


class FriendRequestIn(BaseModel):
    username: str = Field(min_length=1, max_length=40)


def _friend_or_404(c, uid: int) -> sqlite3.Row:
    other = c.execute("SELECT * FROM users WHERE id = ?", (uid,)).fetchone()
    if not other:
        raise HTTPException(404, "Not found")
    return other


@app.post("/api/friends/request")
def request_friend(body: FriendRequestIn, u=Depends(current_user)):
    name = body.username.strip().lstrip("@").lower()
    with db.session() as c:
        other = c.execute("SELECT * FROM users WHERE username = ?", (name,)).fetchone()
        if not other or other["suspended_at"] or safety.blocks(c, other["id"], u["id"]):
            raise HTTPException(404, f"No one on Spotlist is called @{name}. Check the spelling, or send them your link.")
        if other["id"] == u["id"]:
            raise HTTPException(409, "That's you!")
        if safety.blocks(c, u["id"], other["id"]):
            raise HTTPException(409, f"You blocked @{name}. Unblock them in Settings first.")
        try:
            st = friends.request(c, u["id"], other["id"])
        except ValueError as e:
            raise HTTPException(429, str(e))
        return {"status": st, "person": friends.person(c, other, u["id"] if st == "friends" else None)}


@app.post("/api/friends/code/reset")
def reset_friend_code(u=Depends(current_user)):
    with db.session() as c:
        return {"code": friends.reset_code(c, u["id"])}


@app.post("/api/friends/code/{code}")
def add_friend_by_code(code: str, u=Depends(current_user)):
    """Opening someone's add-me link: holding their link is their say-so, so you're friends straight away."""
    with db.session() as c:
        other = friends.by_code(c, code)
        if not other or safety.blocks(c, other["id"], u["id"]):
            raise HTTPException(404, "That friend link isn't valid anymore. Ask your friend to send it again.")
        if other["id"] == u["id"]:
            raise HTTPException(409, "That's your own link. Send it to a friend instead.")
        if safety.blocks(c, u["id"], other["id"]):
            raise HTTPException(409, f"You blocked {other['display_name']}. Unblock them in Settings first.")
        was = friends.status(c, u["id"], other["id"])
        friends.befriend(c, u["id"], other["id"])
        return {"status": "friends", "already": was == "friends", "person": friends.person(c, other, u["id"])}


@app.post("/api/friends/{uid}/accept")
def accept_friend(uid: int, u=Depends(current_user)):
    with db.session() as c:
        other = _friend_or_404(c, uid)
        st = friends.status(c, u["id"], uid)
        if st == "none":
            raise HTTPException(404, "That request was withdrawn.")
        if st == "sent":
            raise HTTPException(409, "They haven't answered your request yet.")
        friends.befriend(c, u["id"], uid)
        return {"status": "friends", "person": friends.person(c, other, u["id"])}


@app.delete("/api/friends/{uid}", status_code=204)
def remove_friend(uid: int, u=Depends(current_user)):
    """Unfriend, decline a request, or take back one you sent."""
    with db.session() as c:
        friends.remove(c, u["id"], uid)


# ------------------------------------------------------------------ blocking and reporting (safety.py)
@app.get("/api/blocks")
def list_blocks(u=Depends(current_user)):
    with db.session() as c:
        return safety.blocked_people(c, u["id"])


@app.put("/api/blocks/{uid}", status_code=204)
def block_person(uid: int, u=Depends(current_user)):
    with db.session() as c:
        if uid == u["id"]:
            raise HTTPException(409, "That's you!")
        if not safety.known(c, u["id"], uid):
            raise HTTPException(404, "Not found")
        safety.block(c, u["id"], uid)


@app.delete("/api/blocks/{uid}", status_code=204)
def unblock_person(uid: int, u=Depends(current_user)):
    with db.session() as c:
        safety.unblock(c, u["id"], uid)


class ReportIn(BaseModel):
    kind: Literal["person", "place", "list", "vote", "answer"]
    id: int
    reason: str = Field(max_length=20)
    note: str = Field(default="", max_length=1000)


def _reportable(c, u: sqlite3.Row, kind: str, rid: int) -> sqlite3.Row:
    """The thing being reported, as long as this person can see it."""
    row = None
    if kind == "person":
        if rid != u["id"] and safety.known(c, u["id"], rid):
            row = c.execute("SELECT * FROM users WHERE id = ?", (rid,)).fetchone()
    elif kind == "place":
        row = _can_see_place(c, u["id"], rid)
        if row and row["user_id"] == u["id"]:
            raise HTTPException(409, "That's your own save. You can delete it instead.")
    elif kind == "list":
        row = _get_collection(c, rid, u["id"], "view")
        if row["owner_id"] == u["id"]:
            raise HTTPException(409, "That's your own list. You can delete it instead.")
    elif kind == "vote":
        row = _my_poll(c, rid, u)
    elif kind == "answer":
        row = c.execute("SELECT m.* FROM chat_messages m JOIN chats ch ON ch.id = m.chat_id "
                        "WHERE m.id = ? AND m.role = 'assistant' AND ch.user_id = ?", (rid, u["id"])).fetchone()
    if not row:
        raise HTTPException(404, "Not found")
    return row


def _tell_admins(background: BackgroundTasks) -> None:
    """A line by email that a report is waiting, when email is set up. Nothing about who or what is in it."""
    log.info("a report came in")
    if not (CONTACT_EMAIL and identity.mail_enabled()):
        return

    def go():
        try:
            identity.send_mail(CONTACT_EMAIL, "A new report on Spotlist",
                               "Someone reported something on Spotlist. Open the /admin page to look at it.")
        except Exception as e:
            log.warning("couldn't email about a report: %s", type(e).__name__)
    background.add_task(go)


@app.post("/api/reports", status_code=201)
def report(body: ReportIn, background: BackgroundTasks, u=Depends(current_user)):
    if body.reason not in safety.REASONS:
        raise HTTPException(422, "Pick what's wrong first.")
    who = account.subject("report", str(u["id"]))
    with db.session() as c:
        if account.over_limit(c, "report_user", who):
            raise HTTPException(429, "That's a lot of reports for one day. Write to us instead, and tell us what's going on.")
        row = _reportable(c, u, body.kind, body.id)
        account.record(c, "report_user", who)
        safety.add_report(c, u["id"], body.kind, row, body.reason, body.note.strip())
        safety.prune(c)
    _tell_admins(background)
    return {"ok": True}


@app.get("/api/friends/{uid}/places")
def friend_places(uid: int, u=Depends(current_user)):
    with db.session() as c:
        other = _friend_or_404(c, uid)
        if friends.status(c, u["id"], uid) != "friends":
            raise HTTPException(404, "Not found")
        rows = friends.visible_places(c, u["id"], uid)
        mine = friends.MineIndex(c, u["id"])
        out = friends.public_places(c, rows)
        for r, d in zip(rows, out):
            d["mine"] = False
            d["also_mine"] = mine.has(r)
        lists = [{"id": r["id"], "title": r["title"], "emoji": r["emoji"], "count": r["n"]} for r in c.execute(
            "SELECT col.id, col.title, col.emoji, COUNT(ci.place_id) n FROM collections col "
            "JOIN collection_items ci ON ci.collection_id = col.id JOIN places p ON p.id = ci.place_id "
            "JOIN users o ON o.id = p.user_id WHERE col.owner_id = ? AND p.user_id = ? AND "
            "(o.share_mode = 'all' OR col.friends_visible = 1) AND o.share_mode != 'none' "
            "GROUP BY col.id HAVING n > 0 ORDER BY n DESC", (uid, uid))]
        list_items = {}
        for l in lists:
            list_items[l["id"]] = [r[0] for r in c.execute(
                "SELECT place_id FROM collection_items WHERE collection_id = ?", (l["id"],))]
        visible_ids = {d["id"] for d in out}
        for l in lists:
            l["place_ids"] = [i for i in list_items[l["id"]] if i in visible_ids]
        return {"person": friends.person(c, other, u["id"]), "places": out,
                "lists": [l for l in lists if l["place_ids"]]}


@app.get("/api/feed")
def friends_feed(u=Depends(current_user)):
    with db.session() as c:
        return friends.feed(c, u["id"])


@app.post("/api/places/{pid}/copy", status_code=201)
def copy_place(pid: int, u=Depends(current_user)):
    """Save a friend's (or a shared list's) place to your own map."""
    with db.session() as c:
        p = _can_see_place(c, u["id"], pid)
        if not p:
            raise HTTPException(404, "Not found")
        if p["user_id"] == u["id"]:
            return db.own_place(c, p)
        have = friends.mine_matching(c, u["id"], p)
        if have:
            return db.own_place(c, c.execute("SELECT * FROM places WHERE id = ?", (have,)).fetchone())
        copy = _copy_place_to(c, p, u["id"])
        # the reels it came from come along, so the copy can say where it was found
        for r in c.execute("SELECT ps.source_id, ps.evidence FROM place_sources ps JOIN sources s ON s.id = ps.source_id "
                           "WHERE ps.place_id = ? AND s.kind != 'screenshot'", (pid,)).fetchall():
            c.execute("INSERT OR IGNORE INTO place_sources (place_id, source_id, evidence) VALUES (?,?,?)",
                      (copy, r["source_id"], r["evidence"]))
        return db.own_place(c, c.execute("SELECT * FROM places WHERE id = ?", (copy,)).fetchone())


@app.get("/privacy", response_class=HTMLResponse)
def privacy_page():
    page = legal.privacy(CONTACT_EMAIL, OPERATOR, places.provider_name() == "google",
                         bool(os.environ.get("GOOGLE_MAPS_TILES_KEY", "").strip()))
    return HTMLResponse(page, headers={"Cache-Control": "public, max-age=3600"})


@app.get("/terms", response_class=HTMLResponse)
def terms_page():
    google = places.provider_name() == "google" or bool(os.environ.get("GOOGLE_MAPS_TILES_KEY", "").strip())
    return HTMLResponse(legal.terms(CONTACT_EMAIL, OPERATOR, google), headers={"Cache-Control": "public, max-age=3600"})


@app.get("/child-safety", response_class=HTMLResponse)
def child_safety_page():
    return HTMLResponse(legal.child_safety(CONTACT_EMAIL, OPERATOR), headers={"Cache-Control": "public, max-age=3600"})


@app.get("/help", response_class=HTMLResponse)
def help_page():
    return HTMLResponse(legal.help_page(CONTACT_EMAIL, OPERATOR), headers={"Cache-Control": "public, max-age=3600"})


# The page app stores link to for deleting an account without the app. Plain form posts, no cookies.
_NO_STORE = {"Cache-Control": "no-store", "X-Frame-Options": "DENY", "Referrer-Policy": "no-referrer"}


@app.get("/account/delete", response_class=HTMLResponse)
def delete_account_page():
    return HTMLResponse(legal.delete_form(email=CONTACT_EMAIL), headers=_NO_STORE)


async def _form(request: Request) -> dict[str, str]:
    """The fields of a plain web form."""
    from urllib.parse import parse_qs
    raw = await request.body()
    if len(raw) > 8192:
        raise HTTPException(413, "Too long")
    return {k: v[0] for k, v in parse_qs(raw.decode("utf-8", "replace")).items()}


@app.post("/account/delete", response_class=HTMLResponse)
async def delete_account_web(request: Request):
    form = await _form(request)
    username, password = form.get("username", "")[:254], form.get("password", "")[:account.MAX_PASSWORD]

    def check_and_delete() -> None:  # checking a password is slow on purpose: not on the thread that answers everyone
        with db.session() as c:
            u = _check_login(c, username, password, request)
            _delete_user(c, u["id"])
    try:
        await run_in_threadpool(check_and_delete)
    except HTTPException as e:
        return HTMLResponse(legal.delete_form(e.detail, username, CONTACT_EMAIL), status_code=e.status_code,
                            headers=_NO_STORE)
    log.info("account deleted from the web page")
    return HTMLResponse(legal.delete_done(), headers=_NO_STORE)


# Reporting something from its web page, for people without the app. What: v a vote, i a list, f a person.
def _linked(c, what: str, code: str) -> tuple[str, sqlite3.Row] | None:
    if what == "v":
        row = polls.by_code(c, code)
        return ("vote", row) if row else None
    if what == "i":
        row = c.execute("SELECT * FROM collections WHERE invite_code = ?", (code,)).fetchone()
        return ("list", row) if row else None
    if what == "f":
        row = friends.by_code(c, code)
        return ("person", row) if row else None
    return None


@app.get("/report/{what}/{code}", response_class=HTMLResponse)
def report_page(what: str, code: str):
    with db.session() as c:
        found = _linked(c, what, code)
    return HTMLResponse(legal.report_form(what, code, found[0]) if found else legal.report_gone(),
                        status_code=200 if found else 404, headers=_NO_STORE)


@app.post("/report/{what}/{code}", response_class=HTMLResponse)
def report_web(what: str, code: str, request: Request, background: BackgroundTasks, form: dict = Depends(_form)):
    reason, note = form.get("reason", ""), form.get("note", "").strip()[:1000]
    ip = account.subject("ip", account.client_ip(request))
    with db.session() as c:
        found = _linked(c, what, code)
        if not found:
            return HTMLResponse(legal.report_gone(), status_code=404, headers=_NO_STORE)
        error = "Pick what's wrong first." if reason not in safety.REASONS else \
            "That's a lot of reports from one place. Try again in an hour." if account.over_limit(c, "report_ip", ip) else ""
        if error:
            return HTMLResponse(legal.report_form(what, code, found[0], error, reason, note),
                                status_code=400 if reason not in safety.REASONS else 429, headers=_NO_STORE)
        account.record(c, "report_ip", ip)
        safety.add_report(c, None, found[0], found[1], reason, note)
        safety.prune(c)
    _tell_admins(background)
    return HTMLResponse(legal.report_done(), headers=_NO_STORE)


# ------------------------------------------------------------------ the page for acting on reports (admin.py)
def _admin_reply(page: str, status: int = 200) -> HTMLResponse:
    return HTMLResponse(page, status_code=status, headers=admin.HEADERS)


@app.get("/admin", response_class=HTMLResponse)
def admin_page(request: Request):
    cookie = request.cookies.get(admin.COOKIE, "")
    with db.session() as c:
        if not admin.who(c, cookie):
            return _admin_reply(admin.login_page())
        safety.prune(c)
        return _admin_reply(admin.reports_page(c, cookie))


@app.post("/admin/signin", response_class=HTMLResponse)
def admin_sign_in(request: Request, form: dict = Depends(_form)):
    username, password = form.get("username", "")[:254], form.get("password", "")[:account.MAX_PASSWORD]
    try:
        with db.session() as c:
            u = _check_login(c, username, password, request)
            if u["suspended_at"] or not safety.is_admin(u):
                raise HTTPException(403, "This account can't open the reports.")
            cookie = admin.ticket(u)
    except HTTPException as e:
        return _admin_reply(admin.login_page(e.detail, username), e.status_code)
    r = Response(status_code=303, headers={**admin.HEADERS, "Location": "/admin"})
    r.set_cookie(admin.COOKIE, cookie, max_age=admin.LASTS, path="/admin", httponly=True, samesite="strict",
                 secure=request.url.scheme == "https")
    return r


def _admin_form(request: Request, form: dict = Depends(_form)) -> tuple[dict[str, str], str]:
    """The form, once it is sure an admin sent it from our own page."""
    cookie = request.cookies.get(admin.COOKIE, "")
    with db.session() as c:
        if not admin.who(c, cookie) or not secrets.compare_digest(form.get("key", ""), admin.form_key(cookie)):
            raise HTTPException(403, "Sign in again to carry on.")
    return form, cookie


@app.post("/admin/act", response_class=HTMLResponse)
def admin_act(sent: tuple = Depends(_admin_form)):
    form, cookie = sent
    do = form.get("do", "")
    with db.session() as c:
        me = admin.who(c, cookie)
        r = c.execute("SELECT * FROM reports WHERE id = ? AND handled_at IS NULL",
                      (int(form["report"]) if form.get("report", "").isdigit() else 0,)).fetchone()
        note = ""
        if not r:
            note = "That report was already settled."
        elif do == "dismiss":
            safety.settle(c, r["id"], do, me["id"])
            note = "Settled. Nothing was changed."
        elif do == "remove":
            note = "Removed." if safety.take_down(c, r) else "It was already gone."
            safety.settle(c, r["id"], do, me["id"])
        elif do == "suspend" and r["person_id"] == me["id"]:
            note = "That's you."
        elif do == "suspend" and r["person_id"]:
            safety.suspend(c, r["person_id"])
            safety.settle(c, r["id"], do, me["id"])
            note = "Suspended. They can't use Spotlist, and nobody sees their things."
        return _admin_reply(admin.reports_page(c, cookie, note))


@app.post("/admin/lift", response_class=HTMLResponse)
def admin_lift(sent: tuple = Depends(_admin_form)):
    form, cookie = sent
    with db.session() as c:
        if form.get("person", "").isdigit():
            safety.lift(c, int(form["person"]))
        return _admin_reply(admin.reports_page(c, cookie, "They can use Spotlist again."))


@app.post("/admin/signout")
def admin_sign_out(sent: tuple = Depends(_admin_form)):
    r = Response(status_code=303, headers={**admin.HEADERS, "Location": "/admin"})
    r.delete_cookie(admin.COOKIE, path="/admin")
    return r


@app.get("/f/{code}", response_class=HTMLResponse)
def friend_page(code: str, request: Request):
    with db.session() as c:
        d = invite.load_person(c, code)
    return HTMLResponse(invite.person_page(d, _base_url(request)), status_code=200 if d else 404,
                        headers={"Cache-Control": "no-cache"})


@app.get("/f/{code}/card.jpg")
def friend_card(code: str):
    with db.session() as c:
        d = invite.load_person(c, code)
    if not d:
        raise HTTPException(404, "Not found")
    return Response(invite.person_card_for(d), media_type="image/jpeg", headers={"Cache-Control": "public, max-age=3600"})


# ------------------------------------------------------------------ "where should we go?" votes
class PollIn(BaseModel):
    title: str = Field(min_length=1, max_length=80)
    place_ids: list[int] = Field(min_length=polls.MIN_OPTIONS, max_length=polls.MAX_OPTIONS)


class PollVoteIn(BaseModel):
    choices: list[int] = Field(max_length=polls.MAX_OPTIONS)


class PublicVoteIn(BaseModel):
    token: str = Field(min_length=12, max_length=64)
    name: str = Field(min_length=1, max_length=30)
    choices: list[int] = Field(max_length=polls.MAX_OPTIONS)


def _me_voter(u) -> str:
    return f"user:{u['id']}"  # the ':' can't appear in a browser token, so nobody can vote as the owner


def _my_poll(c, pid: int, u) -> sqlite3.Row:
    p = c.execute("SELECT * FROM polls WHERE id = ? AND owner_id = ?", (pid, u["id"])).fetchone()
    if not p:
        raise HTTPException(404, "Not found")
    return p


@app.post("/api/polls", status_code=201)
def create_poll(body: PollIn, request: Request, u=Depends(current_user)):
    with db.session() as c:
        seen, rows = set(), []
        for pid in body.place_ids:
            if pid in seen:
                continue
            seen.add(pid)
            r = _can_see_place(c, u["id"], pid)
            if r:
                rows.append(r)
        if len(rows) < polls.MIN_OPTIONS:
            raise HTTPException(422, "Pick at least two places for people to choose between.")
        made = polls.create(c, u["id"], body.title.strip(), rows)
        poll = c.execute("SELECT * FROM polls WHERE id = ?", (made["id"],)).fetchone()
        return polls.out(c, poll, _me_voter(u), _base_url(request))


@app.get("/api/polls")
def list_polls(request: Request, u=Depends(current_user)):
    with db.session() as c:
        rows = c.execute("SELECT * FROM polls WHERE owner_id = ? ORDER BY created_at DESC LIMIT 30", (u["id"],)).fetchall()
        return [polls.out(c, r, _me_voter(u), _base_url(request)) for r in rows]


@app.get("/api/polls/{pid}")
def get_poll(pid: int, request: Request, u=Depends(current_user)):
    with db.session() as c:
        return polls.out(c, _my_poll(c, pid, u), _me_voter(u), _base_url(request))


@app.post("/api/polls/{pid}/vote")
def vote_in_my_poll(pid: int, body: PollVoteIn, request: Request, u=Depends(current_user)):
    with db.session() as c:
        p = _my_poll(c, pid, u)
        try:
            polls.vote(c, p, _me_voter(u), u["display_name"], body.choices)
        except ValueError as e:
            raise HTTPException(409, str(e))
        return polls.out(c, p, _me_voter(u), _base_url(request))


@app.post("/api/polls/{pid}/close")
def close_poll(pid: int, request: Request, u=Depends(current_user)):
    with db.session() as c:
        p = _my_poll(c, pid, u)
        polls.close(c, p)
        return polls.out(c, c.execute("SELECT * FROM polls WHERE id = ?", (pid,)).fetchone(), _me_voter(u),
                         _base_url(request))


@app.delete("/api/polls/{pid}", status_code=204)
def delete_poll(pid: int, u=Depends(current_user)):
    with db.session() as c:
        _my_poll(c, pid, u)
        c.execute("DELETE FROM polls WHERE id = ?", (pid,))


@app.get("/v/{code}", response_class=HTMLResponse)
def vote_page(code: str, request: Request):
    with db.session() as c:
        p = polls.by_code(c, code)
        d = polls.out(c, p, None, _base_url(request)) if p else None
    return HTMLResponse(polls.page(d, _base_url(request)), status_code=200 if d else 404,
                        headers={"Cache-Control": "no-cache"})


@app.get("/v/{code}/data")
def vote_data(code: str, request: Request, me: str = ""):
    with db.session() as c:
        p = polls.by_code(c, code)
        if not p:
            raise HTTPException(404, "Not found")
        return polls.out(c, p, me if polls.TOKEN_RE.match(me) else None, _base_url(request))


@app.post("/v/{code}/vote")
def vote_public(code: str, body: PublicVoteIn, request: Request):
    if not polls.TOKEN_RE.match(body.token):
        raise HTTPException(422, "Please reload the page and try again.")
    name = " ".join(body.name.split())
    if not name:
        raise HTTPException(422, "Add your name first")
    with db.session() as c:
        p = polls.by_code(c, code)
        if not p:
            raise HTTPException(404, "This vote isn't here anymore.")
        try:
            polls.vote(c, p, body.token, name, body.choices)
        except ValueError as e:
            raise HTTPException(409, str(e))
        return polls.out(c, p, body.token, _base_url(request))


@app.get("/v/{code}/card.jpg")
def vote_card(code: str, request: Request):
    with db.session() as c:
        p = polls.by_code(c, code)
        if not p:
            raise HTTPException(404, "Not found")
        d = polls.out(c, p, None, _base_url(request))
    return Response(polls.render_card(*polls.card_args(d)), media_type="image/jpeg",
                    headers={"Cache-Control": "public, max-age=600"})


# ------------------------------------------------------------------ invite links (public: the code is the secret)
def _base_url(request: Request) -> str:
    return str(request.base_url).rstrip("/")


@app.get("/i/{code}", response_class=HTMLResponse)
def invite_page(code: str, request: Request):
    d = invite.load(code)
    return HTMLResponse(invite.page(d, _base_url(request)), status_code=200 if d else 404,
                        headers={"Cache-Control": "no-cache"})


@app.get("/i/{code}/card.jpg")
def invite_card(code: str):
    d = invite.load(code)
    if not d:
        raise HTTPException(404, "Not found")
    # The page links the card with ?v=<what it shows>, so a changed list gets a new URL: safe to cache a while.
    return Response(invite.card_for(d), media_type="image/jpeg", headers={"Cache-Control": "public, max-age=3600"})


# ------------------------------------------------------------------ Ask Spotlist (chat over your saves)
class ChatMsg(BaseModel):
    role: Literal["user", "assistant"]
    text: str = Field(min_length=1, max_length=8000)


class AskIn(BaseModel):
    # older app builds send the whole conversation, which is answered but not kept
    messages: list[ChatMsg] | None = Field(default=None, min_length=1, max_length=40)
    # newer builds: one question, added to a saved chat (a new one when chat_id is missing)
    chat_id: int | None = None
    text: str = Field(default="", max_length=8000)
    file_ids: list[int] = Field(default_factory=list, max_length=chat.FILES_PER_QUESTION)
    voice: bool = False
    regenerate: bool = False  # answer the chat's last question again, replacing the last answer
    lat: float | None = Field(default=None, ge=-90, le=90)
    lng: float | None = Field(default=None, ge=-180, le=180)


def _sse(gen):
    return StreamingResponse(gen, media_type="text/event-stream",
                             headers={"Cache-Control": "no-cache", "X-Accel-Buffering": "no"})


@app.post("/api/ask")
def ask(body: AskIn, u=Depends(current_user)):
    if not extract.ai_available():
        raise HTTPException(503, "Ask Spotlist is switched off right now. Try again later.")
    if body.messages is None:
        return _ask_in_chat(body, u)
    msgs = [m.model_dump() for m in body.messages][-16:]
    while msgs and msgs[0]["role"] != "user":
        msgs.pop(0)
    if not msgs or msgs[-1]["role"] != "user":
        raise HTTPException(422, "Ask a question first")
    if len(msgs[-1]["text"]) > 1500:
        raise HTTPException(422, "That question is too long. Keep it under 1,500 characters.")
    # the API wants turns to alternate: merge any back-to-back turns from the same side
    merged: list[dict] = []
    for m in msgs:
        if merged and merged[-1]["role"] == m["role"]:
            merged[-1]["text"] += "\n\n" + m["text"]
        else:
            merged.append(dict(m))
    over = chat.claim(u["id"])
    if over:
        raise HTTPException(429, over)
    return _sse(chat.stream_answer(u["id"], merged, body.lat, body.lng))


def _ask_in_chat(body: AskIn, u):
    uid = u["id"]
    text = body.text.strip()
    with db.session() as c:
        row = None
        if body.chat_id is not None:
            row = c.execute("SELECT * FROM chats WHERE id = ? AND user_id = ?", (body.chat_id, uid)).fetchone()
            if not row:
                raise HTTPException(404, "That chat was deleted.")
        if body.regenerate:
            last = row and c.execute("SELECT * FROM chat_messages WHERE chat_id = ? ORDER BY id DESC LIMIT 2",
                                     (row["id"],)).fetchall()
            if not last or not any(m["role"] == "user" for m in last):
                raise HTTPException(422, "Ask a question first")
            files = []
        else:
            if len(text) > 1500:
                raise HTTPException(422, "That question is too long. Keep it under 1,500 characters.")
            ids = list(dict.fromkeys(body.file_ids))
            files = [c.execute("SELECT * FROM chat_files WHERE id = ? AND user_id = ? AND message_id IS NULL",
                               (i, uid)).fetchone() for i in ids]
            if any(f is None for f in files):
                raise HTTPException(422, "An attachment is no longer there. Attach it again.")
            if not text and not files:
                raise HTTPException(422, "Ask a question first")
    over = chat.claim(uid)
    if over:
        raise HTTPException(429, over)
    now = db.now()
    with db.session() as c:
        if row is None:
            cid = c.execute("INSERT INTO chats (user_id, title, created_at, updated_at) VALUES (?,?,?,?)",
                            (uid, chat.title_for(text, files), now, now)).lastrowid
            row = c.execute("SELECT * FROM chats WHERE id = ?", (cid,)).fetchone()
        cid = row["id"]
        if body.regenerate:
            last = c.execute("SELECT * FROM chat_messages WHERE chat_id = ? ORDER BY id DESC LIMIT 1", (cid,)).fetchone()
            if last and last["role"] == "assistant":
                c.execute("DELETE FROM chat_messages WHERE id = ?", (last["id"],))
        else:
            mid = c.execute("INSERT INTO chat_messages (chat_id, role, text, voice, created_at) VALUES (?,?,?,?,?)",
                            (cid, "user", text, int(body.voice), now)).lastrowid
            for f in files:
                c.execute("UPDATE chat_files SET chat_id = ?, message_id = ? WHERE id = ?", (cid, mid, f["id"]))
        c.execute("UPDATE chats SET updated_at = ? WHERE id = ?", (now, cid))
        turns = chat.history(c, cid)
        title = row["title"]

    def run():
        yield chat._event("chat", id=cid, title=title)
        yield from chat.stream_answer(uid, turns, body.lat, body.lng, chat_id=cid)
    return _sse(run())


@app.post("/api/chat/files", status_code=201)
async def chat_file(request: Request, name: str = "", u=Depends(current_user)):
    """A photo or PDF to attach to the next question, as the raw request body."""
    path = await _read_body(request, 25 * 1024 * 1024, "That file is over 25 MB.")

    def keep() -> dict:  # see import_screenshot
        with db.session() as c:
            try:
                return chat.store_file(c, u["id"], _take(path), name)
            except chat.FileError as e:
                raise HTTPException(422, str(e))
    return await run_in_threadpool(keep)


def _like(q: str) -> str:
    return "%" + q.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_") + "%"


@app.get("/api/chats")
def chats(q: str = "", limit: int = 60, u=Depends(current_user)):
    """Saved chats, pinned first, then the most recent. q searches titles and every message."""
    q = " ".join(q.split())[:80]
    limit = max(1, min(limit, 200))
    sql = """SELECT ch.*, (SELECT COUNT(*) FROM chat_messages m WHERE m.chat_id = ch.id AND m.role = 'user') AS asked,
                    (SELECT text FROM chat_messages m WHERE m.chat_id = ch.id AND m.role = 'assistant'
                     ORDER BY m.id DESC LIMIT 1) AS last_answer,
                    (SELECT COUNT(*) FROM chat_files f WHERE f.chat_id = ch.id) AS files
             FROM chats ch WHERE ch.user_id = ?"""
    args: list = [u["id"]]
    if q:
        sql += """ AND (ch.title LIKE ? ESCAPE '\\' OR EXISTS (SELECT 1 FROM chat_messages m WHERE m.chat_id = ch.id
                   AND m.text LIKE ? ESCAPE '\\'))"""
        args += [_like(q), _like(q)]
    sql += " ORDER BY ch.pinned DESC, ch.updated_at DESC LIMIT ?"
    args.append(limit)
    with db.session() as c:
        rows = c.execute(sql, args).fetchall()
    out = []
    for r in rows:
        preview = " ".join(chat.PLACE_TOKEN.sub(r"\1", r["last_answer"] or "").replace("**", "").split())[:140]
        out.append({"id": r["id"], "title": r["title"], "pinned": bool(r["pinned"]), "updated_at": r["updated_at"],
                    "created_at": r["created_at"], "asked": r["asked"], "files": r["files"], "preview": preview})
    return out


def _own_chat(c, cid: int, uid: int):
    row = c.execute("SELECT * FROM chats WHERE id = ? AND user_id = ?", (cid, uid)).fetchone()
    if not row:
        raise HTTPException(404, "That chat was deleted.")
    return row


@app.get("/api/chats/{cid}")
def chat_get(cid: int, u=Depends(current_user)):
    with db.session() as c:
        return chat.chat_out(c, u["id"], dict(_own_chat(c, cid, u["id"])))


class ChatEdit(BaseModel):
    title: str | None = Field(default=None, min_length=1, max_length=80)
    pinned: bool | None = None


@app.patch("/api/chats/{cid}")
def chat_edit(cid: int, body: ChatEdit, u=Depends(current_user)):
    with db.session() as c:
        _own_chat(c, cid, u["id"])
        if body.title is not None:
            t = " ".join(body.title.split())
            if not t:
                raise HTTPException(422, "Give the chat a name")
            c.execute("UPDATE chats SET title = ? WHERE id = ?", (t, cid))
        if body.pinned is not None:
            c.execute("UPDATE chats SET pinned = ? WHERE id = ?", (int(body.pinned), cid))
        r = c.execute("SELECT * FROM chats WHERE id = ?", (cid,)).fetchone()
    return {"id": r["id"], "title": r["title"], "pinned": bool(r["pinned"])}


@app.delete("/api/chats/{cid}", status_code=204)
def chat_delete(cid: int, u=Depends(current_user)):
    with db.session() as c:
        _own_chat(c, cid, u["id"])
        chat.delete_chat(c, cid)
    return Response(status_code=204)


@app.delete("/api/chats", status_code=204)
def chats_delete_all(u=Depends(current_user)):
    with db.session() as c:
        for r in c.execute("SELECT id FROM chats WHERE user_id = ?", (u["id"],)).fetchall():
            chat.delete_chat(c, r["id"])
    return Response(status_code=204)


@app.get("/api/config")
def config(authorization: str = Header(default="")):
    """Settings the app picks up at launch and after signing in, so they can change without an app update. For
    now, the map's tiles. A paid provider's key (Google's) goes only to signed-in people."""
    token = _bearer(authorization)
    signed_in = False
    if token:
        with db.session() as c:
            signed_in = account.user_for_token(c, token) is not None
    return {"map": maptiles.tiles(signed_in=signed_in)}


@app.get("/api/health")
def health():
    problem = extract.ai_problem()
    return {"ok": True, "ai": extract.ai_available() and problem is None, "ai_problem": problem,
            "places_provider": places.provider_name(), "backup_age_h": backup.last_age_hours()}
