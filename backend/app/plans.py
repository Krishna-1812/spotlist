"""A list as a trip: its places spread over days, in the order you'd visit them. Everyone in the list sees and changes
the same plan. The app works out the days and the order (app/lib/plan.dart); the server keeps them.

The stops live in their own table, so taking a place out of a list, or deleting it, takes its stop along by itself."""
import datetime as dt
import sqlite3

from . import db

MAX_DAYS = 30


class Changed(Exception):
    """Somebody else changed the plan since this copy of it was read."""


def save(c, cid: int, days: int, start: dt.date | None, stops: list[tuple[int, int]], rev: int | None,
         unseen: set[int] = frozenset()) -> None:
    """Replace the plan with stops, (place, day) pairs in visiting order. Places that have left the list meanwhile are
    skipped. unseen: places this person isn't shown (someone they blocked added them); those keep their day."""
    if not c.execute("UPDATE collections SET plan_days = ?, plan_start = ?, plan_rev = plan_rev + 1 WHERE id = ? "
                     "AND plan_rev = COALESCE(?, plan_rev)", (days, start and start.isoformat(), cid, rev)).rowcount:
        raise Changed
    kept = [(r["place_id"], min(r["day"], days)) for r in c.execute(
        "SELECT place_id, day FROM plan_stops WHERE collection_id = ? ORDER BY day, pos", (cid,)) if r["place_id"] in unseen]
    here = {r[0] for r in c.execute("SELECT place_id FROM collection_items WHERE collection_id = ?", (cid,))}
    c.execute("DELETE FROM plan_stops WHERE collection_id = ?", (cid,))
    c.executemany("INSERT OR IGNORE INTO plan_stops (collection_id, place_id, day, pos) VALUES (?,?,?,?)",
                  [(cid, pid, day, i) for i, (pid, day) in enumerate([*stops, *kept]) if pid in here])


def clear(c, cid: int) -> None:
    c.execute("DELETE FROM plan_stops WHERE collection_id = ?", (cid,))
    c.execute("UPDATE collections SET plan_days = NULL, plan_start = NULL, plan_rev = plan_rev + 1 WHERE id = ?", (cid,))


def hand_over(c, cid: int, old: int, new: int) -> None:
    """The place took a new number (its owner left Spotlist and the list keeps a copy): so does its stop."""
    c.execute("INSERT OR IGNORE INTO plan_stops (collection_id, place_id, day, pos) "
              "SELECT collection_id, ?, day, pos FROM plan_stops WHERE collection_id = ? AND place_id = ?", (new, cid, old))


def stops(c, cid: int) -> dict[int, sqlite3.Row]:
    return {r["place_id"]: r for r in c.execute("SELECT place_id, day, pos FROM plan_stops WHERE collection_id = ?", (cid,))}


def day_name(start: str | None, day: int) -> str:
    """ "Day 2 · Sun 13 Jan", or just "Day 2" for a trip without dates."""
    if not start:
        return f"Day {day}"
    d = dt.date.fromisoformat(start) + dt.timedelta(days=day - 1)
    return f"Day {day} · {d:%a} {d.day} {d:%b}"
