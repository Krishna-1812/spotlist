"""Keeping people safe: agreeing to the terms, blocking, reporting, and what happens to a report.

Google Play and the App Store both ask this of any app where people see each other's words: terms to accept before
taking part, a way to report anything or anyone, a way to block people, and someone who acts on the reports.

- Blocking is one-sided to set up and two-sided in effect: neither can add, invite or see the other. The blocked
  person isn't told; to them the other simply can't be found.
- A report keeps a small copy of what was reported, so it can still be judged after it was changed or deleted.
- The people who may act on reports are named in SPOTLIST_ADMINS (see admin.py).
"""
from __future__ import annotations

import json
import os
import re
import secrets
import sqlite3

from . import db, friends, polls

# Change this when the terms change in a way people should agree to again; the app then asks everyone once more.
TERMS_VERSION = "2026-12-23"
KEEP_REPORTS_DAYS = 365

# What can be wrong, in the order the app lists it. The words are shown on the report page and in the app.
REASONS = {
    "abuse": "Bullying, hate or harassment",
    "sexual": "Nudity or sexual content",
    "danger": "Violence or something dangerous",
    "child": "Harms a child",
    "spam": "Spam or a scam",
    "pretend": "Pretending to be someone else",
    "copyright": "Uses my work without permission",
    "wrong": "Wrong or offensive answer",
    "other": "Something else",
}
KINDS = ("person", "place", "list", "vote", "answer")


# ------------------------------------------------------------------ the terms
def accepted(u: sqlite3.Row) -> bool:
    return u["terms_version"] == TERMS_VERSION


def accept(c, uid: int) -> None:
    c.execute("UPDATE users SET terms_version = ?, terms_at = ? WHERE id = ?", (TERMS_VERSION, db.now(), uid))


# ------------------------------------------------------------------ blocking
def blocks(c, me: int, other: int) -> bool:
    """Whether I blocked them."""
    return c.execute("SELECT 1 FROM blocks WHERE user_id = ? AND blocked_id = ?", (me, other)).fetchone() is not None


def apart(c, a: int, b: int) -> bool:
    """Whether either has blocked the other."""
    return blocks(c, a, b) or blocks(c, b, a)


def blocked_ids(c, me: int) -> set[int]:
    return {r[0] for r in c.execute("SELECT blocked_id FROM blocks WHERE user_id = ?", (me,))}


def block(c, me: int, other: int) -> None:
    """Ends the friendship and takes each off the other's shared lists. What they added to a list stays in it for
    everyone else, as it does when someone leaves."""
    c.execute("INSERT OR IGNORE INTO blocks (user_id, blocked_id, created_at) VALUES (?,?,?)", (me, other, db.now()))
    friends.remove(c, me, other)
    for owner, member in ((me, other), (other, me)):
        c.execute("DELETE FROM collection_members WHERE user_id = ? AND collection_id IN "
                  "(SELECT id FROM collections WHERE owner_id = ?)", (member, owner))


def unblock(c, me: int, other: int) -> None:
    c.execute("DELETE FROM blocks WHERE user_id = ? AND blocked_id = ?", (me, other))


def blocked_people(c, me: int) -> list[dict]:
    return [{"id": r["id"], "display_name": r["display_name"], "username": r["username"] or "", "at": r["created_at"]}
            for r in c.execute("SELECT u.id, u.display_name, u.username, b.created_at FROM blocks b "
                               "JOIN users u ON u.id = b.blocked_id WHERE b.user_id = ? ORDER BY b.created_at DESC", (me,))]


def known(c, me: int, other: int) -> bool:
    """Whether these two have anything to do with each other: only then can one report or block the other, so ids
    can't be tried one by one to find out who exists."""
    if friends.status(c, me, other) != "none" or blocks(c, me, other):
        return True
    return c.execute("SELECT 1 FROM collection_members a JOIN collection_members b ON b.collection_id = a.collection_id "
                     "WHERE a.user_id = ? AND b.user_id = ? LIMIT 1", (me, other)).fetchone() is not None


# ------------------------------------------------------------------ reporting
def _name(c, uid: int | None) -> dict:
    u = c.execute("SELECT display_name, username FROM users WHERE id = ?", (uid,)).fetchone() if uid else None
    return {"name": u["display_name"], "username": u["username"] or ""} if u else {"name": "", "username": ""}


