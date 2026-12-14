"""When a post doesn't name its place, find it the way a person would: read the comments, then search the web.

Comments: Instagram shows them only to signed-in users, so we read them through Apify's Instagram comment
reader (needs APIFY_TOKEN; billed per comment). The creator's own comments and replies come first: that is
where "Comment 'loc'" creators usually post the address.

Web: Claude looks at the cover image for signage and searches the web for the creator's other mentions of the
place. Used last, and only for posts that clearly feature one unnamed place.
"""
import base64
import os
import re
import time
from dataclasses import asdict, dataclass
from typing import Literal

import httpx
from pydantic import BaseModel

from . import extract

APIFY_ACTOR = "apify~instagram-comment-scraper"
# Top-level comments to read, top comments first (isNewestComments off): the most-discussed comments, which is where
# "Comment 'loc'" creators answer, so a few go a long way: 15 gave 66 rows (14 creator replies) for about $0.07.
# Newest first never reaches them on a busy post: a reel with 644 comments had none of the creator's replies in the
# newest 80, because the creator answered in the first two days. (The reader's default order changed on 2026-12-11.)
COMMENT_LIMIT = int(os.environ.get("SPOTLIST_COMMENT_LIMIT", "15"))
COMMENT_WAIT_S = int(os.environ.get("SPOTLIST_COMMENT_WAIT", "90"))
MAX_COMMENTS_FOR_CLAUDE = 120
WEB_SEARCHES = int(os.environ.get("SPOTLIST_WEB_SEARCHES", "5"))


class LocateError(Exception):
    """A step that couldn't run; the message is shown to the user."""


# ------------------------------------------------------------------ evidence
@dataclass
class Evidence:
    """Where a saved place's details came from. Stored with the place-to-post link."""
    via: str                 # caption | pasted | comment | web | maps
    author: str = ""         # who wrote the comment
    quote: str = ""          # the comment, word for word
    url: str = ""            # web page that tied the post to the place
    is_creator: bool = False # the comment is the post creator's own
    approximate: bool = False  # pinned from the given address because the place itself isn't on the map
    pinned_at: str = ""      # what the approximate pin sits at, e.g. "NIFT, HSR Layout"
    note: str = ""           # short plain-words explanation (web finds)

    def to_json(self) -> str:
        return extract.dumps({k: v for k, v in asdict(self).items() if v not in ("", False)})


# ------------------------------------------------------------------ comments
@dataclass
class Comment:
    n: int
    author: str
    text: str
    likes: int
    is_creator: bool
    is_reply: bool


def comments_available() -> bool:
    return bool(os.environ.get("APIFY_TOKEN", "").strip())


def canonical_instagram_url(url: str) -> str:
    """https://www.instagram.com/user/reel/ABC/?igsh=... -> https://www.instagram.com/reel/ABC/"""
    return extract.normalize_url(url) if extract.classify(url) == "instagram" else url


_LEADING_MENTIONS = re.compile(r"^(?:@[A-Za-z0-9_.]+[\s,:;\-\u2013\u2014]*)+")


def clean_text(text: str) -> str:
    """'@asha - Balaji Chole Kulche, HSR Layout' -> 'Balaji Chole Kulche, HSR Layout' (reply mentions are noise)."""
    stripped = _LEADING_MENTIONS.sub("", text).strip()
    return stripped or text.strip()


