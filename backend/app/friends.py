"""Friends: mutual friendships, what each person lets friends see, friends' maps and their recent activity.

What a friend can see of your saves is set by users.share_mode:
  all   - every place you saved (the default)
  lists - only places in lists you own that are marked friends_visible (all lists, until you hide one)
  none  - nothing; you still see theirs if they share
Your notes and the screenshots you imported are never shown to anyone else.
"""
from __future__ import annotations

import math
import re
import secrets
import sqlite3

from . import db
from .places import name_key

SHARE_MODES = ("all", "lists", "none")
MAX_OUTGOING = 40          # pending requests one person can have open at once
FEED_DAYS = 30
MATCH_RADIUS_M = 300       # "the same place" when two saves share a name and are this close
                           # (pins for one cafe from OSM, an address lookup or a rounded link land 200 m+ apart)
PRIVATE_FIELDS = ("note",)


def pair(a: int, b: int) -> tuple[int, int]:
    return (a, b) if a < b else (b, a)


def status(c, me: int, other: int) -> str:
    """none | friends | sent (I asked them) | received (they asked me)."""
    a, b = pair(me, other)
    r = c.execute("SELECT status, requested_by FROM friendships WHERE a = ? AND b = ?", (a, b)).fetchone()
    if not r:
        return "none"
    if r["status"] == "accepted":
        return "friends"
    return "sent" if r["requested_by"] == me else "received"


def friend_ids_sql() -> str:
    """A subquery giving the ids of the person's friends; bind the person's id three times."""
    return ("SELECT CASE WHEN a = ? THEN b ELSE a END FROM friendships "
            "WHERE (a = ? OR b = ?) AND status = 'accepted'")


def friend_ids(c, me: int) -> list[int]:
    return [r[0] for r in c.execute(friend_ids_sql(), (me, me, me))]


# What a friend may see of a place: its owner shares everything, or shares lists and the place is in a visible one.
# Nothing of somebody who is suspended.
VISIBLE = """(o.suspended_at IS NULL AND (o.share_mode = 'all' OR (o.share_mode = 'lists' AND EXISTS (
    SELECT 1 FROM collection_items ci JOIN collections col ON col.id = ci.collection_id
    WHERE ci.place_id = p.id AND col.owner_id = p.user_id AND col.friends_visible = 1))))"""


def visible_places(c, viewer: int, owner: int | None = None, since: float | None = None) -> list[sqlite3.Row]:
    """Friends' places the viewer may see (one friend's, when owner is given), newest first."""
    sql = (f"SELECT p.*, o.display_name AS owner_name FROM places p JOIN users o ON o.id = p.user_id "
           f"WHERE p.user_id IN ({friend_ids_sql()}) AND {VISIBLE}")
    args: list = [viewer, viewer, viewer]
    if owner is not None:
        sql += " AND p.user_id = ?"
        args.append(owner)
    if since is not None:
        sql += " AND (p.created_at >= ? OR p.visited_at >= ?)"
        args += [since, since]
    return c.execute(sql + " ORDER BY p.created_at DESC", args).fetchall()


def can_see(c, viewer: int, pid: int) -> sqlite3.Row | None:
    return c.execute(
        f"SELECT p.* FROM places p JOIN users o ON o.id = p.user_id WHERE p.id = ? "
        f"AND p.user_id IN ({friend_ids_sql()}) AND {VISIBLE}", (pid, viewer, viewer, viewer)).fetchone()


def public_place(r: sqlite3.Row) -> dict:
    """A friend's place as others see it: no private note."""
    d = db.place_row(r)
    for k in PRIVATE_FIELDS:
        d[k] = ""
    for k in ("owner_name", "verdict", "rank"):  # how someone ranks their places is theirs
        d.pop(k, None)
    return d


def public_places(c, rows) -> list[dict]:
    """Friends' places as others see them, each with its picture (never one from their own screenshots)."""
    out = [public_place(r) for r in rows]
    pics = db.photos(c, [d["id"] for d in out], mine=False)
    for d in out:
        d["photo"] = pics.get(d["id"], "")
    return out


