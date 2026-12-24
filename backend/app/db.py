"""SQLite storage. One connection per request/task; WAL so the background
extractor and API requests don't block each other."""
import json
import os
import re
import sqlite3
import time
from contextlib import contextmanager
from contextvars import ContextVar

DB_PATH = os.environ.get("SPOTLIST_DB", os.path.join(os.path.dirname(__file__), "..", "spotlist.db"))

SCHEMA = """
CREATE TABLE IF NOT EXISTS users (
  id INTEGER PRIMARY KEY,
  token TEXT UNIQUE NOT NULL,
  display_name TEXT NOT NULL,
  username TEXT UNIQUE,
  created_at REAL NOT NULL
);
CREATE TABLE IF NOT EXISTS sources (
  id INTEGER PRIMARY KEY,
  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  url TEXT NOT NULL,
  kind TEXT NOT NULL,
  status TEXT NOT NULL,            -- processing | done | failed
  title TEXT, caption TEXT, author TEXT, thumbnail_url TEXT,
  summary TEXT, error TEXT,
  created_at REAL NOT NULL, completed_at REAL
);
CREATE TABLE IF NOT EXISTS places (
  id INTEGER PRIMARY KEY,
  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  name TEXT NOT NULL,
  type TEXT NOT NULL DEFAULT 'other',
  lat REAL, lng REAL,
  address TEXT, city TEXT, country TEXT, country_code TEXT,
  provider TEXT, provider_id TEXT,
  rating REAL, rating_count INTEGER, price_level TEXT,
  website TEXT, phone TEXT, maps_url TEXT,
  opening_hours TEXT,              -- JSON list of strings
  summary TEXT,
  details TEXT,                    -- JSON: {recommended: [...], price_hint: ...}
  note TEXT,
  liked INTEGER NOT NULL DEFAULT 0,
  visited INTEGER NOT NULL DEFAULT 0,
  created_at REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS places_user ON places(user_id);
CREATE TABLE IF NOT EXISTS place_sources (
  place_id INTEGER NOT NULL REFERENCES places(id) ON DELETE CASCADE,
  source_id INTEGER NOT NULL REFERENCES sources(id) ON DELETE CASCADE,
  PRIMARY KEY (place_id, source_id)
);
CREATE TABLE IF NOT EXISTS collections (
  id INTEGER PRIMARY KEY,
  owner_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  title TEXT NOT NULL,
  emoji TEXT,
  is_public INTEGER NOT NULL DEFAULT 0,
  invite_code TEXT UNIQUE,
  created_at REAL NOT NULL
);
CREATE TABLE IF NOT EXISTS collection_members (
  collection_id INTEGER NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  role TEXT NOT NULL,              -- owner | editor
  joined_at REAL NOT NULL,
  PRIMARY KEY (collection_id, user_id)
);
CREATE TABLE IF NOT EXISTS collection_items (
  collection_id INTEGER NOT NULL REFERENCES collections(id) ON DELETE CASCADE,
  place_id INTEGER NOT NULL REFERENCES places(id) ON DELETE CASCADE,
  added_by INTEGER NOT NULL REFERENCES users(id),
  created_at REAL NOT NULL,
  PRIMARY KEY (collection_id, place_id)
);
CREATE TABLE IF NOT EXISTS plan_stops (   -- a list planned as a trip: which day each place is on (see plans.py)
  collection_id INTEGER NOT NULL,
  place_id INTEGER NOT NULL,
  day INTEGER NOT NULL,            -- 1 is the first day; a place with no row isn't on a day yet
  pos INTEGER NOT NULL,            -- the order within the day
  PRIMARY KEY (collection_id, place_id),
  FOREIGN KEY (collection_id, place_id) REFERENCES collection_items(collection_id, place_id) ON DELETE CASCADE
);
CREATE TABLE IF NOT EXISTS imports (   -- bringing in saves from Instagram, Google Maps, screenshots, pasted links
  id INTEGER PRIMARY KEY,
  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  kind TEXT NOT NULL,              -- instagram | google | mixed | links | screenshots
  status TEXT NOT NULL,            -- preview | running | paused | done | cancelled
  already INTEGER NOT NULL DEFAULT 0,  -- items skipped because they were saved before
  created_at REAL NOT NULL, started_at REAL, finished_at REAL
);
CREATE TABLE IF NOT EXISTS media (     -- uploaded screenshots; the token is the secret in their URL
  id INTEGER PRIMARY KEY,
  token TEXT UNIQUE NOT NULL,
  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  mime TEXT NOT NULL,
  data BLOB NOT NULL,
  created_at REAL NOT NULL
);
CREATE TABLE IF NOT EXISTS friendships ( -- one row per pair, a < b
  a INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  b INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  status TEXT NOT NULL,            -- pending | accepted
  requested_by INTEGER NOT NULL,
  created_at REAL NOT NULL,
  accepted_at REAL,
  PRIMARY KEY (a, b)
);
CREATE TABLE IF NOT EXISTS blocks (      -- user_id doesn't want anything to do with blocked_id (safety.py)
  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  blocked_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  created_at REAL NOT NULL,
  PRIMARY KEY (user_id, blocked_id)
);
CREATE TABLE IF NOT EXISTS reports (     -- something or someone reported, with a small copy of it as it was
  id INTEGER PRIMARY KEY,
  reporter_id INTEGER REFERENCES users(id) ON DELETE SET NULL,  -- NULL: from the web page, or their account is gone
  kind TEXT NOT NULL,                    -- person | place | list | vote | answer
  target_id INTEGER NOT NULL,            -- its id in the table of that kind; it may be gone by now
  person_id INTEGER REFERENCES users(id) ON DELETE SET NULL,    -- whose it is; NULL for an answer
  reason TEXT NOT NULL,
  note TEXT NOT NULL DEFAULT '',
  snapshot TEXT NOT NULL,                -- JSON
  created_at REAL NOT NULL,
  handled_at REAL, action TEXT, handled_by INTEGER
);
CREATE TABLE IF NOT EXISTS polls (
  id INTEGER PRIMARY KEY,
  code TEXT NOT NULL UNIQUE,
  owner_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  title TEXT NOT NULL,
  created_at REAL NOT NULL,
  closes_at REAL NOT NULL,
  closed_at REAL,
  winner INTEGER                    -- option index once closed
);
CREATE TABLE IF NOT EXISTS poll_options (  -- a copy of each place, so the public page needs no access to anyone's map
  poll_id INTEGER NOT NULL REFERENCES polls(id) ON DELETE CASCADE,
  idx INTEGER NOT NULL,
  place_id INTEGER,
  name TEXT NOT NULL,
  type TEXT NOT NULL DEFAULT 'other',
  city TEXT NOT NULL DEFAULT '',
  address TEXT NOT NULL DEFAULT '',
  lat REAL, lng REAL,
  rating REAL,
  maps_url TEXT NOT NULL DEFAULT '',
  PRIMARY KEY (poll_id, idx)
);
CREATE TABLE IF NOT EXISTS poll_votes (
  poll_id INTEGER NOT NULL REFERENCES polls(id) ON DELETE CASCADE,
  voter TEXT NOT NULL,              -- the browser's random token, or u<id> for a signed-in Spotlist user
  name TEXT NOT NULL,
  idx INTEGER NOT NULL,
  at REAL NOT NULL,
  PRIMARY KEY (poll_id, voter, idx)
);
CREATE INDEX IF NOT EXISTS polls_owner ON polls(owner_id, created_at);
CREATE TABLE IF NOT EXISTS sessions (   -- one per sign-in with a password; the account's first token is users.token
  token TEXT PRIMARY KEY,
  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  device TEXT NOT NULL DEFAULT '',
  created_at REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS sessions_user ON sessions(user_id);
CREATE TABLE IF NOT EXISTS share_keys (   -- lets a phone's share sheet save a link without opening the app
  key_hash TEXT PRIMARY KEY,              -- sha256 of the phone's key; the key itself is never kept
  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  token TEXT NOT NULL,                    -- the sign-in that set it up: the key stops working when that does
  created_at REAL NOT NULL
);
CREATE TABLE IF NOT EXISTS auth_codes (   -- emailed one-time codes (identity.py); only a keyed hash is kept
  email TEXT NOT NULL,
  purpose TEXT NOT NULL,                  -- verify | reset
  code_hash TEXT NOT NULL,
  expires_at REAL NOT NULL,
  tries INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (email, purpose)
);
CREATE TABLE IF NOT EXISTS rate_events (  -- abuse limits; key is a keyed hash, never a raw address. Kept a day.
  kind TEXT NOT NULL,
  key TEXT NOT NULL,
  at REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS rate_events_key ON rate_events(kind, key, at);
CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS chat_log (   -- one row per question asked, for the daily limit
  id INTEGER PRIMARY KEY,
  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  created_at REAL NOT NULL
);
CREATE TABLE IF NOT EXISTS chats (      -- Ask Spotlist conversations, kept until the person deletes them
  id INTEGER PRIMARY KEY,
  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  title TEXT NOT NULL,
  pinned INTEGER NOT NULL DEFAULT 0,
  created_at REAL NOT NULL,
  updated_at REAL NOT NULL
);
CREATE TABLE IF NOT EXISTS chat_messages (
  id INTEGER PRIMARY KEY,
  chat_id INTEGER NOT NULL REFERENCES chats(id) ON DELETE CASCADE,
  role TEXT NOT NULL,                     -- user | assistant
  text TEXT NOT NULL,
  place_ids TEXT,                         -- JSON: saved places the answer pointed to
  followups TEXT,                         -- JSON: suggested next questions
  voice INTEGER NOT NULL DEFAULT 0,       -- the question was spoken
  stopped INTEGER NOT NULL DEFAULT 0,     -- the answer was stopped halfway
  created_at REAL NOT NULL
);
CREATE TABLE IF NOT EXISTS chat_files (  -- photos and PDFs attached to questions; the bytes live in media
  id INTEGER PRIMARY KEY,
  user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  chat_id INTEGER REFERENCES chats(id) ON DELETE CASCADE,
  message_id INTEGER REFERENCES chat_messages(id) ON DELETE CASCADE,
  token TEXT NOT NULL,
  kind TEXT NOT NULL,                     -- image | pdf
  name TEXT NOT NULL,
  size INTEGER NOT NULL,
  pages INTEGER,
  width INTEGER,
  height INTEGER,
  created_at REAL NOT NULL
);
"""


