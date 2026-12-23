"""Auto lists, invite previews and Ask Spotlist."""
import os
import tempfile

os.environ.setdefault("SPOTLIST_DB", os.path.join(tempfile.mkdtemp(), "test.db"))

import json
import pathlib
import re
from types import SimpleNamespace

import pytest
from fastapi.testclient import TestClient

from app import autolist, chat, db, extract, invite, main, places


@pytest.fixture(autouse=True)
def no_real_services(monkeypatch):
    for k in ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "APIFY_TOKEN"):
        monkeypatch.delenv(k, raising=False)


@pytest.fixture()
def client():
    return TestClient(main.app)


def auth(client, name="Asha"):
    r = client.post("/api/auth/register", json={"display_name": name})
    return {"Authorization": f"Bearer {r.json()['token']}"}


def fake_match(name, city="Bengaluru"):
    return places.Match(name=name, lat=12.97, lng=77.59, city=city, country="India", country_code="IN",
                        provider="osm", provider_id=f"node/{abs(hash(name)) % 10**7}")


def reel(monkeypatch, caption, found):
    """The next shared link reads as `caption` and holds the places named in `found`."""
    monkeypatch.setattr(extract, "read_link", lambda url, kind, http: extract.Content(caption=caption, author="eater"))
    monkeypatch.setattr(extract, "extract_places", lambda text: extract.Extraction(summary=caption[:60], places=[
        extract.ExtractedPlace(name=n, type=t, city="Bengaluru", country="India", address_hint="", why=f"Try {n}",
                               recommended=["chole kulche"] if t == "food" else [], price_hint="")
        for n, t in found]))
    monkeypatch.setattr(places, "find", lambda name, *a, **k: fake_match(name))


def save(client, h, url):
    sid = client.post("/api/links", json={"url": url}, headers=h).json()["id"]
    return client.get(f"/api/links/{sid}", headers=h).json()


# ---------------------------------------------------------------- auto lists
def test_saves_are_filed_into_lists_claude_names_and_reuses(client, monkeypatch):
    monkeypatch.setenv("ANTHROPIC_API_KEY", "test")
    h = auth(client)
    seen_prompts = []
    answer = {"pick": autolist.ListPick(existing_id=0, title="Bengaluru Street Food #yum", emoji="🍜")}

    def fake_claude(system, content, fmt, **k):
        assert fmt is autolist.ListPick
        seen_prompts.append(content)
        return answer["pick"], None

    monkeypatch.setattr(extract, "ask_claude", fake_claude)
    reel(monkeypatch, "Delhi style chole kulche in HSR", [("Balaji Chole Kulche", "food")])
    s = save(client, h, "https://www.instagram.com/reel/one/")
    assert s["status"] == "done"
    assert s["list"]["title"] == "Bengaluru Street Food" and s["list"]["emoji"] == "🍜" and s["list"]["auto"] is True
    first = s["list"]["id"]
    assert "(none yet)" in seen_prompts[0] and "Balaji Chole Kulche" in seen_prompts[0]

    # the next save: Claude sees the list (with what it holds) and picks it again
    answer["pick"] = autolist.ListPick(existing_id=first, title="whatever", emoji="x")
    reel(monkeypatch, "Best momos", [("Momo Point", "food")])
    s2 = save(client, h, "https://www.instagram.com/reel/two/")
    assert s2["list"]["id"] == first and s2["list"]["title"] == "Bengaluru Street Food"
    assert f"id {first}: 🍜 Bengaluru Street Food (holds: Balaji Chole Kulche (Bengaluru))" in seen_prompts[1]
    cols = client.get("/api/collections", headers=h).json()
    assert len(cols) == 1 and cols[0]["count"] == 2 and cols[0]["auto"] is True

    # a made-up id, with a name matching a list in another case, still lands in that list
    answer["pick"] = autolist.ListPick(existing_id=999, title="bengaluru street food", emoji="🍜")
    reel(monkeypatch, "Pani puri", [("Gupta Chaat", "food")])
    assert save(client, h, "https://www.instagram.com/reel/three/")["list"]["id"] == first
    assert len(client.get("/api/collections", headers=h).json()) == 1