def person(c, u: sqlite3.Row, viewer: int | None = None) -> dict:
    out = {"id": u["id"], "display_name": u["display_name"], "username": u["username"] or ""}
    if viewer is not None and viewer != u["id"]:
        out["places"] = len(visible_places(c, viewer, u["id"]))
        cities = c.execute(
            f"SELECT COUNT(DISTINCT p.city) FROM places p JOIN users o ON o.id = p.user_id "
            f"WHERE p.user_id = ? AND p.city != '' AND {VISIBLE}", (u["id"],)).fetchone()[0]
        out["cities"] = cities if out["places"] else 0
        out["shares"] = u["share_mode"]
    return out


def ensure_code(c, uid: int) -> str:
    """Your add-me link's code, made the first time it is needed."""
    r = c.execute("SELECT friend_code FROM users WHERE id = ?", (uid,)).fetchone()
    if r and r["friend_code"]:
        return r["friend_code"]
    return reset_code(c, uid)


def reset_code(c, uid: int) -> str:
    for _ in range(8):
        code = secrets.token_urlsafe(6).replace("-", "x").replace("_", "y")
        try:
            c.execute("UPDATE users SET friend_code = ? WHERE id = ?", (code, uid))
            return code
        except sqlite3.IntegrityError:
            continue
    raise RuntimeError("couldn't make a friend code")


def by_code(c, code: str) -> sqlite3.Row | None:
    if not re.fullmatch(r"[A-Za-z0-9]{4,20}", code or ""):
        return None
    return c.execute("SELECT * FROM users WHERE friend_code = ? AND suspended_at IS NULL", (code,)).fetchone()


def befriend(c, a: int, b: int) -> None:
    """Make two people friends straight away (one opened the other's link, or accepted a request)."""
    x, y = pair(a, b)
    now = db.now()
    c.execute(
        "INSERT INTO friendships (a, b, status, requested_by, created_at, accepted_at) VALUES (?,?,'accepted',?,?,?) "
        "ON CONFLICT(a, b) DO UPDATE SET status = 'accepted', accepted_at = COALESCE(accepted_at, excluded.accepted_at)",
        (x, y, a, now, now))


def request(c, me: int, other: int) -> str:
    """Ask to be friends; if they already asked you, you are now friends. Returns the new status."""
    st = status(c, me, other)
    if st in ("friends", "sent"):
        return st
    if st == "received":
        befriend(c, me, other)
        return "friends"
    open_ = c.execute("SELECT COUNT(*) FROM friendships WHERE requested_by = ? AND status = 'pending'",
                      (me,)).fetchone()[0]
    if open_ >= MAX_OUTGOING:
        raise ValueError("You have a lot of requests waiting. Give friends time to answer first.")
    x, y = pair(me, other)
    c.execute("INSERT INTO friendships (a, b, status, requested_by, created_at) VALUES (?,?,'pending',?,?)",
              (x, y, me, db.now()))
    return "sent"


def remove(c, me: int, other: int) -> None:
    x, y = pair(me, other)
    c.execute("DELETE FROM friendships WHERE a = ? AND b = ?", (x, y))


def overview(c, me: int) -> dict:
    rows = c.execute(
        "SELECT f.*, u.id AS uid FROM friendships f JOIN users u ON u.id = CASE WHEN f.a = ? THEN f.b ELSE f.a END "
        "WHERE f.a = ? OR f.b = ? ORDER BY COALESCE(f.accepted_at, f.created_at) DESC", (me, me, me)).fetchall()
    friends, incoming, outgoing = [], [], []
    for r in rows:
        u = c.execute("SELECT * FROM users WHERE id = ?", (r["uid"],)).fetchone()
        if r["status"] == "accepted":
            friends.append({**person(c, u, me), "since": r["accepted_at"]})
        elif r["requested_by"] == me:
            outgoing.append({**person(c, u), "at": r["created_at"]})
        else:
            incoming.append({**person(c, u), "at": r["created_at"]})
    mu = c.execute("SELECT share_mode, share_chosen FROM users WHERE id = ?", (me,)).fetchone()
    return {"code": ensure_code(c, me), "share_mode": mu["share_mode"], "share_chosen": bool(mu["share_chosen"]),
            "friends": friends, "incoming": incoming, "outgoing": outgoing}


# ------------------------------------------------------------------ the same place in two people's saves
def _dist_m(a_lat, a_lng, b_lat, b_lng) -> float:
    r = 6371000
    p1, p2 = math.radians(a_lat), math.radians(b_lat)
    dp, dl = p2 - p1, math.radians(b_lng - a_lng)
    h = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.asin(math.sqrt(h))


