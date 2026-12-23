"""The page where reports are read and acted on: /admin. Plain server-made HTML, no scripts.

Only people named in SPOTLIST_ADMINS get in, with their own Spotlist username and password. The sign-in lives in a
cookie that only this page gets, says who it is and when it runs out, and is signed with the server's key together
with the password, so changing the password ends it. Everything shown here was typed by someone: escape all of it.
"""
from __future__ import annotations

import hmac
import json
import sqlite3
import time
from html import escape as e

from . import account, legal, safety

COOKIE = "spotlist_admin"
LASTS = 8 * 3600
HEADERS = {"Cache-Control": "no-store", "X-Frame-Options": "DENY", "Referrer-Policy": "same-origin",
           "Content-Security-Policy": "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; "
                                      "base-uri 'none'; frame-ancestors 'none'"}


def _sign(uid: int, until: int, password_hash: str, use: str = "admin") -> str:
    return account.subject(use, f"{uid}.{until}.{password_hash}")


def ticket(u: sqlite3.Row) -> str:
    until = int(time.time()) + LASTS
    return f"{u['id']}.{until}.{_sign(u['id'], until, u['password_hash'])}"


def who(c, cookie: str) -> sqlite3.Row | None:
    """The person this cookie belongs to, if it is still good and they may still act on reports."""
    try:
        uid, until, sig = cookie.split(".")
        uid, until = int(uid), int(until)
    except (ValueError, AttributeError):
        return None
    if until < time.time():
        return None
    u = c.execute("SELECT * FROM users WHERE id = ? AND suspended_at IS NULL", (uid,)).fetchone()
    if not u or not u["password_hash"] or not safety.is_admin(u):
        return None
    return u if hmac.compare_digest(sig, _sign(uid, until, u["password_hash"])) else None


def form_key(cookie: str) -> str:
    """Goes in every form, so another website can't press a button here on somebody's behalf."""
    return account.subject("admin-form", cookie)


CSS = """<style>
.rep { padding-bottom: 16px; }
.top { display: flex; justify-content: space-between; gap: 12px; align-items: baseline; flex-wrap: wrap; }
.tag { font-size: 13px; font-weight: 700; color: var(--mint); }
.when { font-size: 13px; color: var(--soft); }
.said { background: var(--bg); border-radius: 14px; padding: 12px 14px; margin: 10px 0; overflow-wrap: anywhere; white-space: pre-wrap; color: var(--ink); font-size: 15px; }
.acts { display: flex; gap: 8px; flex-wrap: wrap; margin: 12px 0 0; }
.acts button, .out button { width: auto; margin: 0; padding: 10px 16px; font-size: 15px; border-radius: 12px; }
.acts .plain, .out .plain { background: transparent; color: var(--ink); border: 1px solid var(--line); }
.out { margin: 0; }
</style>"""


def login_page(error: str = "", username: str = "") -> str:
    if not safety.admins():
        return legal._page("Reports", """<h1>Reports</h1>
<p class="lede">Nobody can open this page yet. Add a variable called SPOTLIST_ADMINS to the server, with the username of whoever looks after reports.</p>""")
    err = f'<p class="bad" role="alert">{e(error)}</p>' if error else ""
    return legal._page("Reports", f"""<h1>Reports</h1>
<p class="lede">For the people who look after Spotlist. Sign in with your own Spotlist account.</p>
<section>
<form method="post" action="/admin/signin">
<label for="u">Email or username</label>
<input id="u" name="username" autocomplete="username" autocapitalize="none" spellcheck="false" required value="{e(username)}">
<label for="p">Password</label>
<input id="p" name="password" type="password" autocomplete="current-password" required>
{err}
<button type="submit" style="background:#0A7D5F">Sign in</button>
</form>
</section>""")


_KIND = {"person": "A person", "place": "A place", "list": "A list", "vote": "A vote", "answer": "An answer from Ask"}
_REMOVE = {"person": "Reset their name", "place": "Delete the place", "list": "Delete the list",
           "vote": "Delete the vote", "answer": "Delete the answer"}
_DONE = {"dismiss": "Nothing wrong", "remove": "Removed", "suspend": "Suspended"}


def _when(ts: float) -> str:
    return time.strftime("%d %b %Y, %H:%M UTC", time.gmtime(ts))