def test_other_peoples_lists_are_never_offered_or_used(client, monkeypatch):
    monkeypatch.setenv("ANTHROPIC_API_KEY", "test")
    h1, h2 = auth(client, "Owner"), auth(client, "Friend")
    theirs = client.post("/api/collections", json={"title": "Owner's cafes", "emoji": "☕"}, headers=h1).json()
    client.post(f"/api/collections/join/{theirs['invite_code']}", headers=h2)
    prompts = []
    monkeypatch.setattr(extract, "ask_claude", lambda s, content, f, **k: (
        prompts.append(content) or autolist.ListPick(existing_id=theirs["id"], title="Owner's cafes", emoji="☕"), None))
    reel(monkeypatch, "Cafe", [("Third Wave", "cafe")])
    s = save(client, h2, "https://www.instagram.com/reel/cafe/")
    assert "Owner's cafes" not in prompts[0]  # the friend's own lists only
    assert s["list"]["id"] != theirs["id"]
    assert client.get(f"/api/collections/{theirs['id']}", headers=h1).json()["count"] == 0


def test_sorting_trouble_never_blocks_a_save(client, monkeypatch):
    monkeypatch.setenv("ANTHROPIC_API_KEY", "test")
    h = auth(client)

    def broken(*a, **k):
        raise extract.ExtractError("busy")

    monkeypatch.setattr(extract, "ask_claude", broken)
    reel(monkeypatch, "Hike", [("Skandagiri", "nature")])
    s = save(client, h, "https://www.instagram.com/reel/hike/")
    assert s["status"] == "done" and s["list"]["title"] == "Bengaluru Outdoors" and s["list"]["emoji"] == "🏞️"


def test_auto_lists_can_be_switched_off(client, monkeypatch):
    h = auth(client)
    assert client.get("/api/me", headers=h).json()["auto_lists"] is True
    assert client.patch("/api/me", json={"auto_lists": False}, headers=h).json()["auto_lists"] is False
    reel(monkeypatch, "Dosa", [("CTR", "restaurant")])
    s = save(client, h, "https://www.instagram.com/reel/dosa/")
    assert s["status"] == "done" and s["list"] is None
    assert client.get("/api/collections", headers=h).json() == []


def test_fallback_names():
    assert autolist.fallback_pick([{"type": "cafe", "city": "Lisbon"}]) == ("Lisbon Cafes", "☕")
    assert autolist.fallback_pick([{"type": "other", "city": ""}]) == ("Saved Spots", "📍")
    assert autolist._clean_emoji("abc", "📍") == "📍" and autolist._clean_emoji("🏔️", "📍") == "🏔️"


# ---------------------------------------------------------------- invite previews
def test_invite_page_has_a_preview_card_and_escapes_names(client):
    h = auth(client, "Krishna")
    p = client.post("/api/places", json={"name": "Vidyarthi <b>Bhavan</b>", "lat": 12.9, "lng": 77.5}, headers=h).json()
    col = client.post("/api/collections", json={"title": "<script>alert(1)</script> eats", "emoji": "🍜"}, headers=h).json()
    client.post(f"/api/collections/{col['id']}/items", json={"place_ids": [p["id"]]}, headers=h)
    r = client.get(f"/i/{col['invite_code']}")
    assert r.status_code == 200 and r.headers["content-type"].startswith("text/html")
    page = r.text
    assert "<script>alert" not in page and "&lt;script&gt;alert(1)&lt;/script&gt; eats" in page
    assert "Vidyarthi &lt;b&gt;Bhavan" in page
    assert f'og:image" content="http://testserver/i/{col["invite_code"]}/card.jpg?v=' in page
    assert "Krishna invited you to their list on Spotlist · 1 place" in page
    assert f'href="spotlist://join/{col["invite_code"]}"' in page
    img = client.get(f"/i/{col['invite_code']}/card.jpg")
    assert img.status_code == 200 and img.headers["content-type"] == "image/jpeg"
    assert img.content[:2] == b"\xff\xd8" and 10_000 < len(img.content) < 300_000  # WhatsApp wants it small

    assert client.get("/i/nope").status_code == 404
    assert "isn't valid anymore" in client.get("/i/nope").text
    assert client.get("/i/nope/card.jpg").status_code == 404


