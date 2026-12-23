"""'Where should we go tonight?': a group vote on a few saved places, decided on a link anyone can open.

POST /api/polls              make a vote from 2 to 8 of your places (or ones you can see)
GET  /v/{code}               the public voting page: pick every place you'd be happy with, see results live
GET  /v/{code}/data          its JSON (polled every few seconds by the page and the app)
POST /v/{code}/vote          {token, name, choices} replaces that voter's picks
GET  /v/{code}/card.jpg      the preview card chat apps show for the link

Voting is approval voting: each person ticks every place they'd go to, and the place with the most ticks wins. That
settles a group faster than one vote each, and nobody's second choice is wasted. The code is the secret; voters
need no account. Each browser keeps a random token, so one person changing their mind replaces their old picks.
"""
import html
import io
import json
import re
import secrets

from PIL import Image, ImageDraw, ImageFilter

from . import db
from .invite import (DESIGN, TYPE_EMOJI, W, H, _ellipsize, _emoji, _font, _flat, _rgb, _shell, _text_only, _wrap, report_link,
                     name_tone)

MIN_OPTIONS, MAX_OPTIONS = 2, 8
MAX_VOTERS = 100
OPEN_DAYS = 7          # a vote closes itself after a week
CODE_RE = re.compile(r"^[A-Za-z0-9_-]{6,24}$")
TOKEN_RE = re.compile(r"^[A-Za-z0-9_-]{12,64}$")

EMOJI = {**TYPE_EMOJI, "park": "🌳", "beach": "🏖️", "museum": "🖼️", "temple": "🛕", "hotel": "🛏️",
         "bakery": "🥐", "dessert": "🍨", "club": "🪩"}


def emoji_for(t: str) -> str:
    return EMOJI.get(t, "📍")


def create(c, owner_id: int, title: str, places: list) -> dict:
    code = secrets.token_urlsafe(9).replace("-", "x").replace("_", "y")
    now = db.now()
    cur = c.execute("INSERT INTO polls (code, owner_id, title, created_at, closes_at) VALUES (?,?,?,?,?)",
                    (code, owner_id, title, now, now + OPEN_DAYS * 86400))
    for i, p in enumerate(places):
        c.execute("INSERT INTO poll_options (poll_id, idx, place_id, name, type, city, address, lat, lng, rating, maps_url) "
                  "VALUES (?,?,?,?,?,?,?,?,?,?,?)",
                  (cur.lastrowid, i, p["id"], p["name"], p["type"] or "other", p["city"] or "", p["address"] or "",
                   p["lat"], p["lng"], p["rating"], p["maps_url"] or ""))
    return {"id": cur.lastrowid, "code": code}


def by_code(c, code: str):
    if not CODE_RE.match(code or ""):
        return None
    return c.execute("SELECT p.* FROM polls p JOIN users u ON u.id = p.owner_id "
                     "WHERE p.code = ? AND u.suspended_at IS NULL", (code,)).fetchone()


def _maybe_expire(c, poll):
    """A vote past its week closes itself, on whatever reads it next."""
    if poll["closed_at"] is None and poll["closes_at"] <= db.now():
        close(c, poll)
        return c.execute("SELECT * FROM polls WHERE id = ?", (poll["id"],)).fetchone()
    return poll


def tally(c, poll_id: int) -> tuple[list[int], dict[str, dict]]:
    """Votes per option, and each voter's name and picks."""
    n = c.execute("SELECT COUNT(*) FROM poll_options WHERE poll_id = ?", (poll_id,)).fetchone()[0]
    counts = [0] * n
    voters: dict[str, dict] = {}
    for r in c.execute("SELECT voter, name, idx, at FROM poll_votes WHERE poll_id = ? ORDER BY at", (poll_id,)):
        if 0 <= r["idx"] < n:
            counts[r["idx"]] += 1
        v = voters.setdefault(r["voter"], {"name": r["name"], "picks": [], "at": r["at"]})
        v["picks"].append(r["idx"])
    return counts, voters


def leader(c, poll_id: int, counts: list[int]) -> int | None:
    """Most votes wins; a tie goes to the better-rated place, then to the one listed first."""
    if not counts or max(counts) == 0:
        return None
    opts = {r["idx"]: r for r in c.execute("SELECT idx, rating FROM poll_options WHERE poll_id = ?", (poll_id,))}
    return max(range(len(counts)), key=lambda i: (counts[i], opts[i]["rating"] or 0, -i))


