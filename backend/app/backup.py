"""Daily copies of the database, kept next to it in backups/.

SQLite's backup API copies a consistent snapshot while the app keeps writing. Each copy is checked with
PRAGMA quick_check before it counts, and the newest KEEP copies are kept. These protect against a bad write or a
mistaken delete, and none is kept longer than MAX_AGE, because the privacy page promises that what someone deletes is
gone from them within a week. They live on the same disk, so the host's own volume backups are still needed for losing the disk.
"""
import glob
import logging
import os
import shutil
import sqlite3
import threading
import time

from . import db

log = logging.getLogger("spotlist.backup")

KEEP = int(os.environ.get("SPOTLIST_BACKUPS_KEEP", "7"))
EVERY = float(os.environ.get("SPOTLIST_BACKUP_EVERY_H", "24")) * 3600
MAX_AGE = 7 * 86400.0 - 3 * 3600  # a copy goes when it gets this old: checked hourly, so always within the week
FIRST_DELAY = 300.0  # let the app finish starting before the first copy

_started = False
_lock = threading.Lock()


def folder() -> str:
    return os.path.join(os.path.dirname(os.path.abspath(db.DB_PATH)), "backups")


def copies() -> list[str]:
    """Finished copies, oldest first. A copy still being written ends in .part and isn't listed."""
    return sorted(glob.glob(os.path.join(folder(), "spotlist-*.db")))


def last_age_hours() -> float | None:
    have = copies()
    return round((time.time() - os.path.getmtime(have[-1])) / 3600, 1) if have else None


def prune() -> int:
    """Remove copies beyond the newest KEEP, and any older than MAX_AGE, however many there are."""
    have = copies()
    old = set(have[:-KEEP]) | {p for p in have if time.time() - os.path.getmtime(p) > MAX_AGE}
    old |= {p for p in glob.glob(os.path.join(folder(), "*.part")) if time.time() - os.path.getmtime(p) > 3600}
    for p in old:
        try:
            os.remove(p)
        except FileNotFoundError:
            pass
    return len(old)


def make_copy() -> str | None:
    """Write one checked copy and prune old ones. Returns its path, or None if it was skipped or failed."""
    with _lock:
        os.makedirs(folder(), exist_ok=True)
        size = os.path.getsize(db.DB_PATH) if os.path.exists(db.DB_PATH) else 0
        free = shutil.disk_usage(folder()).free
        if free < size * 2 + 50_000_000:
            log.error("backup skipped: %d MB free, database is %d MB", free // 1_000_000, size // 1_000_000)
            return None
        name = time.strftime("spotlist-%Y%m%d-%H%M%S.db", time.gmtime())
        final = os.path.join(folder(), name)
        part = final + ".part"
        try:
            src = db.connect()
            dst = sqlite3.connect(part)
            try:
                src.backup(dst, pages=1024, sleep=0.01)  # in steps, so requests aren't held up
                ok = dst.execute("PRAGMA quick_check").fetchone()[0] == "ok"
            finally:
                dst.close()
                src.close()
            if not ok:
                raise RuntimeError("the copy failed its integrity check")
            os.replace(part, final)
        except Exception:
            log.exception("backup failed")
            if os.path.exists(part):
                os.remove(part)
            return None
        prune()
        log.info("backup written: %s (%d MB)", name, os.path.getsize(final) // 1_000_000)
        return final


def _loop() -> None:
    time.sleep(FIRST_DELAY)
    while True:
        age = last_age_hours()
        if age is None or age * 3600 >= EVERY - 60:
            make_copy()
        prune()  # also when no new copy could be made
        time.sleep(min(EVERY, 3600.0))  # check hourly, copy once a day


def start() -> None:
    global _started
    if _started or os.environ.get("SPOTLIST_BACKUPS", "on") == "off":
        return
    _started = True
    threading.Thread(target=_loop, name="backup", daemon=True).start()
