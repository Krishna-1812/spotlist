"""Deleting what the privacy page says we don't keep. Runs every hour (see reader.py)."""
import logging

from . import db, places

log = logging.getLogger("spotlist")
DAY = 86400.0


def tidy() -> dict:
    """Drop what has served its purpose. Returns how many of each went."""
    cut = db.now() - DAY
    with db.session() as c:
        gone = {
            # counts for the daily limits, with their scrambled addresses
            "rate_events": c.execute("DELETE FROM rate_events WHERE at < ?", (cut,)).rowcount,
            "chat_log": c.execute("DELETE FROM chat_log WHERE created_at < ?", (cut,)).rowcount,
            "auth_codes": c.execute("DELETE FROM auth_codes WHERE expires_at < ?", (cut,)).rowcount,
            # photos and PDFs picked for a question that was never sent
            "chat_files": c.execute("DELETE FROM chat_files WHERE message_id IS NULL AND created_at < ?", (cut,)).rowcount,
        }
        # pictures nothing points to any more: their link, chat or import was deleted
        gone["media"] = c.execute(
            "DELETE FROM media WHERE created_at < ? AND NOT EXISTS (SELECT 1 FROM chat_files f WHERE f.token = media.token) "
            "AND NOT EXISTS (SELECT 1 FROM sources s WHERE s.user_id = media.user_id AND "
            "(s.url = 'screenshot:' || media.token OR instr(COALESCE(s.thumbnail_url, ''), '/m/' || media.token) > 0))",
            (cut,)).rowcount
    if any(gone.values()):
        log.info("tidied up: %s", ", ".join(f"{n} {k}" for k, n in gone.items() if n))
    return gone


def name_kinds() -> int:
    """Places saved before we knew that a fort is an attraction and a market is shopping. Runs when the server starts."""
    with db.session() as c:
        rows = c.execute("SELECT id, name FROM places WHERE type = 'other'").fetchall()
        better = [(k, r["id"]) for r in rows if (k := places.kind_of("", r["name"])) != "other"]
        c.executemany("UPDATE places SET type = ? WHERE id = ?", better)
    if better:
        log.info("gave %d place(s) a kind from their name", len(better))
    return len(better)
