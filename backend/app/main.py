"""Spotlist API: save places from shared links, organise them into lists, map them."""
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

from fastapi import BackgroundTasks, Depends, FastAPI, Header, HTTPException, Request
from fastapi.responses import HTMLResponse, Response, StreamingResponse
from pydantic import BaseModel, Field

from . import account, autolist, backup, chat, db, extract, friends, identity, importer, invite, legal, locate, maptiles, netguard, places, polls, ratings

app = FastAPI(title="Spotlist API", version="0.1.0")

_SECURITY_HEADERS = {
    "X-Content-Type-Options": "nosniff",
    "Referrer-Policy": "strict-origin-when-cross-origin",
    "X-Frame-Options": "DENY",  # the invite, vote and account pages are never meant to be framed
}


@app.middleware("http")
async def security_headers(request, call_next):
    response = await call_next(request)
    for k, v in _SECURITY_HEADERS.items():
        response.headers.setdefault(k, v)
    return response

log = logging.getLogger("spotlist")
db.init()

# Spend guards. A "deep search" is a paid lookup (Instagram comments via Apify, then a Claude web search), run
# only for posts that hide the place: about $0.10 each.
DIG_DAILY = int(os.environ.get("SPOTLIST_DIG_DAILY", "15"))           # per person, rolling 24 hours
DIG_DAILY_ALL = int(os.environ.get("SPOTLIST_DIG_DAILY_ALL", "300"))  # everyone together
LINKS_DAILY = int(os.environ.get("SPOTLIST_LINKS_DAILY", "100"))      # new links per person (each one calls Claude)
DAY = 86400.0
CONTACT_EMAIL = os.environ.get("SPOTLIST_CONTACT_EMAIL", "")  # shown on the privacy and delete pages when set
OPERATOR = os.environ.get("SPOTLIST_OPERATOR", "")            # who runs Spotlist, e.g. a company name

TYPE_FROM_PROVIDER = {
    "restaurant": "restaurant", "cafe": "cafe", "coffee_shop": "cafe", "bar": "bar", "pub": "bar",
    "night_club": "bar", "bakery": "food", "fast_food": "food", "ice_cream": "food",
    "hotel": "accommodation", "lodging": "accommodation", "hostel": "accommodation", "guest_house": "accommodation",
    "museum": "attraction", "tourist_attraction": "attraction", "attraction": "attraction", "viewpoint": "attraction",
    "park": "nature", "beach": "nature", "national_park": "nature", "peak": "nature",
    "shopping_mall": "shopping", "store": "shopping", "market": "shopping",
    # OpenStreetMap's words for the same kinds, for when there is no Google key
    "garden": "nature", "botanical_garden": "nature", "nature_reserve": "nature", "hiking_area": "nature",
    "lake": "nature", "waterfall": "nature", "zoo": "attraction", "aquarium": "attraction",
    "monument": "attraction", "memorial": "attraction", "castle": "attraction", "palace": "attraction",
    "fort": "attraction", "ruins": "attraction", "gallery": "attraction", "art_gallery": "attraction",
    "place_of_worship": "attraction", "temple": "attraction", "historic_site": "attraction",
    "food_court": "food", "biergarten": "bar", "confectionery": "food", "deli": "food",
    "mall": "shopping", "department_store": "shopping", "marketplace": "shopping",
    "guesthouse": "accommodation", "apartment": "accommodation", "theme_park": "activity",
    "ice_cream_shop": "food", "dessert_shop": "food", "donut_shop": "food", "juice_shop": "food",
    "chocolate_shop": "food", "tea_house": "cafe",
    "tower": "attraction", "landmark": "attraction", "lighthouse": "attraction", "statue": "attraction",
    "artwork": "attraction", "fountain": "attraction", "archaeological_site": "attraction",
}


def _kind_from_provider(t: str) -> str:
    """The Spotlist kind for a map provider's place type ("indian_restaurant" is a restaurant)."""
    t = (t or "").lower()
    if t in TYPE_FROM_PROVIDER:
        return TYPE_FROM_PROVIDER[t]
    for end, kind in (("_restaurant", "restaurant"), ("_cafe", "cafe"), ("_bar", "bar"), ("_shop", "shopping"),
                      ("_store", "shopping"), ("_hotel", "accommodation")):
        if t.endswith(end):
            return kind
    return "other"


# ------------------------------------------------------------------ auth
def _bearer(authorization: str) -> str:
    return authorization.removeprefix("Bearer ").strip()


def current_user(authorization: str = Header(default="")) -> sqlite3.Row:
    token = _bearer(authorization)
    if not token:
        raise HTTPException(401, "Sign in first")
    with db.session() as c:
        u = account.user_for_token(c, token)
    if not u:
        raise HTTPException(401, "You were signed out. Sign in again to carry on.")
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
         "google": bool(u["google_sub"]) if "google_sub" in keys else False}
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


class RegisterIn(BaseModel):
    display_name: str = Field(min_length=1, max_length=60)