def order_comments(items: list[dict], creator: str) -> list[Comment]:
    """Flatten comments and replies (nested under `replies`, or flat rows with `parentCommentUrl`); the creator's
    own first, then most liked. The same reply pasted to many people is kept once. Numbered from 1."""
    flat, seen_ids, seen_text = [], set(), set()

    def add(it: dict, reply: bool) -> None:
        raw = (it.get("text") or "").strip()
        author = it.get("ownerUsername") or ""
        text = clean_text(raw)
        key_id = it.get("id") or (author, raw)
        key_text = (author.lower(), text.lower())
        if not raw or key_id in seen_ids or key_text in seen_text:
            return
        seen_ids.add(key_id)
        seen_text.add(key_text)
        flat.append((author, text, int(it.get("likesCount") or 0), reply))

    for it in items:
        if not isinstance(it, dict) or it.get("error"):
            continue
        add(it, bool(it.get("parentCommentUrl")))
        for rep in it.get("replies") or []:
            add(rep, True)
    me = creator.lower().lstrip("@")
    # stable sort: creator first, then likes; ties keep Apify's order
    flat.sort(key=lambda c: (c[0].lower() != me, -c[2]))
    return [Comment(i + 1, a, t, likes, bool(me) and a.lower() == me, reply)
            for i, (a, t, likes, reply) in enumerate(flat)]


def _apify(http: httpx.Client, method: str, path: str, token: str, **kw) -> httpx.Response:
    try:
        r = http.request(method, f"https://api.apify.com/v2/{path}", headers={"Authorization": f"Bearer {token}"},
                         timeout=60, **kw)
    except httpx.TimeoutException:
        raise LocateError("Reading the comments took too long.")
    except httpx.HTTPError:
        raise LocateError("Couldn't reach the comment reader.")
    if r.status_code in (401, 403):
        raise LocateError("The comment reader's key isn't valid.")
    if r.status_code == 402:
        raise LocateError("The comment reader is out of credit.")
    if r.status_code >= 400:
        raise LocateError(f"The comment reader returned an error ({r.status_code}).")
    return r


def fetch_instagram_comments(url: str, creator: str, http: httpx.Client, limit: int = COMMENT_LIMIT,
                             wait_s: int = COMMENT_WAIT_S, poll_s: float = 3.0) -> list[Comment]:
    """Start an Apify run, wait up to wait_s, then read what it collected (a slow run is stopped and its
    partial results used: the most-replied comments come first, so those are the ones that matter)."""
    token = os.environ.get("APIFY_TOKEN", "").strip()
    if not token:
        raise LocateError("Reading comments isn't set up on this server.")
    body = {"directUrls": [canonical_instagram_url(url)], "resultsLimit": limit, "includeNestedComments": True,
            "isNewestComments": False}
    try:
        run = _apify(http, "POST", f"acts/{APIFY_ACTOR}/runs", token, params={"timeout": wait_s + 60}, json=body).json()["data"]
        run_id, dataset = run["id"], run["defaultDatasetId"]
    except (ValueError, KeyError, TypeError):
        raise LocateError("The comment reader sent something we couldn't read.")
    deadline = time.monotonic() + wait_s
    status = run.get("status", "READY")
    while status in ("READY", "RUNNING") and time.monotonic() < deadline:
        time.sleep(poll_s)
        try:
            status = _apify(http, "GET", f"actor-runs/{run_id}", token).json()["data"]["status"]
        except (ValueError, KeyError, TypeError):
            raise LocateError("The comment reader sent something we couldn't read.")
    if status in ("READY", "RUNNING"):
        try:  # stop paying for it; keep what it has
            _apify(http, "POST", f"actor-runs/{run_id}/abort", token)
        except LocateError:
            pass
    try:
        items = _apify(http, "GET", f"datasets/{dataset}/items", token, params={"clean": "true"}).json()
    except ValueError:
        raise LocateError("The comment reader sent something we couldn't read.")
    if not isinstance(items, list):
        items = []
    if not items and status not in ("SUCCEEDED", "READY", "RUNNING"):
        raise LocateError("The comment reader couldn't open this post.")
    return order_comments(items, creator)[:MAX_COMMENTS_FOR_CLAUDE]