def test_card_url_changes_when_the_list_does():
    d = {"id": 1, "title": "Goa", "emoji": "🏖️", "count": 1, "cities": [], "places": [{"name": "A"}]}
    v1 = invite.card_version(d)
    assert invite.card_version({**d, "count": 2, "places": [{"name": "B"}, {"name": "A"}]}) != v1
    assert invite.card_version({**d, "emoji": "🌴"}) != v1


def test_list_colours_match_the_app():
    # Values from the app's nameColor() run in Dart (UTF-16 code units, emoji included).
    for seed, i in [("3Bangalore eats", 0), ("9Himalayan Treks", 1), ("12Café ☕ crawl 🍜", 3), ("1x", 6)]:
        assert invite.TONES.index(invite.name_tone(seed)) == i


def test_somebodys_lists_all_look_different(client):
    h = auth(client, "Painter")
    other = auth(client, "Neighbour")
    made = []
    for i in range(8):
        made.append(client.post("/api/collections", json={"title": f"List {i}"}, headers=h).json())
        client.post("/api/collections", json={"title": f"Theirs {i}"}, headers=other)
    assert len({m["tone"] for m in made}) == 8

    # renaming keeps the colour, and a deleted list's colour goes to the next new one
    r = client.patch(f"/api/collections/{made[3]['id']}", json={"title": "New name"}, headers=h).json()
    assert r["tone"] == made[3]["tone"]
    client.delete(f"/api/collections/{made[5]['id']}", headers=h)
    again = client.post("/api/collections", json={"title": "Fresh"}, headers=h).json()
    assert again["tone"] == made[5]["tone"]

    # lists from before colours were kept get one at the next start
    with db.session() as c:
        c.execute("UPDATE collections SET tone = NULL")
    db.init()
    assert len({m["tone"] for m in client.get("/api/collections", headers=h).json()}) == 8


# ---------------------------------------------------------------- Ask Spotlist
class FakeStream:
    def __init__(self, text, stop="end_turn", search=False):
        self.events = []
        if search:
            self.events.append(SimpleNamespace(type="content_block_start", content_block=SimpleNamespace(type="server_tool_use")))
        for i in range(0, len(text), 7):
            self.events.append(SimpleNamespace(type="content_block_delta", delta=SimpleNamespace(type="text_delta", text=text[i:i + 7])))
        self.stop = stop

    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False

    def __iter__(self):
        return iter(self.events)

    def get_final_message(self):
        return SimpleNamespace(stop_reason=self.stop, content=[])


def fake_anthropic(monkeypatch, text, calls, **kw):
    def stream(**params):
        calls.append(params)
        return FakeStream(text, **kw)
    monkeypatch.setattr(chat.anthropic, "Anthropic", lambda: SimpleNamespace(beta=SimpleNamespace(messages=SimpleNamespace(stream=stream))))


def events(r):
    return [json.loads(line[6:]) for line in r.text.splitlines() if line.startswith("data: ")]


def test_library_holds_what_the_post_said(client, monkeypatch):
    h = auth(client)
    reel(monkeypatch, "Best omakase in Indiranagar, ask for the otoro", [("Harima", "restaurant")])
    s = save(client, h, "https://www.instagram.com/reel/sushi/")
    pid = s["places"][0]["id"]
    uid = client.get("/api/me", headers=h).json()["id"]
    lib, total = chat.library(uid)
    assert total == 1
    assert f"[{pid}] Harima | restaurant | Bengaluru, India | at 12.9700,77.5900" in lib
    assert 'caption: "Best omakase in Indiranagar, ask for the otoro"' in lib
    assert "from instagram @eater" in lib and "why: Try Harima" in lib
    assert "lists: Bengaluru Eats" in lib