def snapshot(c, kind: str, row) -> tuple[int | None, dict]:
    """Whose content this is, and a small copy of it as it is now."""
    if kind == "person":
        lists = [r["title"] for r in c.execute("SELECT title FROM collections WHERE owner_id = ? AND friends_visible = 1 "
                                               "ORDER BY created_at DESC LIMIT 10", (row["id"],))]
        return row["id"], {**_name(c, row["id"]), "lists": lists}
    if kind == "place":
        return row["user_id"], {**_name(c, row["user_id"]), "title": row["name"], "city": row["city"] or "",
                                "text": (row["summary"] or "")[:500]}
    if kind == "list":
        items = [r["name"] for r in c.execute("SELECT p.name FROM collection_items ci JOIN places p ON p.id = ci.place_id "
                                              "WHERE ci.collection_id = ? LIMIT 20", (row["id"],))]
        return row["owner_id"], {**_name(c, row["owner_id"]), "title": row["title"], "emoji": row["emoji"] or "",
                                 "items": items}
    if kind == "vote":
        d = polls.out(c, row)
        return row["owner_id"], {**_name(c, row["owner_id"]), "title": d["title"], "items": [o["name"] for o in d["options"]],
                                 "names": d["names"][:60]}
    if kind == "answer":  # nobody wrote it: the question is kept so the answer makes sense
        q = c.execute("SELECT text FROM chat_messages WHERE chat_id = ? AND id < ? AND role = 'user' ORDER BY id DESC "
                      "LIMIT 1", (row["chat_id"], row["id"])).fetchone()
        return None, {"question": (q["text"] if q else "")[:1500], "text": row["text"][:4000]}
    raise ValueError(kind)


def add_report(c, reporter: int | None, kind: str, row, reason: str, note: str) -> int:
    person, snap = snapshot(c, kind, row)
    # The same person pressing the button twice makes one report.
    if reporter is not None:
        old = c.execute("SELECT id FROM reports WHERE reporter_id = ? AND kind = ? AND target_id = ? AND handled_at IS NULL",
                        (reporter, kind, row["id"])).fetchone()
        if old:
            c.execute("UPDATE reports SET reason = ?, note = ?, snapshot = ? WHERE id = ?",
                      (reason, note, json.dumps(snap, ensure_ascii=False), old["id"]))
            return old["id"]
    return c.execute("INSERT INTO reports (reporter_id, kind, target_id, person_id, reason, note, snapshot, created_at) "
                     "VALUES (?,?,?,?,?,?,?,?)", (reporter, kind, row["id"], person, reason, note,
                                                  json.dumps(snap, ensure_ascii=False), db.now())).lastrowid


def prune(c) -> None:
    """Settled reports are kept for a year, then deleted. Open ones wait until somebody has looked."""
    c.execute("DELETE FROM reports WHERE handled_at IS NOT NULL AND created_at < ?",
              (db.now() - KEEP_REPORTS_DAYS * 86400,))


# ------------------------------------------------------------------ acting on a report
def admins() -> set[str]:
    """Usernames, or confirmed email addresses, that may act on reports."""
    return {x.strip().lstrip("@").lower() for x in re.split(r"[,\s]+", os.environ.get("SPOTLIST_ADMINS", "")) if x.strip()}


def is_admin(u: sqlite3.Row) -> bool:
    """An email only counts once it is confirmed: anyone can type an address when they sign up."""
    names = admins()
    return bool((u["username"] and u["username"].lower() in names) or
                (u["email"] and u["email_verified"] and u["email"].lower() in names))


def reserved(username: str) -> bool:
    """A username named in SPOTLIST_ADMINS can't be newly taken, or whoever took it first could read the reports."""
    return username.lower() in admins()


SUSPENDED = "This account was suspended for breaking Spotlist's terms."


def suspend(c, uid: int) -> None:
    c.execute("UPDATE users SET suspended_at = ? WHERE id = ?", (db.now(), uid))


def lift(c, uid: int) -> None:
    c.execute("UPDATE users SET suspended_at = NULL WHERE id = ?", (uid,))


def take_down(c, report: sqlite3.Row) -> bool:
    """Remove what was reported. A person isn't removed: their name goes back to a plain one."""
    kind, target = report["kind"], report["target_id"]
    if kind == "place":
        return c.execute("DELETE FROM places WHERE id = ?", (target,)).rowcount > 0
    if kind == "list":
        return c.execute("DELETE FROM collections WHERE id = ?", (target,)).rowcount > 0
    if kind == "vote":
        return c.execute("DELETE FROM polls WHERE id = ?", (target,)).rowcount > 0
    if kind == "answer":
        return c.execute("DELETE FROM chat_messages WHERE id = ? AND role = 'assistant'", (target,)).rowcount > 0
    if kind == "person":
        # a plain username, not none: some people sign in with it
        return c.execute("UPDATE users SET display_name = 'Friend', username = CASE WHEN username IS NULL THEN NULL "
                         "ELSE ? END WHERE id = ?", (f"user{target}_{secrets.token_hex(3)}", target)).rowcount > 0
    return False


def settle(c, rid: int, action: str, by: int) -> None:
    c.execute("UPDATE reports SET handled_at = ?, action = ?, handled_by = ? WHERE id = ? AND handled_at IS NULL",
              (db.now(), action, by, rid))