@app.post("/api/auth/register")
def register(body: RegisterIn, request: Request):
    """An account that lives on this phone only, until they add an email, a password or Google."""
    with db.session() as c:
        _signup_allowed(c, request)
        u = _new_user(c, body.display_name)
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
        u = _new_user(c, body.display_name, email=email, password_hash=account.hash_password(body.password))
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
        token = account.new_session(c, u["id"], body.device)
    return {**user_out(u), "token": token}


class GoogleIn(BaseModel):
    id_token: str = Field(min_length=20, max_length=4096)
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
            u = _new_user(c, name, google_sub=sub, email=email, email_verified=1 if email else 0)
            created = True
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
            if c.execute("SELECT 1 FROM users WHERE username = ? AND id != ?", (body.username, u["id"])).fetchone():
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


@app.delete("/api/me", status_code=204)
def delete_me(u=Depends(current_user)):
    """Deletes the account and everything in it: saves, lists, screenshots, votes, friendships.
    Places this person added to someone else's shared list stay there, credited to that list's owner."""
    with db.session() as c:
        _delete_user(c, u["id"])
    return Response(status_code=204)


def _delete_user(c, uid: int) -> None:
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
            if taken:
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
        return {"available": c.execute("SELECT 1 FROM users WHERE username = ?", (name.lower(),)).fetchone() is None}


# ------------------------------------------------------------------ links -> places
class LinkIn(BaseModel):
    url: str = Field(min_length=4, max_length=2000)   # may be a whole shared text containing a URL
    text: str = Field(default="", max_length=10000)   # optional pasted caption


def _source_out(c, s: sqlite3.Row) -> dict:
    d = dict(s)
    d.pop("user_id", None)
    rows = c.execute(
        f"SELECT p.*, {db.first_source('p')}, ps.evidence AS _evidence FROM places p "
        "JOIN place_sources ps ON ps.place_id = p.id WHERE ps.source_id = ? ORDER BY p.id", (s["id"],)).fetchall()
    d["checked"] = json.loads(d["checked"]) if d.get("checked") else []
    d["list"] = None
    if d.get("list_id"):
        col = c.execute("SELECT c.id, c.title, c.emoji, c.auto FROM collections c JOIN collection_members cm "
                        "ON cm.collection_id = c.id AND cm.user_id = ? WHERE c.id = ?",
                        (s["user_id"], d["list_id"])).fetchone()
        d["list"] = {**dict(col), "auto": bool(col["auto"])} if col else None
    d["places"] = []
    for r in rows:
        pr = dict(r)
        ev = pr.pop("_evidence", None)
        out = db.place_row(pr)
        out["evidence"] = json.loads(ev) if ev else {}
        d["places"].append(out)
    return d


def _save_link(body: LinkIn, bg: BackgroundTasks, uid: int) -> tuple[sqlite3.Row, bool]:
    """Starts reading a shared link in the background. Returns its source row and whether it was saved before."""
    raw = extract.first_url(body.url) or extract.first_url(body.text)
    if not raw:
        raise HTTPException(422, "That doesn't look like a link")
    pasted = body.text if body.text and body.text.strip() != raw else ""
    url = extract.normalize_url(raw)
    with db.session() as c:
        # The same post shared again (a new ?igsh=... each time) returns the save already made, or the one still
        # being read, instead of paying to read it twice. Typed text means "try again with this", so it runs.
        dup = c.execute("SELECT * FROM sources WHERE user_id = ? AND url = ? AND status IN ('done', 'processing') "
                        "ORDER BY id DESC", (uid, url)).fetchone()
        if dup and not pasted:
            return dup, dup["status"] == "done"
        recent = c.execute("SELECT COUNT(*) FROM sources WHERE user_id = ? AND created_at > ?",
                           (uid, db.now() - DAY)).fetchone()[0]
        if recent >= LINKS_DAILY:
            raise HTTPException(429, f"You've saved {LINKS_DAILY} links in the last day. Try again tomorrow.")
        cur = c.execute(
            "INSERT INTO sources (user_id, url, kind, status, created_at) VALUES (?,?,?,?,?)",
            (uid, url, extract.classify(url), "processing", db.now()))
        s = c.execute("SELECT * FROM sources WHERE id = ?", (cur.lastrowid,)).fetchone()
    bg.add_task(process_source, s["id"], pasted)
    return s, False


@app.post("/api/links", status_code=202)
def add_link(body: LinkIn, bg: BackgroundTasks, u=Depends(current_user)):
    s, already = _save_link(body, bg, u["id"])
    with db.session() as c:
        return {**_source_out(c, s), "already_saved": already}