def test_ask_streams_an_answer_with_place_cards(client, monkeypatch):
    h = auth(client)
    reel(monkeypatch, "Omakase", [("Harima", "restaurant")])
    pid = save(client, h, "https://www.instagram.com/reel/s2/")["places"][0]["id"]
    other = auth(client, "Stranger")
    theirs = client.post("/api/places", json={"name": "Secret Spot", "lat": 1, "lng": 1}, headers=other).json()["id"]
    monkeypatch.setenv("ANTHROPIC_API_KEY", "test")
    calls = []
    fake_anthropic(monkeypatch, f"That's [[{pid}|Harima]] in Indiranagar. Also [[{theirs}|Secret Spot]] and [[999999|Ghost]].",
                   calls, search=True)
    r = client.post("/api/ask", json={"messages": [
        {"role": "assistant", "text": "Hi! Ask me about your saves."},  # a greeting shown in the app: dropped
        {"role": "user", "text": "the sushi place"}, {"role": "user", "text": "I shared last month?"}],
        "lat": 12.97, "lng": 77.64}, headers=h)
    assert r.status_code == 200 and r.headers["content-type"].startswith("text/event-stream")
    ev = events(r)
    assert ev[0] == {"t": "status", "text": "Searching the web"}
    assert "".join(e["text"] for e in ev if e["t"] == "delta").startswith(f"That's [[{pid}|Harima]]")
    assert ev[-1]["t"] == "done" and [p["id"] for p in ev[-1]["places"]] == [pid]  # nobody else's places, no ghosts
    sent = calls[0]
    assert [m["role"] for m in sent["messages"]] == ["user"]
    assert sent["messages"][0]["content"].startswith("<context>Today is ")
    assert "about 12.9700,77.6400" in sent["messages"][0]["content"]
    assert sent["messages"][0]["content"].endswith("the sushi place\n\nI shared last month?")
    assert sent["system"][1]["cache_control"] == {"type": "ephemeral"} and "Harima" in sent["system"][1]["text"]
    assert "Secret Spot" not in sent["system"][1]["text"]
    assert sent["model"] == extract.MODEL and sent["fallbacks"] == "default"


def test_ask_refusal_and_errors_end_the_stream_cleanly(client, monkeypatch):
    h = auth(client)
    monkeypatch.setenv("ANTHROPIC_API_KEY", "test")
    fake_anthropic(monkeypatch, "", [], stop="refusal")
    ev = events(client.post("/api/ask", json={"messages": [{"role": "user", "text": "hi"}]}, headers=h))
    assert ev[-1]["t"] == "error"

    def boom(**p):
        raise RuntimeError("x")
    monkeypatch.setattr(chat.anthropic, "Anthropic", lambda: SimpleNamespace(beta=SimpleNamespace(messages=SimpleNamespace(stream=boom))))
    ev = events(client.post("/api/ask", json={"messages": [{"role": "user", "text": "hi"}]}, headers=h))
    assert ev == [{"t": "error", "message": "That answer didn't come through. Try asking again."}]


def test_ask_limits_and_checks(client, monkeypatch):
    h = auth(client)
    assert client.post("/api/ask", json={"messages": [{"role": "user", "text": "hi"}]}, headers=h).status_code == 503
    monkeypatch.setenv("ANTHROPIC_API_KEY", "test")
    fake_anthropic(monkeypatch, "Sure.", [])
    monkeypatch.setattr(chat, "CHAT_DAILY", 2)
    ask = lambda msgs: client.post("/api/ask", json={"messages": msgs}, headers=h)  # noqa: E731
    assert ask([{"role": "assistant", "text": "hello"}]).status_code == 422  # nothing asked
    assert ask([{"role": "user", "text": "x" * 1600}]).status_code == 422
    assert ask([{"role": "user", "text": "one"}]).status_code == 200
    assert ask([{"role": "user", "text": "two"}]).status_code == 200
    r = ask([{"role": "user", "text": "three"}])
    assert r.status_code == 429 and "2 questions" in r.json()["detail"]


# ---------------------------------------------------------------- saved chats, attachments, follow-ups
def _png(w=40, h=30):
    import io as _io
    from PIL import Image as _Image
    b = _io.BytesIO()
    _Image.new("RGB", (w, h), (200, 80, 40)).save(b, "PNG")
    return b.getvalue()


