"""Reading shared links in the background, on threads of their own.

Reading takes from a few seconds to a couple of minutes (a slow page, a map search, a deep search). On the web
server's own threads a burst of shares would leave none to answer the app, so links wait here instead: READERS at a
time, at most PER_PERSON of them for one person, so someone sharing thirty links doesn't hold up everyone else.

The same module keeps links alive when something goes wrong:
  resume()        a restart cut the reading short: start it again, once
  retry_waiting() reading or the map search was down: try again every few minutes for up to a week
"""
import logging
import os
import threading
import time
from collections import Counter, deque

from . import db, extract, upkeep

log = logging.getLogger("spotlist")

READERS = int(os.environ.get("SPOTLIST_READERS", "6"))              # 0 = read in the caller's thread (tests)
PER_PERSON = int(os.environ.get("SPOTLIST_READS_AT_ONCE", "2"))
DEAD_AFTER = 600.0            # a link "being read" this long that nobody is reading was cut off
RESUME_WITHIN = 86400.0       # after a restart, only links shared this recently are picked up again
RETRY_EVERY = 180.0           # how often waiting links are looked at
RETRY_FIRST = 300.0           # the soonest one link is tried again...
RETRY_SLOWEST = 6 * 3600.0    # ...and the longest it waits between tries
RETRY_FOR = 7 * 86400.0       # then we give up

INTERRUPTED = "We were cut off while reading this link. Share it again and we'll have another go."
GAVE_UP = "We kept trying for a week but couldn't read this link. Share it again to have another go."

_cond = threading.Condition()
_waiting: deque = deque()     # (user id, source id, function)
_running: Counter = Counter() # user id -> links being read now
_busy: set[int] = set()       # source ids waiting or being read in this process
_threads = 0
_started = False


def busy(source_id: int) -> bool:
    """Is this link waiting for its turn or being read right now?"""
    with _cond:
        return source_id in _busy


def _next():
    for i, (uid, _sid, _fn) in enumerate(_waiting):
        if _running[uid] < PER_PERSON:
            job = _waiting[i]
            del _waiting[i]
            return job
    return None


def _work() -> None:
    while True:
        with _cond:
            while (job := _next()) is None:
                _cond.wait()
            uid, sid, fn = job
            _running[uid] += 1
        try:
            fn()
        except Exception:  # noqa: BLE001 - a reader must never die
            log.exception("reading source %s failed", sid)
        finally:
            with _cond:
                _running[uid] -= 1
                if not _running[uid]:
                    del _running[uid]
                _busy.discard(sid)
                _cond.notify_all()


def submit(user_id: int, source_id: int, fn) -> None:
    """Read a link as soon as there's room. fn is called once, on a reader thread."""
    global _threads
    if READERS <= 0:
        fn()
        return
    with _cond:
        if source_id in _busy:
            return
        _busy.add(source_id)
        _waiting.append((user_id, source_id, fn))
        if _threads < READERS:
            _threads += 1
            threading.Thread(target=_work, name=f"reader-{_threads}", daemon=True).start()
        _cond.notify()


# ------------------------------------------------------------------ after a restart
def resume(process) -> int:
    """Links a restart caught halfway are read again, once: one that takes the server down must not do it in a loop.
    Older ones, and any that were already resumed, are marked failed with a way forward. Returns how many resumed."""
    now = db.now()
    with db.session() as c:
        rows = c.execute("SELECT id, user_id, resumed, COALESCE(started_at, created_at) AS since FROM sources "
                         "WHERE import_id IS NULL AND status = 'processing' ORDER BY id").fetchall()
        rows = [r for r in rows if not busy(r["id"])]
        again = [r for r in rows if not r["resumed"] and r["since"] > now - RESUME_WITHIN]
        for r in rows:
            if r in again:
                c.execute("UPDATE sources SET resumed = 1, started_at = ?, stage = NULL WHERE id = ?", (now, r["id"]))
            else:
                c.execute("UPDATE sources SET status = 'failed', stage = NULL, error = ?, completed_at = ? WHERE id = ?",
                          (INTERRUPTED, now, r["id"]))
    for r in again:
        submit(r["user_id"], r["id"], lambda sid=r["id"]: process(sid))
    if again:
        log.info("reading %d link(s) again after a restart", len(again))
    return len(again)


# ------------------------------------------------------------------ links kept for later
def next_try(since: float, now: float) -> float | None:
    """When to try again a link that first failed at `since`: soon at first, then less and less often. None after a
    week."""
    waited = now - since
    if waited >= RETRY_FOR:
        return None
    return now + min(RETRY_SLOWEST, max(RETRY_FIRST, waited / 2))


def retry_waiting(process) -> int:
    """Try the links kept for later, oldest first. Stops at the first sign that reading is still down, as every
    other one would fail the same way. Returns how many were tried."""
    tried = 0
    while True:
        with db.session() as c:
            r = c.execute("SELECT id, user_id, import_id, hint FROM sources WHERE status = 'failed' "
                          "AND retry_at IS NOT NULL AND retry_at <= ? ORDER BY created_at, id LIMIT 1",
                          (db.now(),)).fetchone()
            if not r:
                return tried
            # not picked twice, even if the reading below never reports back
            c.execute("UPDATE sources SET retry_at = ? WHERE id = ?", (db.now() + RETRY_FIRST, r["id"]))
        with _cond:
            if r["id"] in _busy:
                continue
            _busy.add(r["id"])
        tried += 1
        try:
            outcome = process(r["id"], dig=r["import_id"] is None or '"dig": true' in (r["hint"] or ""))
        finally:
            with _cond:
                _busy.discard(r["id"])
        if outcome == "outage":
            return tried


def _loop(process) -> None:
    tidied = 0.0
    while True:
        try:
            if retry_waiting(process) == 0 and extract.ai_problem():
                extract.check_again()  # nothing is waiting to show us that it works again
            if time.monotonic() - tidied > 3600 or not tidied:
                upkeep.tidy()
                tidied = time.monotonic()
        except Exception:  # noqa: BLE001 - this thread must never die
            log.exception("looking after waiting links failed")
        time.sleep(RETRY_EVERY)


def start(process) -> None:
    global _started
    if _started or os.environ.get("SPOTLIST_IMPORT_WORKER", "1") == "0":
        return
    _started = True
    upkeep.name_kinds()
    resume(process)
    threading.Thread(target=_loop, args=(process,), name="retry", daemon=True).start()