# The iPhone share sheet can't read the app's sign-in (a free Apple ID has no App Groups), so it keeps a random key
# of its own and hands it to the app the first time it has to open it; the app registers it here. The key can only
# add links to the account (it reads nothing), only a hash of it is kept, and it stops working when the sign-in
# that set it up does (signing out, a new password, deleting the account). Each sign-in has one key: a new one
# replaces the old, so a key slipped in through a crafted spotlist:// link lasts only until the next real share.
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
def share_link(body: LinkIn, request: Request, bg: BackgroundTasks, x_share_key: str = Header(default="")):
    """A link from the share sheet. Answers only whether it's being saved, never anything about the account."""
    with db.session() as c:
        ip = account.subject("ip", account.client_ip(request))
        if account.over_limit(c, "share_key_ip", ip):
            raise HTTPException(429, "Too many tries. Open Spotlist to save this link.")
        row = c.execute("SELECT * FROM share_keys WHERE key_hash = ?",
                        (_key_hash(x_share_key),)).fetchone() if len(x_share_key.strip()) >= 16 else None
        u = account.user_for_token(c, row["token"]) if row else None
        if not u or u["id"] != row["user_id"]:
            if row:
                c.execute("DELETE FROM share_keys WHERE key_hash = ?", (row["key_hash"],))
            account.record(c, "share_key_ip", ip)
            c.commit()  # the session rolls back on the error below; the failed try must still count
            raise HTTPException(401, "Open Spotlist to save this link.")
    _, already = _save_link(body, bg, u["id"])
    return {"saving": True, "already_saved": already}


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
        c.execute("DELETE FROM sources WHERE id = ? AND user_id = ?", (sid, u["id"]))


def _haversine_m(a_lat, a_lng, b_lat, b_lng) -> float:
    r = 6371000.0
    p1, p2 = math.radians(a_lat), math.radians(b_lat)
    dp, dl = p2 - p1, math.radians(b_lng - a_lng)
    h = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.asin(math.sqrt(h))


def _name_key(name: str) -> str:
    return friends.name_key(name)


def _upsert_place(c, user_id: int, m: places.Match, ptype: str, why: str, details: dict,
                  created_at: float | None = None) -> int:
    """Insert a place, or return the user's existing copy of the same place."""
    if m.provider_id:
        row = c.execute("SELECT id FROM places WHERE user_id = ? AND provider = ? AND provider_id = ?",
                        (user_id, m.provider, m.provider_id)).fetchone()
        if row:
            return row["id"]
    # Same name ignoring spaces, case and punctuation ("Bala ji Chole Kulche" = "Balaji Chole Kulche"), close by.
    key = _name_key(m.name)
    if key and m.lat is not None:  # a name of only symbols matches nothing
        for row in c.execute("SELECT id, name, lat, lng FROM places WHERE user_id = ? AND lat BETWEEN ? AND ?",
                             (user_id, m.lat - 0.002, m.lat + 0.002)):
            if _name_key(row["name"]) == key and _haversine_m(row["lat"], row["lng"], m.lat, m.lng) < 150:
                return row["id"]
    cur = c.execute(
        """INSERT INTO places (user_id, name, type, lat, lng, address, city, country, country_code, provider,
           provider_id, rating, rating_count, price_level, website, phone, maps_url, opening_hours, summary,
           details, created_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)""",
        (user_id, m.name, ptype, m.lat, m.lng, m.address, m.city, m.country, m.country_code, m.provider,
         m.provider_id, m.rating, m.rating_count, m.price_level, m.website, m.phone, m.maps_url,
         extract.dumps(m.opening_hours), why or m.summary, extract.dumps(details), created_at or db.now()))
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
    (street stalls are often not on the map). The second value is what an approximate pin sits at, else ""."""
    m = places.find(p.name, p.city, p.country, p.address_hint, near=anchor)
    pinned_at = ""
    if m is None and use_address and p.address_hint.strip():
        hit = places.pin_address(p.address_hint, p.city, p.country, anchor)
        if hit:
            a, pinned_at = hit  # the spot's own listing data (phone, rating...) isn't the place's: keep only location
            m = places.Match(name=p.name, lat=a.lat, lng=a.lng, address=p.address_hint, city=a.city or p.city,
                             country=a.country or p.country, country_code=a.country_code, provider="address")
    if m is None:
        return None, ""
    if not pinned_at:
        m.name = p.name if len(p.name) <= len(m.name) + 10 else m.name
    m.city = m.city or p.city
    m.country = m.country or p.country
    return m, pinned_at


def _details(p: extract.ExtractedPlace) -> dict:
    return {"recommended": p.recommended, "price_hint": p.price_hint}


def _claim_deep_search(source_id: int, user_id: int) -> bool:
    """Count this post against the daily deep-search limits, if there's room. One statement, so two posts read at
    the same moment can't both take the last slot."""
    now = db.now()
    with db.session() as c:
        cur = c.execute(
            "UPDATE sources SET dug_at = ? WHERE id = ? "
            "AND (SELECT COUNT(*) FROM sources WHERE user_id = ? AND dug_at > ?) < ? "
            "AND (SELECT COUNT(*) FROM sources WHERE dug_at > ?) < ?",
            (now, source_id, user_id, now - DAY, DIG_DAILY, now - DAY, DIG_DAILY_ALL))
        return cur.rowcount == 1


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