def test_followup_line_is_hidden_while_streaming_and_split_out():
    full = "Try **Harima**.\n\n[[next: Is it open late? || What else is nearby? || \"Plan my evening\"]]"
    for i in range(len(full) + 1):
        out = chat.shown(full[:i])
        assert "[[n" not in out and "next:" not in out
        assert full.startswith(out)
    assert chat.shown("See [[12|Harima]]") == "See [[12|Harima]]"
    assert chat.shown("See [[1") == "See [[1"
    body, qs = chat.split_followups(full)
    assert body == "Try **Harima**."
    assert qs == ["Is it open late?", "What else is nearby?", "Plan my evening"]
    assert chat.split_followups("No line here.") == ("No line here.", [])


def test_a_chat_is_saved_and_can_be_listed_searched_renamed_and_deleted(client, monkeypatch):
    h = auth(client)
    reel(monkeypatch, "Omakase", [("Harima", "restaurant")])
    pid = save(client, h, "https://www.instagram.com/reel/s9/")["places"][0]["id"]
    monkeypatch.setenv("ANTHROPIC_API_KEY", "test")
    calls = []
    fake_anthropic(monkeypatch, f"Go to [[{pid}|Harima]].\n[[next: Is it open now? || Anything near it?]]", calls)
    ev = events(client.post("/api/ask", json={"text": "  where should I eat sushi tonight?  ", "voice": True}, headers=h))
    assert ev[0]["t"] == "chat" and ev[0]["title"] == "where should I eat sushi tonight?"
    cid = ev[0]["id"]
    streamed = "".join(e["text"] for e in ev if e["t"] == "delta")
    assert "next" not in streamed and streamed.startswith(f"Go to [[{pid}|Harima]]")
    done = ev[-1]
    assert done["t"] == "done" and done["text"] == f"Go to [[{pid}|Harima]]."
    assert done["followups"] == ["Is it open now?", "Anything near it?"]
    assert "They spoke this question." in calls[0]["messages"][-1]["content"]

    # a follow-up in the same chat carries the earlier turns, without the follow-up line
    fake_anthropic(monkeypatch, "It closes at 11.", calls)
    ev = events(client.post("/api/ask", json={"chat_id": cid, "text": "Is it open now?"}, headers=h))
    assert ev[0] == {"t": "chat", "id": cid, "title": "where should I eat sushi tonight?"}
    sent = calls[-1]["messages"]
    assert [m["role"] for m in sent] == ["user", "assistant", "user"]
    assert sent[1]["content"] == f"Go to [[{pid}|Harima]]."
    assert "spoke" not in sent[2]["content"]

    got = client.get(f"/api/chats/{cid}", headers=h).json()
    # each answer says which message it was saved as, so it can be reported straight away
    assert [m["id"] for m in got["messages"]][1::2] == [done["id"], ev[-1]["id"]]
    assert client.post("/api/reports", json={"kind": "answer", "id": done["id"], "reason": "wrong"},
                       headers=h).status_code == 201
    assert [m["role"] for m in got["messages"]] == ["user", "assistant", "user", "assistant"]
    assert got["messages"][0]["voice"] is True and got["messages"][0]["text"] == "where should I eat sushi tonight?"
    assert [p["id"] for p in got["messages"][1]["places"]] == [pid]
    assert got["messages"][1]["followups"] == ["Is it open now?", "Anything near it?"]

    # regenerate replaces the last answer
    fake_anthropic(monkeypatch, "Open till 11pm.", calls)
    ev = events(client.post("/api/ask", json={"chat_id": cid, "regenerate": True}, headers=h))
    assert ev[-1]["text"] == "Open till 11pm."
    msgs = client.get(f"/api/chats/{cid}", headers=h).json()["messages"]
    assert len(msgs) == 4 and msgs[-1]["text"] == "Open till 11pm."
    assert calls[-1]["messages"][-1]["role"] == "user"

    listed = client.get("/api/chats", headers=h).json()
    assert listed[0]["id"] == cid and listed[0]["asked"] == 2 and listed[0]["preview"] == "Open till 11pm."
    assert [c["id"] for c in client.get("/api/chats?q=till 11", headers=h).json()] == [cid]
    assert client.get("/api/chats?q=pizza", headers=h).json() == []
    assert client.get("/api/chats?q=%", headers=h).json() == []  # a literal percent, not a wildcard

    other = auth(client, "Stranger")
    assert client.get(f"/api/chats/{cid}", headers=other).status_code == 404
    assert client.post("/api/ask", json={"chat_id": cid, "text": "hi"}, headers=other).status_code == 404
    assert client.delete(f"/api/chats/{cid}", headers=other).status_code == 404

    r = client.patch(f"/api/chats/{cid}", json={"title": "  Sushi   night ", "pinned": True}, headers=h).json()
    assert r == {"id": cid, "title": "Sushi night", "pinned": True}
    assert client.delete(f"/api/chats/{cid}", headers=h).status_code == 204
    assert client.get("/api/chats", headers=h).json() == []