def connect() -> sqlite3.Connection:
    conn = sqlite3.connect(DB_PATH, timeout=10)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA foreign_keys = ON")
    conn.execute("PRAGMA journal_mode = WAL")
    conn.execute("PRAGMA secure_delete = ON")  # what someone deletes is overwritten, so it isn't in tomorrow's backup
    return conn


@contextmanager
def session():
    conn = connect()
    try:
        yield conn
        conn.commit()
    finally:
        conn.close()


# Columns added after the first release; added in place to existing databases.
_ADDED_COLUMNS = [
    ("sources", "stage", "TEXT"),          # caption | comments | web: what the reader is doing now
    ("sources", "checked", "TEXT"),        # JSON list of finished steps, e.g. [{"step": "comments", "count": 40}]
    ("place_sources", "evidence", "TEXT"), # JSON: where this place's details came from (see locate.Evidence)
    ("sources", "dug_at", "REAL"),         # when a paid lookup (comments/web) ran for it: the daily limits count these
    ("sources", "list_id", "INTEGER"),     # the list this post was filed into automatically, if any
    ("collections", "auto", "INTEGER NOT NULL DEFAULT 0"),  # 1 = Spotlist made it when sorting a save
    ("users", "auto_lists", "INTEGER NOT NULL DEFAULT 1"),  # sort new saves into lists automatically
    ("sources", "import_id", "INTEGER"),   # set for items brought in by an import
    ("sources", "list_hint", "TEXT"),      # the collection / list the item was in where it came from
    ("sources", "hint", "TEXT"),           # JSON: what the export said (name, lat, lng, address, note), or {dig: true}
    ("sources", "queued_at", "REAL"),      # when an import item was queued (the daily import allowance counts these)
    ("users", "share_mode", "TEXT NOT NULL DEFAULT 'all'"),  # what friends see: all | lists | none
    ("users", "share_chosen", "INTEGER NOT NULL DEFAULT 0"), # 1 once the person picked share_mode themselves
    ("users", "friend_code", "TEXT"),      # the code in their add-me link /f/<code>
    ("collections", "friends_visible", "INTEGER NOT NULL DEFAULT 1"),  # with share_mode 'lists': friends see it
    ("places", "visited_at", "REAL"),      # when it was marked been-there (the friends feed shows these)
    ("places", "verdict", "TEXT"),         # loved | fine | meh, once rated (see ratings.py)
    ("places", "rank", "REAL"),            # order among places with the same verdict: higher is better
    ("users", "password_hash", "TEXT"),    # scrypt, once they set a password (see account.py)
    ("users", "email", "TEXT"),            # lower case; signs in with the password, and gets codes
    ("users", "email_verified", "INTEGER NOT NULL DEFAULT 0"),  # 1 once a code or Google proved the inbox
    ("users", "google_sub", "TEXT"),       # Google's account number, once they continue with Google
    ("sources", "pasted", "TEXT"),         # what the person pasted or shared, so a reading can start again
    ("sources", "missed", "TEXT"),         # JSON list: places the post names that we couldn't find on the map
    ("sources", "started_at", "REAL"),     # when the current reading began
    ("sources", "resumed", "INTEGER NOT NULL DEFAULT 0"),  # 1 once a restart picked it up again: never twice
    ("sources", "retry_at", "REAL"),       # failed for a reason that passes: when to try again (see reader.py)
    ("sources", "retry_since", "REAL"),    # when that first happened
    ("sources", "alias", "TEXT"),          # the short share link it came in as, when that led to another address
    ("places", "unsure", "INTEGER NOT NULL DEFAULT 0"),      # the pin is our best guess and wants a look
    ("chat_files", "bad", "INTEGER NOT NULL DEFAULT 0"),     # couldn't be read: never sent along again
    ("collections", "tone", "INTEGER"),    # which of the eight list colours it wears (see next_tone)
    ("users", "terms_version", "TEXT"),    # the version of the terms they agreed to (safety.TERMS_VERSION)
    ("users", "terms_at", "REAL"),         # and when
    ("users", "suspended_at", "REAL"),     # set when a report ended in a suspension: nothing works until it is lifted
    ("collections", "plan_days", "INTEGER"),   # set once the list is planned as a trip: how many days (see plans.py)
    ("collections", "plan_start", "TEXT"),     # its first day, YYYY-MM-DD, if they have picked one
    ("collections", "plan_rev", "INTEGER NOT NULL DEFAULT 0"),  # goes up with every change to the plan
    ("places", "provider_checked_at", "REAL"),  # when a Google place's pin was last renewed (kept 30 days at most)
]

