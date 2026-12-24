"""Everything someone saved, as a file they can take anywhere: a spreadsheet (CSV) or a map file (KML), which Google My
Maps, Google Earth and most map apps open. Only their own places, with their own notes."""
import csv
import datetime as dt
import io
import re
from xml.sax.saxutils import escape

KINDS = {"restaurant": "Restaurant", "cafe": "Café", "bar": "Bar", "food": "Food", "attraction": "Sight",
         "nature": "Outdoors", "shopping": "Shopping", "accommodation": "Stay", "event": "Event",
         "activity": "Activity", "other": "Place"}
WORDS = {"loved": "Loved it", "fine": "It was fine", "meh": "Not for me"}
_NOT_XML = re.compile("[^\t\n\r\u0020-\ud7ff\ue000-\ufffd\U00010000-\U0010ffff]")


def rows(c, uid: int) -> list[dict]:
    lists: dict[int, list[str]] = {}
    for r in c.execute("SELECT ci.place_id, k.title FROM collection_items ci JOIN collections k ON k.id = ci.collection_id "
                       "JOIN collection_members m ON m.collection_id = k.id AND m.user_id = ? "
                       "JOIN places p ON p.id = ci.place_id AND p.user_id = ? ORDER BY k.created_at", (uid, uid)):
        lists.setdefault(r["place_id"], []).append(r["title"])
    links: dict[int, str] = {}
    for r in c.execute("SELECT ps.place_id, s.url FROM place_sources ps JOIN sources s ON s.id = ps.source_id "
                       "WHERE s.user_id = ? AND s.url LIKE 'http%' ORDER BY s.created_at", (uid,)):
        links.setdefault(r["place_id"], r["url"])
    out = []
    for p in c.execute("SELECT * FROM places WHERE user_id = ? ORDER BY country, city, name", (uid,)):
        out.append({
            "Name": p["name"], "Kind": KINDS.get(p["type"], "Place"), "City": p["city"] or "", "Country": p["country"] or "",
            "Address": p["address"] or "", "Latitude": p["lat"], "Longitude": p["lng"],
            "Been": "yes" if p["visited"] else "", "Liked": "yes" if p["liked"] else "",
            "How it was": WORDS.get(p["verdict"] or "", ""), "Note": p["note"] or "",
            "Why it was saved": p["summary"] or "", "Lists": ", ".join(lists.get(p["id"], [])),
            "Saved on": dt.datetime.fromtimestamp(p["created_at"], dt.timezone.utc).date().isoformat(),
            "Link": links.get(p["id"], ""),
        })
    return out


COLUMNS = ["Name", "Kind", "City", "Country", "Address", "Latitude", "Longitude", "Been", "Liked", "How it was", "Note",
           "Why it was saved", "Lists", "Saved on", "Link"]


def _cell(v) -> object:
    """Text starting with one of these would run as a formula when the file is opened in a spreadsheet."""
    return "'" + v if isinstance(v, str) and v[:1] in ("=", "+", "-", "@", "\t", "\r") else v


def to_csv(places: list[dict]) -> bytes:
    f = io.StringIO()
    w = csv.DictWriter(f, COLUMNS)
    w.writeheader()
    w.writerows({k: _cell(v) for k, v in p.items()} for p in places)
    return f.getvalue().encode("utf-8-sig")  # the mark at the start makes Excel read accents and emoji properly


def _x(s) -> str:
    return escape(_NOT_XML.sub("", str(s)))


def to_kml(places: list[dict], owner: str) -> bytes:
    marks = []
    for p in places:
        if p["Latitude"] is None or p["Longitude"] is None:
            continue
        about = [p["Note"], p["Why it was saved"], p["Address"], p["Link"]]
        extra = "".join(f'<Data name="{_x(k)}"><value>{_x(p[k])}</value></Data>'
                        for k in ("Kind", "City", "Country", "Been", "Liked", "How it was", "Lists", "Saved on") if p[k])
        marks.append(f"<Placemark><name>{_x(p['Name'])}</name><description>{_x(chr(10).join(a for a in about if a))}</description>"
                     f"<ExtendedData>{extra}</ExtendedData>"
                     f"<Point><coordinates>{p['Longitude']},{p['Latitude']},0</coordinates></Point></Placemark>")
    return ('<?xml version="1.0" encoding="UTF-8"?>\n<kml xmlns="http://www.opengis.net/kml/2.2"><Document>'
            f"<name>{_x(owner)} · Spotlist</name>\n" + "\n".join(marks) + "\n</Document></kml>\n").encode()