def _map_search(fn, *args, **kw) -> places.Match | None:
    """A map search that counts "the search is slow or down" as "nothing found", so the caller falls back to
    what it already knows (a Maps link's own name and pin) instead of losing the save."""
    try:
        return fn(*args, **kw)
    except httpx.HTTPError as e:
        log.warning("map search failed, using the link's own pin: %s", type(e).__name__)
        return None


def _maps_place(url: str, hint: dict, http: httpx.Client) -> places.Match:
    """The place a Google Maps link (or a Takeout entry: name, coordinates, address) points at."""
    pin = None
    try:
        pin = extract.parse_google_maps(url, http)
    except extract.ExtractError:
        if not hint.get("name"):
            raise
    name = hint.get("name") or (pin.name if pin else "")
    lat = hint.get("lat") if hint.get("lat") is not None else (pin.lat if pin else None)
    lng = hint.get("lng") if hint.get("lng") is not None else (pin.lng if pin else None)
    near = (lat, lng) if lat is not None and lng is not None else None
    # The link's own pin says where the place is: take the name's match closest to it. An export's pin is exact;
    # a link's @lat,lng is where the map was looking, a little way off.
    pin_km = (0.3 if hint else 1.5) if near else None
    m = _map_search(places.find, name, address_hint=hint.get("address", ""), near=near, pin_km=pin_km) if name else None
    if m is None and name and hint.get("address"):
        m = _map_search(places.find, name, near=near, pin_km=pin_km)
    if m is not None and near and m.lat is not None:
        d = _haversine_m(m.lat, m.lng, *near)
        if hint and d > 300:
            m = None  # a same-named place elsewhere: the export's own pin is the truth
        elif d > 5000:
            m.lat, m.lng = near  # trust the pin over a far-away name match
    if m is None and near:
        m = _map_search(places.reverse, *near)
        if m:
            m.provider_id = ""  # the building at the pin, not the place itself: keep only where it is
            m.rating = m.rating_count = None
            m.website = m.phone = m.summary = ""
            m.lat, m.lng = near
            if name:
                m.name = name
        elif name:
            m = places.Match(name=name, lat=near[0], lng=near[1], address=hint.get("address", ""), provider="import")
    if m is None:
        raise extract.ExtractError("We couldn't find this place on the map." if hint
                                   else "We couldn't find that place on the map.")
    if name and len(name) <= len(m.name) + 10 and hint:
        m.name = name
    if hint.get("address") and not m.address:
        m.address = hint["address"]
    return m