_INDEXES = [
    "CREATE INDEX IF NOT EXISTS sources_import ON sources(import_id, status)",
    "CREATE INDEX IF NOT EXISTS sources_status ON sources(status)",
    "CREATE INDEX IF NOT EXISTS sources_user ON sources(user_id, created_at)",
    "CREATE UNIQUE INDEX IF NOT EXISTS users_friend_code ON users(friend_code) WHERE friend_code IS NOT NULL",
    "CREATE INDEX IF NOT EXISTS friendships_b ON friendships(b, status)",
    "CREATE UNIQUE INDEX IF NOT EXISTS users_email ON users(email) WHERE email IS NOT NULL",
    "CREATE UNIQUE INDEX IF NOT EXISTS users_google ON users(google_sub) WHERE google_sub IS NOT NULL",
    "CREATE INDEX IF NOT EXISTS chats_user ON chats(user_id, updated_at)",
    "CREATE INDEX IF NOT EXISTS chat_messages_chat ON chat_messages(chat_id, id)",
    "CREATE INDEX IF NOT EXISTS chat_files_user ON chat_files(user_id, created_at)",
    "CREATE INDEX IF NOT EXISTS chat_files_message ON chat_files(message_id)",
    "CREATE INDEX IF NOT EXISTS place_sources_source ON place_sources(source_id)",
    "CREATE INDEX IF NOT EXISTS collection_items_place ON collection_items(place_id)",
    "CREATE INDEX IF NOT EXISTS sources_retry ON sources(retry_at) WHERE retry_at IS NOT NULL",
    "CREATE INDEX IF NOT EXISTS media_user ON media(user_id)",
    "CREATE INDEX IF NOT EXISTS rate_events_at ON rate_events(at)",
    "CREATE INDEX IF NOT EXISTS blocks_other ON blocks(blocked_id)",
    "CREATE INDEX IF NOT EXISTS reports_open ON reports(handled_at, created_at)",
    "CREATE INDEX IF NOT EXISTS reports_person ON reports(person_id)",
]