def close(c, poll) -> None:
    counts, _ = tally(c, poll["id"])
    c.execute("UPDATE polls SET closed_at = ?, winner = ? WHERE id = ? AND closed_at IS NULL",
              (db.now(), leader(c, poll["id"], counts), poll["id"]))


def out(c, poll, me: str | None = None, base: str = "") -> dict:
    """Everything the page and the app show. Voter tokens are never sent back, only names."""
    poll = _maybe_expire(c, poll)
    counts, voters = tally(c, poll["id"])
    owner = c.execute("SELECT display_name FROM users WHERE id = ?", (poll["owner_id"],)).fetchone()
    options = []
    for r in c.execute("SELECT * FROM poll_options WHERE poll_id = ? ORDER BY idx", (poll["id"],)):
        options.append({
            "idx": r["idx"], "place_id": r["place_id"], "name": r["name"], "type": r["type"], "emoji": emoji_for(r["type"]),
            "city": r["city"], "address": r["address"], "lat": r["lat"], "lng": r["lng"], "rating": r["rating"],
            "maps_url": r["maps_url"] or _maps_url(r), "votes": counts[r["idx"]],
            "who": [v["name"] for v in voters.values() if r["idx"] in v["picks"]],
        })
    closed = poll["closed_at"] is not None
    lead = poll["winner"] if closed else leader(c, poll["id"], counts)
    return {
        "id": poll["id"], "code": poll["code"], "title": poll["title"], "owner": owner["display_name"] if owner else "",
        "created_at": poll["created_at"], "closes_at": poll["closes_at"], "closed": closed,
        "closed_at": poll["closed_at"], "winner": poll["winner"] if closed else None, "leader": lead,
        "voters": len(voters), "names": [v["name"] for v in sorted(voters.values(), key=lambda v: v["at"])],
        "options": options, "my_picks": sorted(voters[me]["picks"]) if me and me in voters else [],
        "url": f"{base}/v/{poll['code']}" if base else "",
    }


def _maps_url(r) -> str:
    if r["lat"] is not None and r["lng"] is not None:
        return f"https://www.google.com/maps/search/?api=1&query={r['lat']},{r['lng']}"
    q = " ".join(x for x in (r["name"], r["city"]) if x)
    return "https://www.google.com/maps/search/?api=1&query=" + re.sub(r"\s+", "+", q)


def vote(c, poll, voter: str, name: str, choices: list[int]) -> None:
    """Replace this voter's picks. Raises ValueError with a message for the voter."""
    poll = _maybe_expire(c, poll)
    if poll["closed_at"] is not None:
        raise ValueError("This vote has closed.")
    n = c.execute("SELECT COUNT(*) FROM poll_options WHERE poll_id = ?", (poll["id"],)).fetchone()[0]
    picks = sorted({int(i) for i in choices if 0 <= int(i) < n})
    known = c.execute("SELECT 1 FROM poll_votes WHERE poll_id = ? AND voter = ? LIMIT 1", (poll["id"], voter)).fetchone()
    if not known and picks:
        count = c.execute("SELECT COUNT(DISTINCT voter) FROM poll_votes WHERE poll_id = ?", (poll["id"],)).fetchone()[0]
        if count >= MAX_VOTERS:
            raise ValueError(f"This vote already has {MAX_VOTERS} people in it.")
    c.execute("DELETE FROM poll_votes WHERE poll_id = ? AND voter = ?", (poll["id"], voter))
    now = db.now()
    for i in picks:
        c.execute("INSERT INTO poll_votes (poll_id, voter, name, idx, at) VALUES (?,?,?,?,?)",
                  (poll["id"], voter, name, i, now))


# ---------------------------------------------------------------- the preview card
import functools  # noqa: E402