def _what(s: dict) -> str:
    lines = []
    if s.get("name"):
        lines.append(s["name"] + (f" (@{s['username']})" if s.get("username") else ""))
    if s.get("title"):
        lines.append(" ".join(x for x in (s.get("emoji", ""), s["title"], f"· {s['city']}" if s.get("city") else "") if x))
    if s.get("question"):
        lines.append(f"Asked: {s['question']}")
    if s.get("text"):
        lines.append(("Answered: " if s.get("question") else "") + s["text"])
    if s.get("items"):
        lines.append("In it: " + ", ".join(s["items"]))
    if s.get("lists"):
        lines.append("Their lists: " + ", ".join(s["lists"]))
    if s.get("names"):
        lines.append("Names typed by voters: " + ", ".join(s["names"]))
    return "\n".join(lines) or "Nothing was kept."


def reports_page(c, cookie: str, note: str = "") -> str:
    key = e(form_key(cookie))
    rows = c.execute("SELECT r.*, who.display_name AS by_name, p.suspended_at, "
                     "(SELECT COUNT(DISTINCT COALESCE(x.reporter_id, -x.id)) FROM reports x WHERE x.person_id = r.person_id) AS total "
                     "FROM reports r LEFT JOIN users who ON who.id = r.reporter_id LEFT JOIN users p ON p.id = r.person_id "
                     "WHERE r.handled_at IS NULL ORDER BY (r.reason = 'child') DESC, r.created_at LIMIT 100").fetchall()
    cards = []
    for r in rows:
        button = lambda do, label, cls="": (f'<button class="{cls}" name="do" value="{do}">{e(label)}</button>')  # noqa: E731
        suspend = button("suspend", "Suspend the person") if r["person_id"] and not r["suspended_at"] else ""
        more = f" · reported by {r['total']} people" if (r["total"] or 0) > 1 else ""
        cards.append(f"""<section class="rep">
<div class="top"><h2>{e(_KIND[r["kind"]])}</h2><span class="when">{_when(r["created_at"])}</span></div>
<span class="tag">{e(safety.REASONS.get(r["reason"], r["reason"]))}{more}</span>
<div class="said">{e(_what(json.loads(r["snapshot"])))}</div>
{f'<p class="note"><b>They wrote:</b> {e(r["note"])}</p>' if r["note"] else ''}
<p class="note">From {e(r["by_name"]) if r["by_name"] else "the web page, or an account that is gone"}</p>
<form method="post" action="/admin/act" class="acts">
<input type="hidden" name="key" value="{key}"><input type="hidden" name="report" value="{r["id"]}">
{button("dismiss", "Nothing wrong", "plain")}{button("remove", _REMOVE[r["kind"]])}{suspend}
</form></section>""")
    gone = c.execute("SELECT id, display_name, username, suspended_at FROM users WHERE suspended_at IS NOT NULL "
                     "ORDER BY suspended_at DESC LIMIT 100").fetchall()
    suspended = "".join(f"""<form method="post" action="/admin/lift" class="acts">
<input type="hidden" name="key" value="{key}"><input type="hidden" name="person" value="{u["id"]}">
<p class="note" style="margin:0;flex:1"><b>{e(u["display_name"])}</b>{f" @{e(u['username'])}" if u["username"] else ""}, {_when(u["suspended_at"])}</p>
<button class="plain">Let them back in</button></form>""" for u in gone)
    done = c.execute("SELECT kind, action, handled_at, snapshot FROM reports WHERE handled_at IS NOT NULL "
                     "ORDER BY handled_at DESC LIMIT 15").fetchall()
    settled = "".join(f'<li>{e(_KIND[d["kind"]])}: {e(_DONE.get(d["action"], d["action"] or ""))}, {_when(d["handled_at"])}</li>'
                      for d in done)
    n = len(rows)
    return legal._page("Reports", f"""{CSS}<h1>Reports</h1>
<p class="lede">{"Nothing waiting. All clear." if not n else f"{n} waiting. Anything that harms a child comes first: act on it today."}</p>
{f'<p class="note" role="status"><b>{e(note)}</b></p>' if note else ''}
{"".join(cards)}
{f'<section class="rep"><h2>Suspended</h2>{suspended}</section>' if suspended else ''}
{f'<section><h2>Settled lately</h2><ul>{settled}</ul></section>' if settled else ''}
<form method="post" action="/admin/signout" class="out"><input type="hidden" name="key" value="{key}"><button class="plain">Sign out</button></form>""")