def init() -> None:
    os.makedirs(os.path.dirname(os.path.abspath(DB_PATH)), exist_ok=True)  # e.g. a fresh /data volume
    with session() as c:
        c.executescript(SCHEMA)
        for table, col, typ in _ADDED_COLUMNS:
            have = {r["name"] for r in c.execute(f"PRAGMA table_info({table})")}
            if col not in have:
                c.execute(f"ALTER TABLE {table} ADD COLUMN {col} {typ}")
        for sql in _INDEXES:
            c.execute(sql)
        for r in c.execute("SELECT id, owner_id FROM collections WHERE tone IS NULL ORDER BY id").fetchall():
            c.execute("UPDATE collections SET tone = ? WHERE id = ?", (next_tone(c, r["owner_id"]), r["id"]))
        # Google's terms don't let us keep a place's rating, hours, phone or website: the app fetches them live.
        c.execute("UPDATE places SET rating = NULL, rating_count = NULL, price_level = '', website = '', phone = '', "
                  "opening_hours = '[]' WHERE provider = 'google' AND (rating IS NOT NULL OR rating_count IS NOT NULL OR "
                  "COALESCE(price_level, '') != '' OR COALESCE(website, '') != '' OR COALESCE(phone, '') != '' OR "
                  "COALESCE(opening_hours, '') NOT IN ('', '[]'))")