def process_source(source_id: int, pasted: str = "", *, dig: bool = True) -> None:
    """Background job: read the link, find places, save them. Never raises.

    Order of looking, cheapest first: the caption (and any text the user typed); then, only for posts that
    clearly feature one place they don't name, the comments (Instagram, via Apify) and finally the web.
    dig=False skips those paid steps (imports read hundreds of posts at once)."""
    with db.session() as c:
        s = c.execute("SELECT * FROM sources WHERE id = ?", (source_id,)).fetchone()
    if not s:
        return
    hint = json.loads(s["hint"]) if s["hint"] else {}
    found: list[tuple[places.Match, str, str, dict, locate.Evidence]] = []
    meta: dict = {}
    checked: list[dict] = []
    try:
        # Every request, redirects included, must stay on the public internet (see netguard).
        with httpx.Client(timeout=20, headers={"User-Agent": extract.BROWSER_UA},
                          event_hooks={"request": [netguard.guard]}) as http:
            if s["kind"] == "google_maps":
                m = _maps_place(s["url"], hint, http)
                found.append((m, _kind_from_provider(m.primary_type), "", {}, locate.Evidence(via="maps")))
                meta = {"title": hint.get("name") or m.name}
            elif s["kind"] == "screenshot":
                meta = {"title": "Screenshot", "thumbnail_url": s["thumbnail_url"]}
                _progress(source_id, stage="caption")
                result = importer.read_screenshot(s["url"].split(":", 1)[1])
                meta["summary"] = result.summary
                anchor = None
                for p in result.places:
                    m, approx = _locate(p, anchor, use_address=True)
                    if m:
                        anchor = anchor or (m.lat, m.lng)
                        found.append((m, p.type, p.why, _details(p), locate.Evidence(via="screenshot", approximate=bool(approx), pinned_at=approx)))
                checked.append({"step": "caption", "found": len(found)})
                if not found:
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
                meta = {"title": content.title, "caption": content.caption, "author": content.author,
                        "thumbnail_url": content.thumbnail_url}
                _progress(source_id, stage="caption", meta=meta)

                # 1. caption and typed text
                result = extract.extract_places(extract.content_to_prompt(s["kind"], s["url"], content, pasted))
                meta["summary"] = result.summary
                via = "pasted" if pasted else "caption"
                anchor = None
                for p in result.places:
                    m, approx = _locate(p, anchor, use_address=bool(pasted))
                    if m:
                        anchor = anchor or (m.lat, m.lng)
                        found.append((m, p.type, p.why, _details(p), locate.Evidence(via=via, approximate=bool(approx), pinned_at=approx)))
                checked.append({"step": "caption", "found": len(found)})

                hidden = extract.hides_location(" ".join([content.caption, content.title, pasted]))
                unread = not (content.caption or content.title or content.body or pasted)
                worth_digging = dig and not found and (result.unnamed_place or hidden or bool(result.places) or unread)
                if worth_digging and (digging_possible or extract.ai_available()):
                    if not _claim_deep_search(source_id, s["user_id"]):
                        worth_digging = False
                        checked.append({"step": "limit"})

                # 2. comments
                if worth_digging and digging_possible:
                    _progress(source_id, stage="comments", checked=checked)
                    try:
                        comments = locate.fetch_instagram_comments(s["url"], content.author, http)
                        for p, cm in locate.places_from_comments(s["kind"], s["url"], content, comments):
                            m, approx = _locate(p, anchor, use_address=True)
                            if m:
                                anchor = anchor or (m.lat, m.lng)
                                ev = locate.Evidence(via="comment", author=cm.author, quote=cm.text[:600],
                                                     is_creator=cm.is_creator, approximate=bool(approx), pinned_at=approx)
                                found.append((m, p.type, p.why, _details(p), ev))
                        checked.append({"step": "comments", "count": len(comments), "found": len(found)})
                    except (locate.LocateError, extract.ExtractError) as e:
                        checked.append({"step": "comments", "error": str(e)})

                # 3. the web (cover image + search)
                if worth_digging and not found and extract.ai_available():
                    _progress(source_id, stage="web", checked=checked)
                    try:
                        w = locate.find_on_web(s["kind"], s["url"], content, http)
                        if w:
                            p = extract.ExtractedPlace(name=w.name, type=w.type, city=w.city, country=w.country,
                                                       address_hint=w.address, why="", recommended=[], price_hint="")
                            m, approx = _locate(p, anchor, use_address=True)
                            if m:
                                found.append((m, w.type, "", {}, locate.Evidence(
                                    via="web", url=w.evidence_url, note=w.evidence, approximate=bool(approx), pinned_at=approx)))
                        checked.append({"step": "web", "found": len(found)})
                    except extract.ExtractError as e:
                        checked.append({"step": "web", "error": str(e)})

                if not found:
                    if not dig and s["import_id"] and (result.unnamed_place or hidden or unread):
                        checked.append({"step": "skipped_dig"})  # the import can dig for these one at a time
                    raise extract.ExtractError(_not_found_message(result, checked, hidden))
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
            pids = []
            for m, ptype, why, details, ev in found:
                pid = _upsert_place(c, s["user_id"], m, ptype, why, details, created_at=s["created_at"])
                pids.append(pid)
                c.execute("INSERT OR IGNORE INTO place_sources (place_id, source_id, evidence) VALUES (?,?,?)",
                          (pid, source_id, ev.to_json()))
                if hint.get("note"):
                    c.execute("UPDATE places SET note = ? WHERE id = ? AND (note IS NULL OR note = '')", (hint["note"], pid))
            list_id = autolist.file_into(c, s["user_id"], pick, pids) if pick else None
            c.execute(
                "UPDATE sources SET status='done', stage=NULL, checked=?, title=?, caption=?, author=?, "
                "thumbnail_url=?, summary=?, completed_at=?, list_id=? WHERE id=?",
                (extract.dumps(checked), meta.get("title"), meta.get("caption"), meta.get("author"),
                 meta.get("thumbnail_url"), meta.get("summary"), db.now(), list_id, source_id))
    except extract.ExtractError as e:
        _fail(source_id, str(e), meta, checked)
    except Exception:  # noqa: BLE001 - background job must record every failure
        logging.getLogger("spotlist.links").exception("reading source %s failed", source_id)
        _fail(source_id, "We couldn't read this link. Try again in a moment.", meta, checked)


def _fail(source_id: int, message: str, meta: dict, checked: list | None = None) -> None:
    # keep whatever was read, so the app can show the caption back and a retry has context
    with db.session() as c:
        c.execute("UPDATE sources SET status='failed', stage=NULL, error=?, checked=?, title=?, caption=?, author=?, "
                  "thumbnail_url=?, summary=?, completed_at=? WHERE id=?",
                  (message, extract.dumps(checked or []), meta.get("title"), meta.get("caption"), meta.get("author"),
                   meta.get("thumbnail_url"), meta.get("summary"), db.now(), source_id))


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
    sql = f"SELECT places.*, {db.first_source()} FROM places WHERE user_id = ?"
    args = [u["id"]]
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
        return [db.place_row(r) for r in c.execute(sql + " ORDER BY created_at DESC", args)]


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
        rows = c.execute(f"SELECT places.*, {db.first_source()} FROM places WHERE user_id = ? AND lat IS NOT NULL",
                         (u["id"],)).fetchall()
    hits = []
    for r in rows:
        d = _haversine_m(lat, lng, r["lat"], r["lng"])
        if d <= radius_m:
            hits.append({**db.place_row(r), "distance_m": round(d)})
    return sorted(hits, key=lambda h: h["distance_m"])


