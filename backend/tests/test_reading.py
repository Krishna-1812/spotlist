"""Reading links when things go wrong: outages, restarts, slow maps, repeated shares, limits, covers."""
import io
import json
import os
import tempfile
import threading
import time
from types import SimpleNamespace

os.environ.setdefault("SPOTLIST_DB", os.path.join(tempfile.mkdtemp(), "test.db"))

import anthropic
import httpx
import pytest
from fastapi.testclient import TestClient
from PIL import Image

from app import autolist, db, extract, importer, locate, main, netguard, places, reader, upkeep


@pytest.fixture(autouse=True)
def no_real_services(monkeypatch):
    for k in ("ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "APIFY_TOKEN"):
        monkeypatch.delenv(k, raising=False)


@pytest.fixture()
def client():
    return TestClient(main.app)


def auth(client, name="Asha"):
    r = client.post("/api/auth/register", json={"display_name": name}).json()
    return {"Authorization": f"Bearer {r['token']}"}


def fake_match(name, lat=12.97, lng=77.59, city="Bengaluru", **kw):
    return places.Match(name=name, lat=lat, lng=lng, city=city, country="India", country_code="IN", provider="osm",
                        provider_id=f"node/{abs(hash(name)) % 10**6}", **kw)


def place(name, hint="", type="restaurant"):
    return extract.ExtractedPlace(name=name, type=type, city="Bengaluru", country="India", address_hint=hint, why="",
                                  recommended=[], price_hint="")


def reel(monkeypatch, names, caption="Three great spots", **content):
    """Every post reads as a caption naming these places. Returns the list of links actually read."""
    read = []

    def read_link(url, kind, http):
        read.append(url)
        return extract.Content(caption=caption, author="eater", **content)
    monkeypatch.setattr(extract, "read_link", read_link)
    monkeypatch.setattr(extract, "extract_places", lambda text: extract.Extraction(
        summary="spots", places=[n if isinstance(n, extract.ExtractedPlace) else place(n) for n in names]))
    monkeypatch.setattr(places, "find", lambda name, *a, **k: fake_match(name))
    return read


def share(client, h, url, **kw):
    r = client.post("/api/links", json={"url": url, **kw}, headers=h)
    assert r.status_code == 202, r.text
    return {**client.get(f"/api/links/{r.json()['id']}", headers=h).json(), "already_saved": r.json()["already_saved"]}


def set_source(sid, **cols):
    with db.session() as c:
        c.execute(f"UPDATE sources SET {', '.join(k + ' = ?' for k in cols)} WHERE id = ?", (*cols.values(), sid))


def source(sid):
    with db.session() as c:
        return dict(c.execute("SELECT * FROM sources WHERE id = ?", (sid,)).fetchone())


def api_error(cls, status, message):
    req = httpx.Request("POST", "https://api.anthropic.com/v1/messages")
    return cls(message, response=httpx.Response(status, request=req), body=None)


NO_CREDIT = "Your credit balance is too low to access the Anthropic API. Please go to Plans & Billing."


def claude(monkeypatch, answer):
    """The API answers every request with this: an exception, or a parsed result."""
    calls = []

    def reply(**kw):
        calls.append(kw)
        a = answer() if callable(answer) else answer
        if isinstance(a, Exception):
            raise a
        return SimpleNamespace(stop_reason="end_turn", parsed_output=a, usage=None, content=[])
    messages = SimpleNamespace(parse=reply, create=reply)
    monkeypatch.setenv("ANTHROPIC_API_KEY", "test")
    monkeypatch.setattr(extract.anthropic, "Anthropic", lambda: SimpleNamespace(
        beta=SimpleNamespace(messages=messages), messages=messages))
    return calls


# ------------------------------------------------------------------ outages
def test_out_of_credit_keeps_the_link_and_shows_in_health(client, monkeypatch, caplog):
    h = auth(client)
    monkeypatch.setattr(extract, "read_link", lambda *a: extract.Content(caption="Best dosa: Vidyarthi Bhavan"))
    monkeypatch.setattr(places, "find", lambda name, *a, **k: fake_match(name))
    monkeypatch.setattr(autolist, "choose", lambda *a: None)
    calls = claude(monkeypatch, api_error(anthropic.BadRequestError, 400, NO_CREDIT))
    assert client.get("/api/health").json()["ai_problem"] is None

    s1 = share(client, h, "https://www.instagram.com/reel/Cred1/")
    s2 = share(client, h, "https://www.instagram.com/reel/Cred2/")
    assert (s1["status"], s1["retrying"], s1["error"]) == ("failed", True, extract.WAIT_MESSAGE)
    assert s1["caption"] == "Best dosa: Vidyarthi Bhavan"
    health = client.get("/api/health").json()
    assert (health["ok"], health["ai"], health["ai_problem"]) == (True, False, "credit")
    assert len([r for r in caplog.records if r.levelname == "ERROR"]) == 1  # said once, not for every link
    assert "test" not in caplog.text.split("Reading is down")[1][:80]

    # still down: the first try says so and the others aren't even attempted
    set_source(s1["id"], retry_at=db.now() - 1)
    set_source(s2["id"], retry_at=db.now() - 1)
    n = len(calls)
    assert reader.retry_waiting(main.process_source) == 1
    assert len(calls) == n + 1

    # topped up: both are read, oldest first, and health clears by itself
    done = []
    claude(monkeypatch, lambda: extract.Extraction(summary="dosa", places=[place("Vidyarthi Bhavan")]))
    set_source(s1["id"], retry_at=db.now() - 1)
    set_source(s2["id"], retry_at=db.now() - 1)

    def watched(sid, **k):
        done.append(sid)
        return main.process_source(sid, **k)
    assert reader.retry_waiting(watched) == 2 and done == [s1["id"], s2["id"]]
    s = client.get(f"/api/links/{s1['id']}", headers=h).json()
    assert (s["status"], s["retrying"], s["error"], len(s["places"])) == ("done", False, None, 1)
    health = client.get("/api/health").json()
    assert (health["ai"], health["ai_problem"]) == (True, None)


@pytest.mark.parametrize("cls,status,message,problem", [
    (anthropic.AuthenticationError, 401, "invalid x-api-key", "auth"),
    (anthropic.PermissionDeniedError, 403, "not allowed", "auth"),
    (anthropic.BadRequestError, 400, NO_CREDIT, "credit"),
    (anthropic.BadRequestError, 400, "messages: something else", None),
    (anthropic.RateLimitError, 429, "slow down", None),
    (anthropic.InternalServerError, 529, "overloaded", None),
])
def test_which_failures_count_as_an_outage(cls, status, message, problem):
    e = api_error(cls, status, message)
    assert extract.note_failure(e) == problem and extract.ai_problem() == problem
    extract.note_success()
    assert extract.ai_problem() is None


def test_a_busy_minute_is_retried_but_a_refused_post_is_not(client, monkeypatch):
    h = auth(client)
    monkeypatch.setattr(extract, "read_link", lambda *a: extract.Content(caption="x"))
    claude(monkeypatch, api_error(anthropic.InternalServerError, 529, "overloaded"))
    s = share(client, h, "https://www.instagram.com/reel/Busy1/")
    assert (s["status"], s["retrying"]) == ("failed", True)
    claude(monkeypatch, api_error(anthropic.BadRequestError, 400, "messages.0: too long"))
    s = share(client, h, "https://www.instagram.com/reel/Busy2/")
    assert (s["status"], s["retrying"]) == ("failed", False)
    for word in ("AI", "Claude", "model"):
        assert word not in s["error"] and word not in extract.WAIT_MESSAGE


def test_without_a_key_links_wait_and_maps_links_still_work(client, monkeypatch):
    h = auth(client)
    monkeypatch.setattr(extract, "read_link", lambda *a: extract.Content(caption="x"))
    assert share(client, h, "https://www.instagram.com/reel/NoKey/")["retrying"]
    monkeypatch.setattr(places, "find", lambda name, *a, **k: fake_match(name, 12.9791, 77.6408))
    s = share(client, h, "https://www.google.com/maps/place/Toit/data=!3d12.9791!4d77.6408")
    assert s["status"] == "done"


def test_probe_ends_an_outage_when_nothing_is_waiting(monkeypatch):
    extract._problem = "credit"
    claude(monkeypatch, api_error(anthropic.BadRequestError, 400, NO_CREDIT))
    assert extract.check_again() is False and extract.ai_problem() == "credit"
    claude(monkeypatch, None)
    assert extract.check_again() is True and extract.ai_problem() is None


def test_retries_slow_down_and_end_after_a_week(client, monkeypatch):
    now = 1_000_000.0
    assert reader.next_try(now, now) == now + 300
    assert reader.next_try(now - 7200, now) == now + 3600
    assert reader.next_try(now - 3 * 86400, now) == now + 6 * 3600
    assert reader.next_try(now - 7 * 86400, now) is None
    h = auth(client)
    monkeypatch.setattr(extract, "read_link", lambda *a: extract.Content(caption="x"))
    s = share(client, h, "https://www.instagram.com/reel/Week/")  # no key: waits
    set_source(s["id"], retry_since=db.now() - 8 * 86400, retry_at=db.now() - 1)
    reader.retry_waiting(main.process_source)
    s = client.get(f"/api/links/{s['id']}", headers=h).json()
    assert (s["status"], s["retrying"], s["error"]) == ("failed", False, reader.GAVE_UP)


def test_no_background_threads_when_the_worker_is_off(monkeypatch):
    monkeypatch.setattr(reader.threading, "Thread", lambda *a, **k: pytest.fail("started a thread"))
    reader.start(main.process_source)


def test_waiting_import_items_stay_queued_during_an_outage(client, monkeypatch):
    h = auth(client)
    with db.session() as c:  # other tests share this database
        c.execute("DELETE FROM sources WHERE status = 'queued'")
    reel(monkeypatch, ["Toit"])
    text = "https://www.instagram.com/reel/Q1/ https://www.instagram.com/reel/Q2/"
    imp = client.post("/api/imports/links", json={"text": text}, headers=h).json()
    client.post(f"/api/imports/{imp['id']}/start", headers=h)
    extract._problem = "credit"
    assert importer.drain(main.process_source) == 0
    assert client.get(f"/api/imports/{imp['id']}", headers=h).json()["queued"] == 2
    extract._problem = None
    assert importer.drain(main.process_source) == 2


# ------------------------------------------------------------------ cut off halfway
def stuck(client, h, monkeypatch, url, **cols):
    """A link whose reading was cut off by a restart."""
    with monkeypatch.context() as m:
        m.setattr(main, "process_source", lambda *a, **k: None)
        r = client.post("/api/links", json={"url": url, "text": cols.pop("text", "")}, headers=h).json()
    if cols:
        set_source(r["id"], **cols)
    return r["id"]


def test_restart_reads_cut_off_links_again_with_the_typed_text(client, monkeypatch):
    h = auth(client)
    seen = []
    with db.session() as c:  # other tests share this database
        c.execute("DELETE FROM sources WHERE status = 'processing'")
    reel(monkeypatch, ["Toit"])
    fresh = stuck(client, h, monkeypatch, "https://www.instagram.com/reel/Cut1/", text="It's Toit in Indiranagar")
    old = stuck(client, h, monkeypatch, "https://www.instagram.com/reel/Cut2/", started_at=db.now() - 3 * 86400,
                created_at=db.now() - 3 * 86400)
    twice = stuck(client, h, monkeypatch, "https://www.instagram.com/reel/Cut3/", resumed=1)
    monkeypatch.setattr(extract, "extract_places", lambda text: seen.append(text) or extract.Extraction(
        summary="", places=[place("Toit")]))
    reader.resume(main.process_source)
    get = lambda i: client.get(f"/api/links/{i}", headers=h).json()
    assert get(fresh)["status"] == "done" and source(fresh)["resumed"] == 1
    assert len(seen) == 1 and "It's Toit in Indiranagar" in seen[0]
    for sid in (old, twice):
        assert (get(sid)["status"], get(sid)["error"], get(sid)["retrying"]) == ("failed", reader.INTERRUPTED, False)
    # a second restart in the middle of the same link doesn't start it a third time
    set_source(fresh, status="processing")
    with db.session() as c:
        c.execute("DELETE FROM place_sources WHERE source_id = ?", (fresh,))
    reader.resume(main.process_source)
    assert get(fresh)["status"] == "failed" and len(seen) == 1


def test_sharing_a_dead_link_again_reads_it(client, monkeypatch):
    h = auth(client)
    read = reel(monkeypatch, ["Toit"])
    sid = stuck(client, h, monkeypatch, "https://www.instagram.com/reel/Dead/")
    r = client.post("/api/links", json={"url": "https://www.instagram.com/reel/Dead/"}, headers=h).json()
    assert (r["id"], r["status"], read) == (sid, "processing", [])  # a minute old: still being read
    set_source(sid, started_at=db.now() - 700)
    s = share(client, h, "https://www.instagram.com/reel/Dead/?igsh=abc")
    assert (s["id"], s["status"], len(read)) == (sid, "done", 1)


# ------------------------------------------------------------------ sharing the same link again
def test_resharing_reads_again_into_the_same_row(client, monkeypatch):
    h = auth(client)
    read = reel(monkeypatch, ["Toit"])
    url = "https://www.instagram.com/reel/Again/"
    s = share(client, h, url)
    assert share(client, h, url)["already_saved"] is True and len(read) == 1
    # its only place was deleted: sharing it again brings it back, in the same row
    client.delete(f"/api/places/{s['places'][0]['id']}", headers=h)
    again = share(client, h, url)
    assert (again["id"], again["already_saved"], [p["name"] for p in again["places"]]) == (s["id"], False, ["Toit"])
    # an earlier failure is read again in its own row too
    reel(monkeypatch, [])
    f = share(client, h, "https://www.instagram.com/reel/Fail/")
    assert f["status"] == "failed"
    reel(monkeypatch, ["Truffles"])
    ok = share(client, h, "https://www.instagram.com/reel/Fail/")
    assert (ok["id"], ok["status"], ok["error"]) == (f["id"], "done", None)
    assert len(client.get("/api/links", headers=h).json()) == 2


def test_typed_text_on_a_saved_link_never_loses_its_places(client, monkeypatch):
    h = auth(client)
    reel(monkeypatch, ["Toit"])
    s = share(client, h, "https://www.instagram.com/reel/Keep/")
    reel(monkeypatch, [])
    again = share(client, h, "https://www.instagram.com/reel/Keep/", text="what about dessert?")
    assert (again["id"], again["status"], [p["name"] for p in again["places"]]) == (s["id"], "done", ["Toit"])


def test_link_limits_survive_deleting_and_resharing(client, monkeypatch):
    monkeypatch.setattr(main, "LINKS_DAILY", 3)
    reel(monkeypatch, [])
    h = auth(client)
    s = share(client, h, "https://example.com/a")
    client.delete(f"/api/links/{s['id']}", headers=h)
    share(client, h, "https://example.com/a")
    share(client, h, "https://example.com/a")  # read again in the same row
    r = client.post("/api/links", json={"url": "https://example.com/a"}, headers=h)
    assert r.status_code == 429 and "3 links" in r.json()["detail"]


def test_everyone_together_has_a_link_limit_but_not_for_maps(client, monkeypatch):
    reel(monkeypatch, ["Toit"])
    with db.session() as c:
        used = c.execute("SELECT COUNT(*) FROM rate_events WHERE kind = 'link' AND key = 'everyone'").fetchone()[0]
    monkeypatch.setattr(main, "LINKS_DAILY_ALL", used + 1)
    h = auth(client)
    share(client, h, "https://example.com/all1")
    r = client.post("/api/links", json={"url": "https://example.com/all2"}, headers=auth(client, "Ben"))
    assert r.status_code == 429 and "tomorrow" in r.json()["detail"]
    monkeypatch.setattr(places, "find", lambda name, *a, **k: fake_match(name, 12.9791, 77.6408))
    assert share(client, h, "https://www.google.com/maps/place/Toit/data=!3d12.9791!4d77.6408")["status"] == "done"


def test_deep_search_limit_survives_deleting_the_link(client, monkeypatch):
    monkeypatch.setenv("APIFY_TOKEN", "apify_api_test")
    monkeypatch.setattr(main, "DIG_DAILY", 1)
    monkeypatch.setattr(extract, "read_link", lambda *a: extract.Content(caption="Comment 'loc' for the place"))
    monkeypatch.setattr(extract, "extract_places", lambda t: extract.Extraction(summary="", places=[], unnamed_place=True))
    paid = []
    monkeypatch.setattr(locate, "fetch_instagram_comments", lambda *a, **k: paid.append(1) or [])
    h = auth(client)
    for _ in range(3):
        s = share(client, h, "https://www.instagram.com/reel/DigDel/")
        client.delete(f"/api/links/{s['id']}", headers=h)
    assert paid == [1]


# ------------------------------------------------------------------ the map search
def test_one_failed_lookup_loses_one_place_not_the_save(client, monkeypatch):
    h = auth(client)
    reel(monkeypatch, ["Toit", "Slow Cafe", "Nowhere Cafe", "Truffles"])

    def find(name, *a, **k):
        if name == "Slow Cafe":
            raise httpx.ReadTimeout("slow")
        return None if name == "Nowhere Cafe" else fake_match(name)
    monkeypatch.setattr(places, "find", find)
    s = share(client, h, "https://www.instagram.com/reel/Slow/")
    assert s["status"] == "done" and {p["name"] for p in s["places"]} == {"Toit", "Truffles"}
    assert s["missed"] == ["Slow Cafe", "Nowhere Cafe"]


def test_map_search_down_keeps_the_link_for_later(client, monkeypatch):
    h = auth(client)
    monkeypatch.setenv("APIFY_TOKEN", "apify_api_test")
    monkeypatch.setattr(locate, "fetch_instagram_comments", lambda *a, **k: pytest.fail("paid to dig for a named place"))
    reel(monkeypatch, ["Toit"])

    def down(*a, **k):
        raise httpx.ConnectError("down")
    monkeypatch.setattr(places, "find", down)
    s = share(client, h, "https://www.instagram.com/reel/MapDown/")
    assert (s["status"], s["retrying"], s["error"], s["missed"]) == ("failed", True, main.MAP_DOWN, ["Toit"])
    monkeypatch.setattr(places, "find", lambda name, *a, **k: fake_match(name))
    set_source(s["id"], retry_at=db.now() - 1)
    assert reader.retry_waiting(main.process_source) == 1
    s = client.get(f"/api/links/{s['id']}", headers=h).json()
    assert (s["status"], s["missed"], s["retrying"]) == ("done", [], False)


def test_a_place_not_on_the_map_is_pinned_only_at_a_real_address(client, monkeypatch):
    h = auth(client)
    reel(monkeypatch, [place("Raju Stall", "Indiranagar"), place("Ravi Stall", "80 Feet Road, Koramangala")])
    monkeypatch.setattr(places, "find", lambda *a, **k: None)
    monkeypatch.setattr(places, "pin_address", lambda addr, *a: (fake_match("80 Feet Road"), "80 Feet Road"))
    s = share(client, h, "https://www.instagram.com/reel/Stalls/")
    assert [p["name"] for p in s["places"]] == ["Ravi Stall"] and s["missed"] == ["Raju Stall"]
    ev = s["places"][0]["evidence"]
    assert (ev["approximate"], ev["pinned_at"]) == (True, "80 Feet Road")


# ------------------------------------------------------------------ covers
def jpeg(w=1400, h=2000):
    out = io.BytesIO()
    Image.new("RGB", (w, h), (200, 120, 40)).save(out, "JPEG")
    return out.getvalue()


def test_the_cover_is_kept_small_and_goes_with_the_link(client, monkeypatch):
    h = auth(client)
    reel(monkeypatch, ["Toit"], thumbnail_url="https://scontent.cdninstagram.com/x.jpg")
    monkeypatch.setattr(extract, "fetch_image", lambda http, url: ("image/jpeg", jpeg()) if url else None)
    s = share(client, h, "https://www.instagram.com/reel/Cover/")
    assert s["thumbnail_url"].startswith("http://testserver/m/")
    assert s["places"][0]["photo"] == s["thumbnail_url"]
    r = client.get(s["thumbnail_url"])
    im = Image.open(io.BytesIO(r.content))
    assert r.status_code == 200 and im.format == "JPEG" and im.size == (720, 1029)
    assert client.get("/api/places", headers=h).json()[0]["photo"] == s["thumbnail_url"]
    # read again: the new copy replaces the old one
    client.delete(f"/api/places/{s['places'][0]['id']}", headers=h)
    new = share(client, h, "https://www.instagram.com/reel/Cover/")
    assert client.get(s["thumbnail_url"]).status_code == 404 and client.get(new["thumbnail_url"]).status_code == 200
    client.delete(f"/api/links/{new['id']}", headers=h)
    assert client.get(new["thumbnail_url"]).status_code == 404


def test_a_cover_that_cannot_be_had_never_blocks_the_save(client, monkeypatch):
    h = auth(client)
    reel(monkeypatch, ["Toit"], thumbnail_url="https://blog.example.com/x.jpg")
    monkeypatch.setattr(extract, "fetch_image", lambda http, url: ("image/jpeg", b"not a picture"))
    s = share(client, h, "https://blog.example.com/post")
    assert (s["status"], s["thumbnail_url"]) == ("done", "https://blog.example.com/x.jpg")


def test_only_posts_about_one_or_two_places_give_a_photo(client, monkeypatch):
    h = auth(client)
    monkeypatch.setattr(extract, "fetch_image", lambda http, url: ("image/jpeg", jpeg(300, 300)) if url else None)
    reel(monkeypatch, ["A Cafe", "B Cafe", "C Cafe"], thumbnail_url="https://x.example/1.jpg")
    s = share(client, h, "https://www.instagram.com/reel/Many/")
    assert [p["photo"] for p in s["places"]] == ["", "", ""]


def test_pictures_are_checked_and_capped():
    def web(request):
        if request.url.path == "/big.jpg":
            return httpx.Response(200, headers={"content-type": "image/jpeg"}, content=b"x" * (extract.MAX_IMAGE_BYTES + 5))
        if request.url.path == "/page":
            return httpx.Response(200, headers={"content-type": "text/html"}, content=b"<html>")
        return httpx.Response(200, headers={"content-type": "image/jpeg"}, content=b"ok")
    with httpx.Client(transport=httpx.MockTransport(web)) as http:
        assert extract.fetch_image(http, "https://a.example/x.jpg") == ("image/jpeg", b"ok")
        for bad in ("https://a.example/big.jpg", "https://a.example/page", "", "ftp://x"):
            assert extract.fetch_image(http, bad) is None


def test_covers_go_through_the_address_guard():
    with httpx.Client(event_hooks={"request": [netguard.guard]}) as http:
        assert extract.fetch_image(http, "http://127.0.0.1:8787/x.jpg") is None


# ------------------------------------------------------------------ downloading pages
def test_pages_are_cut_off_at_a_size_and_a_time(monkeypatch):
    sent = []

    class Endless(httpx.SyncByteStream):
        def __iter__(self):
            while True:
                sent.append(1)
                yield b"a" * 100_000

    def web(request):
        return httpx.Response(200, headers={"content-type": "text/html"}, stream=Endless())
    with httpx.Client(transport=httpx.MockTransport(web)) as http:
        status, body, _h, _u = extract.fetch(http, "https://a.example/")
        assert (status, len(body)) == (200, extract.MAX_PAGE_BYTES) and len(sent) < 40
        with pytest.raises(httpx.ReadTimeout):
            extract.fetch(http, "https://a.example/", max_bytes=10**12, seconds=0.05)


def test_a_site_that_is_down_is_tried_again_and_a_bad_address_is_not(client, monkeypatch):
    h = auth(client)
    codes = {"code": 503}
    real = httpx.Client

    def web(request):
        return httpx.Response(codes["code"], text="no")
    monkeypatch.setattr(main.httpx, "Client", lambda **k: real(transport=httpx.MockTransport(web)))
    s = share(client, h, "https://blog.example.com/down")
    assert (s["status"], s["retrying"]) == ("failed", True) and "isn't answering" in s["error"]
    codes["code"] = 404
    s = share(client, h, "https://blog.example.com/gone")
    assert (s["status"], s["retrying"]) == ("failed", False)


def test_private_addresses_are_refused_for_good(client):
    s = share(client, auth(client), "http://127.0.0.1:9/x")
    assert (s["status"], s["retrying"]) == ("failed", False)


# ------------------------------------------------------------------ what a post says
class Web:
    """A client that serves these pages by the start of their address, and follows `moved`."""

    def __init__(self, pages, moved=None):
        self.pages, self.moved = pages, moved or {}

    def get(self, url, headers=None, params=None, **k):
        url = self.moved.get(url, url)
        text = next((t for u, t in self.pages.items() if url.startswith(u)), None)
        return SimpleNamespace(status_code=404 if text is None else 200, text=text or "", url=url,
                               json=lambda: json.loads(text or "{}"))


def test_whole_youtube_description_is_read():
    more = 'Five spots\n1. "Toit"\n2. Truffles \\u0026 more\nChapters: 0:00 Intro'
    page = ('<meta property="og:description" content="Five spots..."><script>var x = {"videoDetails":{"title":"t",'
            f'"shortDescription":{json.dumps(more)},"isCrawlable":true}}</script>')
    web = Web({"https://www.youtube.com/watch": page, "https://www.youtube.com/oembed": '{"title": "Bengaluru food"}'})
    c = extract.read_link("https://www.youtube.com/watch?v=abc", "youtube", web)
    assert (c.title, c.caption) == ("Bengaluru food", more)
    # a new layout one day: the short one from the page's tags
    web.pages["https://www.youtube.com/watch"] = page.replace("shortDescription", "somethingElse")
    assert extract.read_link("https://www.youtube.com/watch?v=abc", "youtube", web).caption == "Five spots..."
    assert extract.youtube_description('"shortDescription":{broken') == ""


def tiktok_page(item):
    return ('<script id="__UNIVERSAL_DATA_FOR_REHYDRATION__" type="application/json">'
            + json.dumps({"__DEFAULT_SCOPE__": {"webapp.video-detail": {"itemInfo": {"itemStruct": item}}}}) + "</script>")


def test_tiktok_words_on_screen_tagged_place_and_captions_are_read():
    item = {"desc": "Best noodles in town", "author": {"uniqueId": "noods"},
            "stickersOnItem": [{"stickerText": ["Jeh O Chula", "open till late"]}],
            "poi": {"name": "Jeh O Chula", "address": "113 Banthat Thong Rd", "city": "Bangkok"},
            "video": {"originCover": "https://p16.example/c.jpg", "subtitleInfos": [
                {"Url": "https://v.example/en.vtt", "Format": "webvtt", "Source": "ASR", "LanguageCodeName": "eng-US"}]}}
    web = Web({"https://www.tiktok.com/@noods/video/1": tiktok_page(item),
               "https://v.example/en.vtt": "WEBVTT\n\n00:00.000 --> 00:02.000\nget the tom yum mama\n"})
    c = extract.read_link("https://www.tiktok.com/@noods/video/1", "tiktok", web)
    prompt = extract.content_to_prompt("tiktok", "u", c)
    for bit in ("Caption: Best noodles in town", "Jeh O Chula / open till late", "113 Banthat Thong Rd", "get the tom yum mama"):
        assert bit in prompt
    assert (c.author, c.thumbnail_url) == ("noods", "https://p16.example/c.jpg")


@pytest.mark.parametrize("item", [
    {}, [], None, {"desc": 5, "stickersOnItem": "x", "poi": "y", "video": []},
    {"desc": "ok", "stickersOnItem": [None, {"stickerText": [None, 3]}], "video": {"subtitleInfos": [None, {}]}}])
def test_a_new_tiktok_layout_falls_back_to_the_caption(item):
    web = Web({"https://www.tiktok.com/oembed": '{"title": "Noodles", "author_name": "n"}',
               "https://www.tiktok.com/@n/video/1": tiktok_page(item)})
    assert extract.read_link("https://www.tiktok.com/@n/video/1", "tiktok", web).caption in ("Noodles", "ok")


def test_instagram_captions_survive_apostrophes():
    page = ('<meta property="og:description" content="1 likes, 2 comments - eater on May 1, 2026: '
            '&quot;Brahmin\'s Coffee Bar isn\'t new&quot;. ">')
    c = extract.read_link("https://www.instagram.com/reel/A/", "instagram", Web({"https://www.instagram.com/": page}))
    assert (c.caption, c.author) == ("Brahmin's Coffee Bar isn't new", "eater")


# ------------------------------------------------------------------ share links
def test_instagram_share_links_are_followed_to_the_post(client, monkeypatch):
    short = "https://www.instagram.com/share/reel/BAxYz_1"
    assert extract.normalize_url(short + "/?igsh=1") == short + "/"
    assert extract.normalize_url("https://www.instagram.com/share/BAxYz") == "https://www.instagram.com/share/BAxYz/"
    page = '<meta property="og:description" content="caption">'
    web = Web({"https://www.instagram.com/reel/Real1/": page},
              {short + "/": "https://www.instagram.com/reel/Real1/?utm_source=x"})
    c = extract.read_link(short + "/", "instagram", web)
    assert c.url == "https://www.instagram.com/reel/Real1/"

    h = auth(client)
    read = reel(monkeypatch, ["Toit"], url="https://www.instagram.com/reel/Real1/")
    s = share(client, h, short)
    assert s["url"] == "https://www.instagram.com/reel/Real1/"
    # both the short and the long link now count as the same save
    for again in (short, "https://www.instagram.com/reel/Real1/?igsh=2"):
        assert (share(client, h, again)["id"], len(read)) == (s["id"], 1)


# ------------------------------------------------------------------ the reader threads
def test_reading_has_its_own_threads_and_one_person_cannot_take_them_all(monkeypatch):
    monkeypatch.setattr(reader, "READERS", 3)
    monkeypatch.setattr(reader, "PER_PERSON", 2)
    gate, lock = threading.Event(), threading.Lock()
    now, most, done, who = {1: 0, 2: 0}, {1: 0, 2: 0}, [], set()

    def job(uid, i):
        def run():
            with lock:
                now[uid] += 1
                most[uid] = max(most[uid], now[uid])
                who.add(threading.current_thread().name)
            if uid == 1:
                gate.wait(5)
            with lock:
                now[uid] -= 1
                done.append((uid, i))
        return run
    began = time.monotonic()
    for i in range(5):
        reader.submit(1, 910_000 + i, job(1, i))
    reader.submit(2, 920_000, job(2, 0))
    assert time.monotonic() - began < 1  # sharing never waits for reading
    end = time.monotonic() + 5
    while (2, 0) not in done and time.monotonic() < end:
        time.sleep(0.01)
    assert done == [(2, 0)] and reader.busy(910_000)  # the second person got through while the first one's were stuck
    gate.set()
    while len(done) < 6 and time.monotonic() < end:
        time.sleep(0.01)
    assert len(done) == 6 and most[1] == 2 and all(n.startswith("reader-") for n in who)
    while reader.busy(910_004) and time.monotonic() < end:
        time.sleep(0.01)
    assert not reader.busy(910_004)


# ------------------------------------------------------------------ imports with no allowance left
def test_import_with_no_allowance_left_waits_instead_of_staying_a_preview(client, monkeypatch):
    h = auth(client)
    reel(monkeypatch, ["Toit"])
    monkeypatch.setattr(importer, "IMPORT_DAILY", 0)
    imp = client.post("/api/imports/links", json={"text": "https://www.instagram.com/reel/W1/"}, headers=h).json()
    r = client.post(f"/api/imports/{imp['id']}/start", headers=h)
    assert r.status_code == 200 and (r.json()["status"], r.json()["staged"]) == ("paused", 1)
    # the next import leaves it alone
    other = client.post("/api/imports/links", json={"text": "https://www.instagram.com/reel/W2/"}, headers=h).json()
    assert client.get(f"/api/imports/{imp['id']}", headers=h).json()["staged"] == 1 and other["id"] != imp["id"]
    # already waiting and still nothing left: says so
    r = client.post(f"/api/imports/{imp['id']}/start", headers=h)
    assert r.status_code == 429 and "tomorrow" in r.json()["detail"]
    monkeypatch.setattr(importer, "IMPORT_DAILY", 10)
    r = client.post(f"/api/imports/{imp['id']}/start", headers=h)
    assert (r.status_code, r.json()["status"], r.json()["queued"]) == (200, "running", 1)


# ------------------------------------------------------------------ tidying up
def test_tidy_drops_what_we_said_we_do_not_keep(client, monkeypatch):
    h = auth(client)
    reel(monkeypatch, ["Toit"], thumbnail_url="https://x.example/1.jpg")
    monkeypatch.setattr(extract, "fetch_image", lambda http, url: ("image/jpeg", jpeg(300, 300)))
    s = share(client, h, "https://www.instagram.com/reel/Tidy/")
    uid = client.get("/api/me", headers=h).json()["id"]
    long_ago = db.now() - 2 * 86400
    with db.session() as c:
        c.execute("INSERT INTO rate_events (kind, key, at) VALUES ('login', 'x', ?)", (long_ago,))
        c.execute("INSERT INTO media (token, user_id, mime, data, created_at) VALUES ('orphan', ?, 'image/jpeg', 'x', ?)",
                  (uid, long_ago))
        c.execute("UPDATE media SET created_at = ? WHERE user_id = ?", (long_ago, uid))
    f = client.post("/api/chat/files?name=a.jpg", content=jpeg(100, 100), headers=h).json()
    with db.session() as c:
        c.execute("UPDATE chat_files SET created_at = ? WHERE id = ?", (long_ago, f["id"]))
    upkeep.tidy()
    with db.session() as c:
        assert c.execute("SELECT COUNT(*) FROM rate_events WHERE at < ?", (db.now() - 86400,)).fetchone()[0] == 0
        assert not c.execute("SELECT 1 FROM media WHERE token = 'orphan'").fetchone()
        assert not c.execute("SELECT 1 FROM chat_files WHERE id = ?", (f["id"],)).fetchone()
    assert client.get(s["thumbnail_url"]).status_code == 200  # a cover in use stays


# ------------------------------------------------------------------ reading only in ways the sites offer to apps
def test_official_reading_never_opens_a_post_in_disguise(monkeypatch):
    asked = []

    def web(request):
        asked.append((request.url.host, request.url.path, request.headers["user-agent"]))
        if request.url.path == "/oembed":
            return httpx.Response(200, json={"title": "Dosa at Vidyarthi Bhavan", "author_name": "eater"})
        return httpx.Response(200, text='<meta property="og:title" content="Ten cafes">')
    monkeypatch.setenv("SPOTLIST_READING", "official")
    monkeypatch.setenv("APIFY_TOKEN", "x")
    assert not locate.comments_available()
    with httpx.Client(transport=httpx.MockTransport(web)) as http:
        with pytest.raises(extract.ExtractError, match="Paste the caption"):
            extract.read_link("https://www.instagram.com/reel/ABC/", "instagram", http)
        assert asked == []
        for kind, url in (("tiktok", "https://www.tiktok.com/@a/video/1"), ("youtube", "https://youtu.be/abc")):
            c = extract.read_link(url, kind, http)
            assert "Vidyarthi Bhavan" in (c.caption + c.title)
        assert {path for _, path, _ in asked} == {"/oembed"}
        asked.clear()
        assert extract.read_link("https://blog.example/cafes", "web", http).title == "Ten cafes"
        assert [ua for _, _, ua in asked] == [extract.APP_UA]


def test_official_reading_still_reads_a_pasted_instagram_caption(client, monkeypatch):
    monkeypatch.setenv("SPOTLIST_READING", "official")
    monkeypatch.setenv("ANTHROPIC_API_KEY", "test")
    monkeypatch.setattr(extract, "extract_places", lambda text: extract.Extraction(summary="", places=[place("CTR")]))
    monkeypatch.setattr(places, "find", lambda name, *a, **k: fake_match(name))
    monkeypatch.setattr(autolist, "choose", lambda *a: None)
    h = auth(client)
    alone = share(client, h, "https://www.instagram.com/reel/AAA111/")
    assert alone["status"] == "failed" and "Paste the caption" in alone["error"]
    helped = share(client, h, "https://www.instagram.com/reel/BBB222/", text="Best dosa at CTR, Malleswaram")
    assert [p["name"] for p in helped["places"]] == ["CTR"]