def same_place(p, q) -> bool:
    if p["provider_id"] and q["provider_id"] and p["provider"] == q["provider"]:
        return p["provider_id"] == q["provider_id"]
    if name_key(p["name"]) != name_key(q["name"]) or not name_key(p["name"]):
        return False
    if None in (p["lat"], p["lng"], q["lat"], q["lng"]):
        return (p["city"] or "") == (q["city"] or "") and bool(p["city"])
    return _dist_m(p["lat"], p["lng"], q["lat"], q["lng"]) <= MATCH_RADIUS_M


def friends_with(c, viewer: int, place: sqlite3.Row) -> list[dict]:
    """Friends who saved this same place (as far as they let you see), with whether they've been."""
    out, seen = [], set()
    for q in visible_places(c, viewer):
        if q["user_id"] in seen or q["user_id"] == place["user_id"] or not same_place(place, q):
            continue
        seen.add(q["user_id"])
        out.append({"id": q["user_id"], "display_name": q["owner_name"], "place_id": q["id"],
                    "visited": bool(q["visited"]), "liked": bool(q["liked"])})
    return out


class MineIndex:
    """The viewer's own saves, looked up by provider id and by name, so asking "did I save this too?"
    of a whole feed doesn't compare every friend's place with every one of mine."""

    def __init__(self, c, viewer: int):
        self.by_id: dict[tuple, list] = {}
        self.by_name: dict[str, list] = {}
        for q in c.execute("SELECT * FROM places WHERE user_id = ?", (viewer,)):
            if q["provider_id"]:
                self.by_id.setdefault((q["provider"], q["provider_id"]), []).append(q)
            self.by_name.setdefault(name_key(q["name"]), []).append(q)

    def has(self, p) -> bool:
        # same_place only says yes on a matching provider id or a matching name, so these are all the candidates
        near = self.by_id.get((p["provider"], p["provider_id"]), []) if p["provider_id"] else []
        near = near + self.by_name.get(name_key(p["name"]), [])
        return any(same_place(p, q) for q in near)


def mine_matching(c, viewer: int, place: sqlite3.Row) -> int | None:
    """The viewer's own save of this place, if they have one."""
    for q in c.execute("SELECT * FROM places WHERE user_id = ?", (viewer,)):
        if same_place(place, q):
            return q["id"]
    return None


# ------------------------------------------------------------------ the feed
def feed(c, viewer: int, limit: int = 60) -> list[dict]:
    """What friends saved and went to lately, grouped so a burst of saves reads as one line:
    "Asha saved 5 places in Goa" rather than five rows."""
    since = db.now() - FEED_DAYS * 86400
    events = []
    for r in visible_places(c, viewer, since=since):
        went = bool(r["visited"] and r["visited_at"] and r["visited_at"] >= since)
        if went:
            events.append(("visited", r["visited_at"], r))
        elif r["created_at"] >= since:  # a place they went to shows once, as the visit
            events.append(("saved", r["created_at"], r))
    events.sort(key=lambda e: -e[1])
    groups: list[dict] = []
    index: dict[tuple, dict] = {}
    mine = MineIndex(c, viewer)
    for kind, at, r in events:
        # one group per friend, kind, city and calendar day (UTC is fine for grouping)
        key = (r["user_id"], kind, r["city"] or "", int(at // 86400))
        g = index.get(key)
        if g is None:
            g = {"kind": kind, "at": at, "city": r["city"] or "", "country": r["country"] or "",
                 "friend": {"id": r["user_id"], "display_name": r["owner_name"]}, "places": [], "count": 0,
                 "yours_too": 0}
            index[key] = g
            groups.append(g)
        g["count"] += 1
        also = mine.has(r)
        g["yours_too"] += also  # of all the group's places, not only the six shown
        if len(g["places"]) < 6:
            d = public_place(r)
            d["also_mine"] = also
            g["places"].append(d)
    groups = groups[:limit]
    pics = db.photos(c, [p["id"] for g in groups for p in g["places"]], mine=False)
    for g in groups:
        for p in g["places"]:
            p["photo"] = pics.get(p["id"], "")
    return groups