COMMENTS_SYSTEM = """You find the place a social media post features by reading its comments. The caption doesn't name the place; the creator or other people often give the name or address in the comments.

Rules:
- Trust the creator's own comments and replies most. Someone else's comment counts when the creator confirms it or several people independently name the same place.
- Ignore comments that only ask for the location, tag friends, or guess vaguely.
- comment_number: the number of the comment that gives the place's name or address, exactly as shown in brackets.
- name: the place's name as written on its signage and on maps if the comments give it; if they give only an address, describe it from the post (for example "Chole kulche stall").
- address_hint: the address, area or landmark from the comment, as written.
- city and country: from the comment or the post.
- why: one short sentence on why the post features it.
- recommended: dishes or things the post or comments mention for it; price_hint: any price given.
- Return an empty list if no comment identifies the place. Never guess."""


class CommentPlace(extract.ExtractedPlace):
    comment_number: int


class CommentReading(BaseModel):
    places: list[CommentPlace]


def comments_prompt(kind: str, url: str, content: "extract.Content", comments: list[Comment]) -> str:
    lines = [extract.content_to_prompt(kind, url, content), "", "Comments (the creator's own first):"]
    for c in comments:
        who = f"@{c.author}" + (" (creator)" if c.is_creator else "") + (" reply" if c.is_reply else "")
        likes = f" · {c.likes} likes" if c.likes else ""
        lines.append(f"[{c.n}] {who}{likes}: {c.text}")
    return "\n".join(lines)


def places_from_comments(kind: str, url: str, content: "extract.Content",
                         comments: list[Comment]) -> list[tuple[CommentPlace, Comment]]:
    """Claude reads the comments; each place comes back paired with the exact comment that gave it."""
    if not comments:
        return []
    reading, _ = extract.ask_claude(
        COMMENTS_SYSTEM, f"<post>\n{comments_prompt(kind, url, content, comments)}\n</post>", CommentReading)
    by_n = {c.n: c for c in comments}
    # a place must point at a real comment: the quote we show is that comment, never model text
    return [(p, by_n[p.comment_number]) for p in reading.places if p.comment_number in by_n]


# ------------------------------------------------------------------ web
WEB_SYSTEM = """You identify the exact place a social media post features when the post doesn't name it.
Use the cover image (signage, menu boards, storefronts, text on the video) and web search (the creator's other posts, YouTube, Zomato, Google listings, blogs, indexed comments).
Only report a place when you have real evidence tying this post or this creator's visit to it. A merely similar place is not an answer: set found to false.
evidence: one plain sentence on what tied it, for example "The creator's YouTube video of the same visit names it". evidence_url: that page, or "" if the evidence is the image."""


class WebFind(BaseModel):
    found: bool
    name: str
    type: extract.PlaceType
    address: str
    city: str
    country: str
    confidence: Literal["high", "medium", "low"]
    evidence: str
    evidence_url: str


def _image_block(url: str, http: httpx.Client) -> dict | None:
    if not url:
        return None
    try:
        r = http.get(url, follow_redirects=True)
    except httpx.HTTPError:
        return None
    mt = r.headers.get("content-type", "").split(";")[0].strip()
    if r.status_code != 200 or mt not in ("image/jpeg", "image/png", "image/webp", "image/gif") or len(r.content) > 5_000_000:
        return None
    return {"type": "image", "source": {"type": "base64", "media_type": mt, "data": base64.b64encode(r.content).decode()}}


def find_on_web(kind: str, url: str, content: "extract.Content", http: httpx.Client) -> WebFind | None:
    """Last resort. Returns a find only when Claude has evidence (confidence medium or high)."""
    blocks = []
    img = _image_block(content.thumbnail_url, http)
    if img:
        blocks.append(img)
    blocks.append({"type": "text", "text": (
        ("The image above is the post's cover frame.\n" if img else "")
        + f"<post>\n{extract.content_to_prompt(kind, url, content)}\n</post>\nWhich exact place does this post feature?")})
    find, _ = extract.ask_claude(
        WEB_SYSTEM, blocks, WebFind, effort="medium",
        tools=[{"type": "web_search_20260318", "name": "web_search", "max_uses": WEB_SEARCHES}])
    if not find.found or find.confidence == "low" or not find.name.strip():
        return None
    return find