@app.get("/api/places/search")
def search_places(q: str, lat: float | None = None, lng: float | None = None, u=Depends(current_user)):
    """Look up a place to save by hand (not from a link)."""
    near = (lat, lng) if lat is not None and lng is not None else None
    try:
        hits = places.search(q, near, 8)
    except httpx.HTTPError:
        raise HTTPException(502, "Place search is unavailable right now")
    return [h.__dict__ for h in hits]


class ManualPlaceIn(BaseModel):
    name: str
    lat: float
    lng: float
    address: str = ""
    city: str = ""
    country: str = ""
    country_code: str = ""
    provider: str = ""
    provider_id: str = ""
    primary_type: str = ""


@app.post("/api/places", status_code=201)
def save_place(body: ManualPlaceIn, u=Depends(current_user)):
    m = places.Match(**body.model_dump())
    with db.session() as c:
        pid = _upsert_place(c, u["id"], m, _kind_from_provider(m.primary_type), "", {})
        return db.place_row(c.execute("SELECT * FROM places WHERE id = ?", (pid,)).fetchone())


@app.get("/api/places/{pid}")
def get_place(pid: int, u=Depends(current_user)):
    with db.session() as c:
        p = _can_see_place(c, u["id"], pid)
        if not p:
            raise HTTPException(404, "Not found")
        mine = p["user_id"] == u["id"]
        out = db.place_row(p) if mine else friends.public_place(p)
        out["mine"] = mine
        # another person's imported screenshots can show their chats or photos: only the owner sees those
        out["sources"] = [dict(r) for r in c.execute(
            "SELECT s.id, s.url, s.kind, s.title, s.author, s.thumbnail_url, ps.evidence FROM sources s "
            "JOIN place_sources ps ON ps.source_id = s.id WHERE ps.place_id = ?" + ("" if mine else
            " AND s.kind != 'screenshot'") + " ORDER BY s.created_at, s.id", (pid,))]
        for src in out["sources"]:
            src["evidence"] = json.loads(src["evidence"]) if src["evidence"] else {}
        out["collections"] = [dict(r) for r in c.execute(
            "SELECT c.id, c.title, c.emoji FROM collections c JOIN collection_items ci ON ci.collection_id = c.id "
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


@app.patch("/api/places/{pid}")
def patch_place(pid: int, body: PlacePatch, u=Depends(current_user)):
    fields = body.model_dump(exclude_none=True)
    with db.session() as c:
        if not c.execute("SELECT 1 FROM places WHERE id = ? AND user_id = ?", (pid, u["id"])).fetchone():
            raise HTTPException(404, "Not found")
        for k, v in fields.items():
            c.execute(f"UPDATE places SET {k} = ? WHERE id = ?", (int(v) if isinstance(v, bool) else v, pid))
        if "visited" in fields:
            c.execute("UPDATE places SET visited_at = CASE WHEN visited = 1 THEN COALESCE(visited_at, ?) END "
                      "WHERE id = ?", (db.now(), pid))
            if not fields["visited"]:
                ratings.clear(c, pid)  # not been after all: no verdict either
        return db.place_row(c.execute("SELECT * FROM places WHERE id = ?", (pid,)).fetchone())


class RateIn(BaseModel):
    verdict: Literal["loved", "fine", "meh"]
    position: int = Field(ge=0, le=100000)  # 0 = better than every other place with this verdict


@app.post("/api/places/{pid}/rate")
def rate_place(pid: int, body: RateIn, u=Depends(current_user)):
    with db.session() as c:
        if not c.execute("SELECT 1 FROM places WHERE id = ? AND user_id = ?", (pid, u["id"])).fetchone():
            raise HTTPException(404, "Not found")
        ratings.rate(c, u["id"], pid, body.verdict, body.position)
        return db.place_row(c.execute("SELECT * FROM places WHERE id = ?", (pid,)).fetchone())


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


def _collection_out(c, col: sqlite3.Row, uid: int, with_items: bool = False) -> dict:
    d = dict(col)
    d["is_public"] = bool(d["is_public"])
    d["auto"] = bool(d.get("auto"))
    d["friends_visible"] = bool(d.get("friends_visible", 1))
    d["role"] = _member_role(c, col["id"], uid)
    if d["role"] != "owner":
        d.pop("invite_code", None)
    d["count"] = c.execute("SELECT COUNT(*) FROM collection_items WHERE collection_id = ?", (col["id"],)).fetchone()[0]
    d["members"] = [dict(r) for r in c.execute(
        "SELECT u.id, u.display_name, u.username, cm.role FROM collection_members cm JOIN users u ON u.id = cm.user_id "
        "WHERE cm.collection_id = ? ORDER BY cm.joined_at", (col["id"],))]
    d["cities"] = [r[0] for r in c.execute(
        "SELECT p.city FROM collection_items ci JOIN places p ON p.id = ci.place_id WHERE ci.collection_id = ? "
        "AND p.city != '' GROUP BY p.city ORDER BY COUNT(*) DESC LIMIT 3", (col["id"],))]
    d["city_count"] = c.execute(
        "SELECT COUNT(DISTINCT p.city) FROM collection_items ci JOIN places p ON p.id = ci.place_id "
        "WHERE ci.collection_id = ? AND p.city != ''", (col["id"],)).fetchone()[0]
    # where its places are, for the small map on the list's cover: [lat, lng, kind], newest first
    d["pins"] = [[round(r[0], 5), round(r[1], 5), r[2]] for r in c.execute(
        "SELECT p.lat, p.lng, p.type FROM collection_items ci JOIN places p ON p.id = ci.place_id "
        "WHERE ci.collection_id = ? AND p.lat IS NOT NULL AND p.lng IS NOT NULL "
        "ORDER BY ci.created_at DESC LIMIT 40", (col["id"],))]
    if with_items:
        d["items"] = [{**(db.place_row(r) if r["user_id"] == uid else friends.public_place(r)),
                       "added_by": r["added_by"]} for r in c.execute(
            f"SELECT p.*, {db.first_source('p')}, ci.added_by FROM collection_items ci JOIN places p ON p.id = ci.place_id "
            "WHERE ci.collection_id = ? ORDER BY ci.created_at DESC", (col["id"],))]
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
        cur = c.execute("INSERT INTO collections (owner_id, title, emoji, is_public, invite_code, created_at) "
                        "VALUES (?,?,?,?,?,?)",
                        (u["id"], body.title.strip(), body.emoji, int(body.is_public), secrets.token_urlsafe(8), db.now()))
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


@app.post("/api/collections/join/{code}")
def join_collection(code: str, u=Depends(current_user)):
    with db.session() as c:
        col = c.execute("SELECT * FROM collections WHERE invite_code = ?", (code,)).fetchone()
        if not col:
            raise HTTPException(404, "This invite link isn't valid anymore")
        c.execute("INSERT OR IGNORE INTO collection_members VALUES (?,?,?,?)", (col["id"], u["id"], "editor", db.now()))
        return _collection_out(c, col, u["id"])


@app.post("/api/collections/{cid}/leave", status_code=204)
def leave_collection(cid: int, u=Depends(current_user)):
    with db.session() as c:
        col = _get_collection(c, cid, u["id"])
        if col["owner_id"] == u["id"]:
            raise HTTPException(400, "The owner can't leave; delete the list instead")
        c.execute("DELETE FROM collection_members WHERE collection_id = ? AND user_id = ?", (cid, u["id"]))


# ------------------------------------------------------------------ imports (old saves from elsewhere)
@app.on_event("startup")
def _start_import_workers():
    importer.start_workers(process_source)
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


@app.post("/api/imports/file", status_code=201)
async def import_file(request: Request, name: str = "", u=Depends(current_user)):
    """An export file, as the raw request body: Instagram's or Google Takeout's .zip, or a file from inside one."""
    from starlette.concurrency import run_in_threadpool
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
    with db.session() as c:
        iid = importer.create(c, u["id"], kind, items)
        return importer.out(c, _import_or_404(c, iid, u["id"]))


class ImportLinksIn(BaseModel):
    text: str = Field(min_length=4, max_length=500_000)


@app.post("/api/imports/links", status_code=201)
def import_links(body: ImportLinksIn, u=Depends(current_user)):
    items = importer.link_items(body.text)
    if not items:
        raise HTTPException(422, "We couldn't find any links in that text.")
    with db.session() as c:
        iid = importer.create(c, u["id"], "links", items)
        return importer.out(c, _import_or_404(c, iid, u["id"]))


@app.post("/api/imports/screenshots", status_code=201)
async def import_screenshot(request: Request, u=Depends(current_user)):
    """One screenshot, as the raw request body. It is read right away (within the daily import allowance)."""
    if not extract.ai_available():
        raise HTTPException(503, "Reading screenshots is switched off right now. Pasted links still work.")
    path = await _read_body(request, 25 * 1024 * 1024, "That picture is over 25 MB.")
    try:
        with open(path, "rb") as f:
            raw = f.read()
    finally:
        os.unlink(path)
    with db.session() as c:
        try:
            iid = importer.add_screenshot(c, u["id"], raw, _base_url(request))
        except importer.ImportError_ as e:
            raise HTTPException(422, str(e))
        return importer.out(c, _import_or_404(c, iid, u["id"]))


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
        if n == 0 and c.execute("SELECT 1 FROM sources WHERE import_id = ? AND status = 'staged'", (iid,)).fetchone():
            raise HTTPException(429, f"You've brought in {importer.IMPORT_DAILY} saves in the last day. "
                                     "The rest wait here: come back tomorrow and tap Continue.")
        if n == 0 and imp["status"] == "preview":
            c.execute("UPDATE imports SET status = 'done', finished_at = ? WHERE id = ?", (db.now(), iid))
        return importer.out(c, _import_or_404(c, iid, u["id"]), detail=True)


@app.post("/api/imports/{iid}/cancel")
def cancel_import(iid: int, u=Depends(current_user)):
    """Stop: whatever hasn't been read yet is dropped. Saves already made stay."""
    with db.session() as c:
        _import_or_404(c, iid, u["id"])
        c.execute("DELETE FROM sources WHERE import_id = ? AND status IN ('staged', 'queued')", (iid,))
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
                  "hint = ? WHERE id = ?", (db.now(), extract.dumps(hint), sid))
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
        if not other:
            raise HTTPException(404, f"No one on Spotlist is called @{name}. Check the spelling, or send them your link.")
        if other["id"] == u["id"]:
            raise HTTPException(409, "That's you!")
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
        if not other:
            raise HTTPException(404, "That friend link isn't valid anymore. Ask your friend to send it again.")
        if other["id"] == u["id"]:
            raise HTTPException(409, "That's your own link. Send it to a friend instead.")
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


@app.get("/api/friends/{uid}/places")
def friend_places(uid: int, u=Depends(current_user)):
    with db.session() as c:
        other = _friend_or_404(c, uid)
        if friends.status(c, u["id"], uid) != "friends":
            raise HTTPException(404, "Not found")
        rows = friends.visible_places(c, u["id"], uid)
        mine = friends.MineIndex(c, u["id"])
        out = []
        for r in rows:
            d = friends.public_place(r)
            d["mine"] = False
            d["also_mine"] = mine.has(r)
            out.append(d)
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
            return db.place_row(p)
        have = friends.mine_matching(c, u["id"], p)
        if have:
            return db.place_row(c.execute("SELECT * FROM places WHERE id = ?", (have,)).fetchone())
        cols = ("name", "type", "lat", "lng", "address", "city", "country", "country_code", "provider",
                "provider_id", "rating", "rating_count", "price_level", "website", "phone", "maps_url",
                "opening_hours", "summary", "details")
        cur = c.execute(f"INSERT INTO places (user_id, {', '.join(cols)}, created_at) "
                        f"VALUES (?, {', '.join('?' * len(cols))}, ?)", (u["id"], *[p[k] for k in cols], db.now()))
        # the reels it came from come along, so the copy can say where it was found
        for r in c.execute("SELECT ps.source_id, ps.evidence FROM place_sources ps JOIN sources s ON s.id = ps.source_id "
                           "WHERE ps.place_id = ? AND s.kind != 'screenshot'", (pid,)).fetchall():
            c.execute("INSERT OR IGNORE INTO place_sources (place_id, source_id, evidence) VALUES (?,?,?)",
                      (cur.lastrowid, r["source_id"], r["evidence"]))
        return db.place_row(c.execute("SELECT * FROM places WHERE id = ?", (cur.lastrowid,)).fetchone())


@app.get("/privacy", response_class=HTMLResponse)
def privacy_page():
    page = legal.privacy(CONTACT_EMAIL, OPERATOR, places.provider_name() == "google")
    return HTMLResponse(page, headers={"Cache-Control": "public, max-age=3600"})


# The page app stores link to for deleting an account without the app. Plain form posts, no cookies.
_NO_STORE = {"Cache-Control": "no-store", "X-Frame-Options": "DENY", "Referrer-Policy": "no-referrer"}


@app.get("/account/delete", response_class=HTMLResponse)
def delete_account_page():
    return HTMLResponse(legal.delete_form(email=CONTACT_EMAIL), headers=_NO_STORE)


@app.post("/account/delete", response_class=HTMLResponse)
async def delete_account_web(request: Request):
    from urllib.parse import parse_qs
    raw = await request.body()
    if len(raw) > 4096:
        raise HTTPException(413, "Too long")
    form = {k: v[0] for k, v in parse_qs(raw.decode("utf-8", "replace")).items()}
    username, password = form.get("username", "")[:254], form.get("password", "")[:account.MAX_PASSWORD]
    try:
        with db.session() as c:
            u = _check_login(c, username, password, request)
            _delete_user(c, u["id"])
    except HTTPException as e:
        return HTMLResponse(legal.delete_form(e.detail, username, CONTACT_EMAIL), status_code=e.status_code,
                            headers=_NO_STORE)
    log.info("account deleted from the web page")
    return HTMLResponse(legal.delete_done(), headers=_NO_STORE)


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
    try:
        with open(path, "rb") as f:
            raw = f.read()
    finally:
        os.unlink(path)
    with db.session() as c:
        try:
            return chat.store_file(c, u["id"], raw, name)
        except chat.FileError as e:
            raise HTTPException(422, str(e))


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
    return {"ok": True, "ai": extract.ai_available(), "places_provider": places.provider_name(),
            "backup_age_h": backup.last_age_hours()}