@functools.lru_cache(maxsize=128)
def render_card(seed: str, title: str, owner: str, options: tuple[tuple[str, str], ...], winner: str,
                win_emoji: str = "", win_line: str = "") -> bytes:
    a = b = name_tone(seed)
    img = _flat(a).convert("RGBA")
    layer = Image.new("RGBA", (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)

    fk = _font("PlusJakartaSans-Bold.ttf", 32)
    kicker = "We're going to" if winner else f"{_text_only(owner) or 'A friend'} asks: where should we go?"
    tile = _emoji("🎉" if winner else "🗳️", 40)
    layer.alpha_composite(tile, (72, 62))
    d.text((126, 84), _ellipsize(d, kicker, fk, 980), font=fk, fill=(255, 255, 255, 235), anchor="lm")
    text = winner or title
    text_w = 760 if winner else 1056  # the winner's tile sits on the right
    if winner:
        # the winning place as a big white tile, tilted a touch like a sticker
        tile_img = Image.new("RGBA", (240, 240), (0, 0, 0, 0))
        ImageDraw.Draw(tile_img).rounded_rectangle((10, 10, 230, 230), radius=58, fill=(255, 255, 255, 245))
        em = _emoji(win_emoji or "📍", 132)
        tile_img.alpha_composite(em, ((240 - em.width) // 2, (240 - em.height) // 2))
        tile_img = tile_img.rotate(-6, resample=Image.BICUBIC, expand=True)
        shadow = Image.new("RGBA", (W, H), (0, 0, 0, 0))
        tx, ty = W - 72 - tile_img.width + 10, 150
        ImageDraw.Draw(shadow).rounded_rectangle((tx + 24, ty + 40, tx + tile_img.width - 4, ty + tile_img.height + 6),
                                                 radius=60, fill=(0, 0, 0, 46))
        layer.alpha_composite(shadow.filter(ImageFilter.GaussianBlur(22)))
        layer.alpha_composite(tile_img, (tx, ty))
    for size in (78, 68, 60, 52):
        f = _font("BricolageGrotesque-ExtraBold.ttf", size)
        lines = _wrap(d, text, f, text_w, 2)
        if lines:
            break
    else:
        f = _font("BricolageGrotesque-ExtraBold.ttf", 52)
        lines = [_ellipsize(d, text, f, text_w)]
    y = 128
    for ln in lines:
        d.text((72, y), ln, font=f, fill="white")
        y += int(f.size * 1.06)

    # the choices as ballot rows with empty tick boxes (or the winner's tick)
    f3 = _font("PlusJakartaSans-Bold.ttf", 30)
    row_y = max(y + 26, 300)
    shown = options[:4] if not winner else ()
    col_w = 516
    for i, (em, name) in enumerate(shown):
        x = 72 + (i % 2) * (col_w + 24)
        yy = row_y + (i // 2) * 84
        if yy + 68 > 540:
            break
        d.rounded_rectangle((x, yy, x + col_w, yy + 68), radius=22, fill=(255, 255, 255, 52))
        d.rounded_rectangle((x + 16, yy + 18, x + 48, yy + 50), radius=9, outline="white", width=4)
        t = _emoji(em, 30)
        layer.alpha_composite(t, (x + 62, yy + (68 - t.height) // 2))
        d.text((x + 104, yy + 34), _ellipsize(d, name, f3, col_w - 124), font=f3, fill="white", anchor="lm")
    if winner:
        f6 = _font("PlusJakartaSans-SemiBold.ttf", 34)
        wy = y + 18
        if win_line:
            d.rounded_rectangle((72, wy, 72 + int(d.textlength(win_line, font=f3)) + 44, wy + 58), radius=29,
                                fill=(255, 255, 255, 60))
            d.text((94, wy + 29), win_line, font=f3, fill="white", anchor="lm")
            wy += 84
        d.text((74, wy), "The votes are in. See you there!", font=f6, fill=(255, 255, 255, 235))

    f4 = _font("BricolageGrotesque-ExtraBold.ttf", 34)
    d.ellipse((72, 566, 102, 596), fill="white")
    d.ellipse((82, 576, 92, 586), fill=_rgb(b))
    d.text((114, 581), "Spotlist", font=f4, fill="white", anchor="lm")
    f5 = _font("PlusJakartaSans-Bold.ttf", 28)
    cta = "See the results" if winner else "Tap to vote"
    if len(options) > 4 and not winner:
        cta = f"{len(options)} places · Tap to vote"
    cw = int(d.textlength(cta, font=f5)) + 48
    d.rounded_rectangle((W - 72 - cw, 556, W - 72, 606), radius=25, fill="white")
    d.text((W - 72 - cw // 2, 581), cta, font=f5, fill=_rgb(b), anchor="mm")

    img = Image.alpha_composite(img, layer).convert("RGB")
    buf = io.BytesIO()
    img.save(buf, "JPEG", quality=88, optimize=True, progressive=True)
    return buf.getvalue()


def card_args(d: dict) -> tuple:
    win, em, line = "", "", ""
    if d["closed"] and d["winner"] is not None:
        o = d["options"][d["winner"]]
        win, em = o["name"], o["emoji"]
        n = d.get("voters") or 0
        line = f'{o["votes"]} of {n} {"vote" if n == 1 else "votes"}' + (f' · {o["city"]}' if o.get("city") else "")
    return (d["code"], d["title"], d["owner"], tuple((o["emoji"], o["name"]) for o in d["options"]), win, em, line)


def card_version(d: dict) -> str:
    h = 0
    for ch in DESIGN + json.dumps(card_args(d), ensure_ascii=False):
        h = (h * 131 + ord(ch)) & 0xFFFFFFFF
    return format(h, "x")


# ---------------------------------------------------------------- the voting page
def page(d: dict | None, base: str) -> str:
    e = lambda s: html.escape(str(s), quote=True)  # noqa: E731 - titles and names are user text
    if d is None:
        return _shell("Vote not found · Spotlist", "", "#34C3A0", "#1F8FD8", """
<main><div class="tile">🗳️</div><h1>This vote isn't here anymore</h1>
<p class="sub">Whoever made it may have deleted it. Ask them for a new link.</p></main>""")
    a = b = name_tone(d["code"])
    url = f'{base}/v/{d["code"]}'
    img = f'{url}/card.jpg?v={card_version(d)}'
    if d["closed"] and d["winner"] is not None:
        og_title = f'We\'re going to {d["options"][d["winner"]]["name"]}! 🎉'
        desc = f'{d["title"]} · decided by {d["voters"]} {"vote" if d["voters"] == 1 else "votes"} on Spotlist'
    else:
        og_title = f'{d["title"]} 🗳️'
        desc = f'{d["owner"] or "A friend"} wants to know: ' + ", ".join(o["name"] for o in d["options"][:4]) + \
            ("…" if len(d["options"]) > 4 else "") + ". Tap to vote."
    meta = f"""
<meta property="og:type" content="website">
<meta property="og:site_name" content="Spotlist">
<meta property="og:title" content="{e(og_title)}">
<meta property="og:description" content="{e(desc)}">
<meta property="og:url" content="{e(url)}">
<meta property="og:image" content="{e(img)}">
<meta property="og:image:secure_url" content="{e(img)}">
<meta property="og:image:type" content="image/jpeg">
<meta property="og:image:width" content="{W}">
<meta property="og:image:height" content="{H}">
<meta name="twitter:card" content="summary_large_image">
<meta name="description" content="{e(desc)}">"""
    # The first paint is server-rendered from the same data the script keeps fresh, so the page works at once.
    # inside <script>: escape the characters that could end the tag or start markup (they only occur in strings)
    boot = json.dumps(d, ensure_ascii=False).replace("<", "\\u003c").replace(">", "\\u003e").replace("&", "\\u0026")
    body = f"""
<main id="app">
  <div class="tile" id="tile">🗳️</div>
  <p class="kicker" id="kicker">{e(d["owner"] or "A friend")} asks</p>
  <h1 id="title">{e(d["title"])}</h1>
  <p class="sub" id="sub">Tick every place you'd be happy with. Most ticks wins.</p>
  <div id="winner" hidden></div>
  <ol id="opts"></ol>
  <div id="form">
    <label for="name">Your name</label>
    <input id="name" maxlength="30" autocomplete="given-name" placeholder="So your friends know who voted">
    <button id="send" class="btn" type="button">Send my votes</button>
    <p id="msg" role="status"></p>
    <p class="foot">By voting you agree to Spotlist's <a href="/terms">terms</a>. Everyone with this link sees the name you type.</p>
  </div>
  <p class="foot" id="foot"></p>
  {report_link("v", d["code"])}
</main>
<style>
#opts {{ list-style: none; margin: 22px 0 0; padding: 0; display: grid; gap: 10px; }}
.opt {{ position: relative; display: flex; gap: 12px; align-items: center; padding: 12px 14px; border-radius: 20px;
  background: rgba(255,255,255,.16); border: 2px solid transparent; cursor: pointer; overflow: hidden;
  -webkit-tap-highlight-color: transparent; transition: transform .15s, background .2s, border-color .2s; }}
.opt:active {{ transform: scale(.98); }}
.opt.on {{ background: rgba(255,255,255,.26); border-color: #fff; }}
.bar {{ position: absolute; inset: 0 auto 0 0; width: 0; background: rgba(255,255,255,.16); transition: width .6s cubic-bezier(.2,.8,.2,1); }}
.opt > *:not(.bar) {{ position: relative; }}
.em {{ width: 46px; height: 46px; flex: none; display: grid; place-items: center; border-radius: 14px;
  background: rgba(255,255,255,.92); font-size: 24px; }}
.nm {{ flex: 1; min-width: 0; }}
.nm b {{ display: block; font-size: 17px; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }}
.nm small {{ display: block; opacity: .88; font-weight: 600; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }}
.who {{ font-size: 12.5px; opacity: .9; font-weight: 700; margin-top: 2px; }}
.ck {{ width: 30px; height: 30px; flex: none; border-radius: 10px; border: 3px solid #fff; display: grid; place-items: center;
  font-weight: 900; color: {b}; transition: background .2s, transform .25s cubic-bezier(.3,1.6,.5,1); }}
.on .ck {{ background: #fff; transform: scale(1.08); }}
.n {{ min-width: 26px; text-align: right; font-weight: 850; font-size: 18px; }}
.lead .em::after {{ content: "👑"; position: absolute; margin: -44px 0 0 34px; font-size: 18px; }}
.closed .lead .em::after {{ content: "🏆"; }}
.em {{ position: relative; }}
label {{ display: block; margin: 22px 0 6px; font-weight: 800; }}
input {{ width: 100%; padding: 15px 16px; border-radius: 16px; border: 0; font: inherit; font-weight: 700; color: #123;
  background: rgba(255,255,255,.95); outline: none; }}
#send {{ width: 100%; border: 0; cursor: pointer; font: inherit; font-weight: 850; font-size: 18px; margin: 14px 0 6px; padding: 17px; }}
#send[disabled] {{ opacity: .6; }}
#msg {{ min-height: 22px; margin: 4px 0 0; font-weight: 700; text-align: center; }}
#winner {{ margin: 22px 0 0; padding: 20px; border-radius: 24px; background: #fff; color: #123; box-shadow: 0 14px 40px rgba(0,0,0,.2); }}
#winner .w1 {{ font-weight: 800; color: {b}; }}
#winner .w2 {{ font-size: 30px; font-weight: 850; line-height: 1.1; margin: 4px 0; }}
#winner a {{ display: inline-block; margin-top: 12px; padding: 12px 18px; border-radius: 14px; background: {b}; color: #fff;
  font-weight: 800; text-decoration: none; }}
.pop {{ animation: pop .5s cubic-bezier(.3,1.6,.5,1); }}
@keyframes pop {{ from {{ transform: scale(.6); opacity: 0; }} to {{ transform: none; opacity: 1; }} }}
@media (prefers-reduced-motion: reduce) {{ * {{ transition: none !important; animation: none !important; }} }}
</style>
<script>
(() => {{
  const CODE = {json.dumps(d["code"])};
  let poll = {boot};
  const $ = id => document.getElementById(id);
  const esc = s => String(s).replace(/[&<>"']/g, c => ({{'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}})[c]);
  let token = localStorage.getItem('spotlist-voter');
  if (!token) {{
    const a = new Uint8Array(18); crypto.getRandomValues(a);
    token = Array.from(a, x => x.toString(16).padStart(2, '0')).join('');
    localStorage.setItem('spotlist-voter', token);
  }}
  $('name').value = localStorage.getItem('spotlist-name') || '';
  let picks = new Set(), voted = false, dirty = false, busy = false;
  const buzz = ms => {{ try {{ navigator.vibrate && navigator.vibrate(ms); }} catch (_) {{}} }};

  function render() {{
    const max = Math.max(1, ...poll.options.map(o => o.votes));
    const showCounts = voted || poll.closed;
    $('opts').innerHTML = poll.options.map(o => {{
      const lead = showCounts && poll.leader === o.idx && o.votes > 0;
      const meta = [o.city, o.rating ? '★ ' + o.rating.toFixed(1) : ''].filter(Boolean).join(' · ');
      const who = showCounts && o.who.length ? '<div class="who">' + esc(o.who.slice(0, 4).join(', ')) +
        (o.who.length > 4 ? ' +' + (o.who.length - 4) : '') + '</div>' : '';
      return '<li class="opt' + (picks.has(o.idx) ? ' on' : '') + (lead ? ' lead' : '') + '" data-i="' + o.idx + '">' +
        '<span class="bar" style="width:' + (showCounts ? Math.round(100 * o.votes / max) : 0) + '%"></span>' +
        '<span class="em">' + esc(o.emoji) + '</span>' +
        '<span class="nm"><b>' + esc(o.name) + '</b><small>' + esc(meta || 'Saved on Spotlist') + '</small>' + who + '</span>' +
        (showCounts ? '<span class="n">' + o.votes + '</span>' : '') +
        (poll.closed ? '' : '<span class="ck">' + (picks.has(o.idx) ? '✓' : '') + '</span>') + '</li>';
    }}).join('');
    if (poll.closed) {{
      $('form').hidden = true;
      $('sub').textContent = poll.voters ? 'Voting has closed.' : 'Voting closed before anyone voted.';
      const w = poll.winner == null ? null : poll.options[poll.winner];
      $('app').classList.add('closed');
      if (w) {{
        $('tile').textContent = '🎉';
        $('winner').hidden = false;
        $('winner').innerHTML = '<div class="w1">We&rsquo;re going to</div><div class="w2">' + esc(w.name) + '</div>' +
          '<div>' + esc([w.city, w.votes + (w.votes === 1 ? ' vote' : ' votes')].filter(Boolean).join(' · ')) + '</div>' +
          '<a href="' + esc(w.maps_url) + '" target="_blank" rel="noopener">Open in Maps</a>';
      }}
    }}
    $('send').textContent = voted ? (dirty ? 'Update my votes' : 'Votes sent ✓') : 'Send my votes';
    $('send').disabled = busy || (voted && !dirty);
    const n = poll.voters;
    $('foot').textContent = n ? n + (n === 1 ? ' person has' : ' people have') + ' voted' +
      (poll.names.length ? ': ' + poll.names.slice(-6).join(', ') : '') : 'Nobody has voted yet. Be the first!';
  }}

  $('opts').addEventListener('click', ev => {{
    const li = ev.target.closest('.opt');
    if (!li || poll.closed) return;
    const i = +li.dataset.i;
    picks.has(i) ? picks.delete(i) : picks.add(i);
    dirty = true; buzz(8); render();
  }});

  $('send').addEventListener('click', async () => {{
    const name = $('name').value.trim();
    if (!name) {{ $('msg').textContent = 'Add your name first'; $('name').focus(); buzz([20, 40, 20]); return; }}
    if (!picks.size) {{ $('msg').textContent = 'Tick at least one place'; buzz([20, 40, 20]); return; }}
    busy = true; render(); $('msg').textContent = '';
    try {{
      const r = await fetch('/v/' + CODE + '/vote', {{ method: 'POST', headers: {{ 'Content-Type': 'application/json' }},
        body: JSON.stringify({{ token, name, choices: [...picks] }}) }});
      const j = await r.json();
      if (!r.ok) throw new Error(j.detail || 'That didn\u2019t go through. Try again.');
      localStorage.setItem('spotlist-name', name);
      poll = j; voted = true; dirty = false; buzz([10, 30, 10, 30, 40]);
      $('msg').textContent = 'Thanks ' + name + '! Here is how it stands.';
    }} catch (e) {{ $('msg').textContent = e.message; }}
    busy = false; render();
  }});

  async function refresh() {{
    try {{
      const r = await fetch('/v/' + CODE + '/data?me=' + token, {{ cache: 'no-store' }});
      if (!r.ok) return;
      const j = await r.json();
      const wasClosed = poll.closed;
      const same = JSON.stringify(j) === JSON.stringify(poll);
      poll = j;
      if (same && (dirty || !j.my_picks.length || voted)) return;  // nothing new: leave the page alone
      if (!dirty && j.my_picks.length) {{ picks = new Set(j.my_picks); voted = true; }}
      render();
      if (j.closed && !wasClosed) {{ $('winner').classList.add('pop'); buzz([30, 60, 30, 60, 120]); }}
    }} catch (_) {{}}
  }}
  render(); refresh();
  setInterval(() => {{ if (!document.hidden && !poll.closed) refresh(); }}, 4000);
}})();
</script>"""
    return _shell(og_title, meta, a, b, body)