def next_tone(c, owner_id: int) -> int:
    """The colour for somebody's next list: the one they use least, so their lists look different from each other.
    It is kept with the list, so renaming it or deleting another never repaints it."""
    used = [r[0] for r in c.execute("SELECT tone FROM collections WHERE owner_id = ? AND tone IS NOT NULL", (owner_id,))]
    return min((0, 3, 6, 1, 4, 7, 2, 5), key=used.count)  # in an order where neighbours look nothing alike


def now() -> float:
    return time.time()


# ------------------------------------------------------------------ pictures we keep
# Where this server was reached for the current request ("https://spotlist.example"), so picture addresses are whole.
# They are stored as /m/<token>.jpg: the server's own address can change.
media_base: ContextVar[str] = ContextVar("media_base", default="")
_OURS = re.compile(r"/m/([A-Za-z0-9_-]{20,})\.jpg$")


def media_token(url: str | None) -> str | None:
    m = _OURS.search(url or "")
    return m.group(1) if m else None


def media_url(url: str | None) -> str:
    """A picture's address as the app needs it. Pictures elsewhere on the web are left alone."""
    t = media_token(url)
    return f"{media_base.get()}/m/{t}.jpg" if t and (media_base.get() or not url.startswith("http")) else url or ""


def drop_sources(c: sqlite3.Connection, where: str, args: tuple) -> int:
    """Delete links together with the pictures kept for them (the screenshot itself, or our copy of the cover)."""
    rows = c.execute(f"SELECT id, user_id, url, thumbnail_url FROM sources WHERE {where}", args).fetchall()
    for r in rows:
        shot = r["url"].removeprefix("screenshot:") if r["url"].startswith("screenshot:") else None
        for t in {media_token(r["thumbnail_url"]), shot} - {None}:
            c.execute("DELETE FROM media WHERE token = ? AND user_id = ?", (t, r["user_id"]))
        c.execute("DELETE FROM sources WHERE id = ?", (r["id"],))
    return len(rows)


# A post about more places than this isn't a picture of any one of them.
PHOTO_MAX_PLACES = 2
# Picture addresses that stop working after a few days or weeks.
_FLEETING = ("cdninstagram.com", "fbcdn.net", "tiktokcdn", "ibyteimg.com")


def photos(c: sqlite3.Connection, place_ids: list[int], *, mine: bool = True) -> dict[int, str]:
    """A picture for each place: the cover of the newest post its owner saved it from, when that post is about one
    or two places. mine=False (someone else is looking) leaves out screenshots, which can show anything."""
    out: dict[int, str] = {}
    for i in range(0, len(place_ids), 800):
        ids = place_ids[i:i + 800]
        for r in c.execute(
            "SELECT ps.place_id, s.thumbnail_url FROM place_sources ps JOIN sources s ON s.id = ps.source_id"
            " JOIN places p ON p.id = ps.place_id"
            f" WHERE ps.place_id IN ({','.join('?' * len(ids))}) AND s.user_id = p.user_id"
            " AND COALESCE(s.thumbnail_url, '') != ''" + ("" if mine else " AND s.kind != 'screenshot'")
            + " AND (SELECT COUNT(*) FROM place_sources x JOIN places q ON q.id = x.place_id"
              "      WHERE x.source_id = s.id AND q.user_id = s.user_id) <= ? ORDER BY s.created_at, s.id",
            (*ids, PHOTO_MAX_PLACES)):
            if not any(h in r["thumbnail_url"] for h in _FLEETING):
                out[r["place_id"]] = media_url(r["thumbnail_url"])
    return out


def own_places(c: sqlite3.Connection, rows) -> list[dict]:
    """The person's own places as the app gets them, each with its picture."""
    out = [place_row(r) for r in rows]
    pics = photos(c, [d["id"] for d in out])
    for d in out:
        d["photo"] = pics.get(d["id"], "")
    return out


def own_place(c: sqlite3.Connection, r: sqlite3.Row) -> dict:
    return own_places(c, [r])[0]


def place_row(r: sqlite3.Row) -> dict:
    """One place without its picture (own_places adds that)."""
    d = dict(r)
    d["photo"] = ""
    d["unsure"] = bool(d.get("unsure"))
    d["liked"] = bool(d["liked"])
    d["visited"] = bool(d["visited"])
    d["opening_hours"] = json.loads(d["opening_hours"]) if d.get("opening_hours") else []
    d["details"] = json.loads(d["details"]) if d.get("details") else {}
    d.pop("user_id", None)
    return d