def test_attachments_go_to_claude_and_stay_private(client, monkeypatch):
    h = auth(client)
    monkeypatch.setenv("ANTHROPIC_API_KEY", "test")
    big = _png(3000, 1000)
    f = client.post("/api/chat/files?name=menu.png", content=big, headers=h).json()
    assert f["kind"] == "image" and f["width"] == 1568 and f["url"].startswith("/m/")
    pdf = b"%PDF-1.4\n1 0 obj << /Type /Pages >> endobj 2 0 obj << /Type /Page >> endobj 3 0 obj << /Type /Page >> endobj"
    d = client.post("/api/chat/files?name=Goa trip.pdf", content=pdf, headers=h).json()
    assert d == {"id": d["id"], "kind": "pdf", "name": "Goa trip.pdf", "size": len(pdf), "pages": 2}
    bad = client.post("/api/chat/files?name=x.txt", content=b"hello", headers=h)
    assert bad.status_code == 422 and "photos, screenshots and PDFs" in bad.json()["detail"]

    calls = []
    fake_anthropic(monkeypatch, "That's a lovely menu.", calls)
    other = auth(client, "Stranger")
    assert client.post("/api/ask", json={"file_ids": [f["id"]]}, headers=other).status_code == 422  # not theirs
    ev = events(client.post("/api/ask", json={"file_ids": [f["id"], d["id"]]}, headers=h))
    assert ev[0]["title"] == "Goa trip.pdf"
    content = calls[0]["messages"][0]["content"]
    assert [b["type"] for b in content] == ["image", "document", "text"]
    assert content[1]["title"] == "Goa trip.pdf" and content[1]["source"]["media_type"] == "application/pdf"
    assert content[2]["text"].endswith("What can you tell me about this?")
    # a file can only be sent once
    assert client.post("/api/ask", json={"file_ids": [f["id"]], "text": "again"}, headers=h).status_code == 422

    cid = ev[0]["id"]
    files = client.get(f"/api/chats/{cid}", headers=h).json()["messages"][0]["files"]
    assert [x["kind"] for x in files] == ["image", "pdf"]
    assert client.get(files[0]["url"]).status_code == 200
    # the PDF is never served on the picture route, even by its token
    with db.session() as c:
        tok = c.execute("SELECT token FROM chat_files WHERE id = ?", (d["id"],)).fetchone()["token"]
    assert client.get(f"/m/{tok}.jpg").status_code == 404

    # deleting the chat deletes the files
    client.delete(f"/api/chats/{cid}", headers=h)
    assert client.get(files[0]["url"]).status_code == 404
    with db.session() as c:
        assert c.execute("SELECT COUNT(*) FROM media WHERE token = ?", (tok,)).fetchone()[0] == 0


