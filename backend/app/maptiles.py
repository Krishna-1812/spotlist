"""Where the app's map tiles come from. Set these on the server to move the app to a styled map provider without
an app update; the app picks them up at its next launch.

SPOTLIST_TILES_URL          a tile URL template with {z}, {x} and {y}, plus {r} where the provider has sharp tiles
                            for high-density screens ("@2x"), e.g.
                            https://api.maptiler.com/maps/dataviz/{z}/{x}/{y}{r}.png?key=...
SPOTLIST_TILES_URL_DARK     the provider's dark style, for the app's dark mode. Without it, dark mode darkens the
                            light style itself.
SPOTLIST_TILES_ATTRIBUTION  the credit the provider asks for, e.g. "© MapTiler © OpenStreetMap contributors"

A key in the URL reaches every phone that shows the map, as with any map provider: restrict it to the app in the
provider's dashboard. Without these settings the app uses OpenStreetMap's own tiles, recoloured to its palette.
"""

import os
from urllib.parse import urlparse

OSM = "https://tile.openstreetmap.org/{z}/{x}/{y}.png"
OSM_CREDIT = "© OpenStreetMap contributors"


def _template(raw: str) -> str | None:
    """A usable https tile template, or None."""
    url = raw.strip()
    u = urlparse(url)
    if u.scheme != "https" or not u.netloc or not all(p in url for p in ("{z}", "{x}", "{y}")):
        return None
    return url


def tiles() -> dict:
    """The tiles for each theme, and whether each is the provider's own style (which the app leaves alone)."""
    light = _template(os.environ.get("SPOTLIST_TILES_URL", ""))
    if light is None:
        return {"url": OSM, "url_dark": OSM, "attribution": OSM_CREDIT, "styled": False, "styled_dark": False}
    dark = _template(os.environ.get("SPOTLIST_TILES_URL_DARK", ""))
    credit = os.environ.get("SPOTLIST_TILES_ATTRIBUTION", "").strip()[:160] or OSM_CREDIT
    return {"url": light, "url_dark": dark or light, "attribution": credit, "styled": True,
            "styled_dark": dark is not None}