def test_only_the_newest_attachments_are_resent(client, monkeypatch):
    h = auth(client)
    monkeypatch.setenv("ANTHROPIC_API_KEY", "test")
    calls = []
    fake_anthropic(monkeypatch, "Nice.", calls)
    cid = None
    for i in range(3):
        ids = [client.post(f"/api/chat/files?name=p{i}{j}.png", content=_png(), headers=h).json()["id"] for j in range(2)]
        body = {"file_ids": ids, "text": f"look {i}"} | ({"chat_id": cid} if cid else {})
        ev = events(client.post("/api/ask", json=body, headers=h))
        cid = ev[0]["id"]
    sent = calls[-1]["messages"]
    images = sum(1 for m in sent if isinstance(m["content"], list) for b in m["content"] if b["type"] == "image")
    assert images == chat.FILES_RESENT
    assert "(Earlier they attached: p00.png, p01.png.)" in sent[0]["content"]


def test_attachment_limits(client, monkeypatch):
    h = auth(client)
    monkeypatch.setattr(chat, "FILES_DAILY", 2)
    assert client.post("/api/chat/files", content=_png(), headers=h).status_code == 201
    assert client.post("/api/chat/files", content=_png(), headers=h).status_code == 201
    r = client.post("/api/chat/files", content=_png(), headers=h)
    assert r.status_code == 422 and "2 files" in r.json()["detail"]
    monkeypatch.setattr(chat, "FILES_DAILY", 100)
    many = b"%PDF-1.4\n" + b"<< /Type /Page >>\n" * 101
    r = client.post("/api/chat/files", content=many, headers=h)
    assert r.status_code == 422 and "101 pages" in r.json()["detail"]


def test_deleting_the_account_deletes_chats_and_files(client, monkeypatch):
    h = auth(client)
    monkeypatch.setenv("ANTHROPIC_API_KEY", "test")
    fake_anthropic(monkeypatch, "Sure.", [])
    f = client.post("/api/chat/files", content=_png(), headers=h).json()
    events(client.post("/api/ask", json={"file_ids": [f["id"]], "text": "what is this"}, headers=h))
    uid = client.get("/api/me", headers=h).json()["id"]
    assert client.delete("/api/me", headers=h).status_code == 204
    with db.session() as c:
        for t in ("chats", "chat_files", "media"):
            assert c.execute(f"SELECT COUNT(*) FROM {t} WHERE user_id = ?", (uid,)).fetchone()[0] == 0


def test_a_stopped_answer_is_kept_as_far_as_it_got(client, monkeypatch):
    h = auth(client)
    monkeypatch.setenv("ANTHROPIC_API_KEY", "test")
    fake_anthropic(monkeypatch, "Start with the ramen place, then walk to the river for sunset.", [])
    uid = client.get("/api/me", headers=h).json()["id"]
    with db.session() as c:
        cid = c.execute("INSERT INTO chats (user_id, title, created_at, updated_at) VALUES (?,?,?,?)",
                        (uid, "t", 1, 1)).lastrowid
        c.execute("INSERT INTO chat_messages (chat_id, role, text, created_at) VALUES (?,?,?,?)", (cid, "user", "plan", 1))
        turns = chat.history(c, cid)
    gen = chat.stream_answer(uid, turns, chat_id=cid)
    got = [json.loads(next(gen)[6:]) for _ in range(3)]
    assert all(e["t"] == "delta" for e in got)
    gen.close()  # the person tapped Stop / left
    msgs = client.get(f"/api/chats/{cid}", headers=h).json()["messages"]
    assert msgs[-1]["role"] == "assistant" and msgs[-1]["stopped"] is True
    assert msgs[-1]["text"] == "".join(e["text"] for e in got).strip()


def test_preview_pictures_use_the_apps_own_colours():
    theme = pathlib.Path(__file__).parents[2] / "app" / "lib" / "theme.dart"
    if not theme.exists():
        pytest.skip("the app isn't checked out next to the server")
    body = theme.read_text().split("const _tones = [", 1)[1].split("];", 1)[0]
    assert invite.TONES == ["#" + c for c in re.findall(r"Color\(0xFF([0-9A-F]{6})\)", body)]


def test_no_picture_or_page_uses_a_gradient_or_glow():
    app = pathlib.Path(invite.__file__).parent
    for f in app.glob("*.py"):
        text = f.read_text().lower()
        assert "gradient(" not in text and "glow" not in text and "image.bilinear" not in text, f.name
