"""Keeps link reading on the public internet.

People hand the server any link they like, and it fetches it (and follows redirects). Without a check, a link such
as http://localhost:8080/ or http://something.railway.internal/ would make the server read its own private network
and pass what it found on. Every request the link reader makes, redirects included, goes through `guard`.
"""
import ipaddress
import socket
from urllib.parse import urlparse

import httpx

ALLOWED_PORTS = {None, 80, 443}
BLOCKED_SUFFIXES = (".internal", ".local", ".localhost", ".localdomain", ".home.arpa", ".lan", ".intranet")


class BlockedURL(httpx.HTTPError):
    """A link that points somewhere private. Subclasses HTTPError so existing `except httpx.HTTPError`
    handlers treat it like any other unreadable link."""

    def __init__(self, url: str, why: str):
        super().__init__(f"Refused to fetch {url}: {why}")


def _public(ip: ipaddress.IPv4Address | ipaddress.IPv6Address) -> bool:
    if isinstance(ip, ipaddress.IPv6Address) and ip.ipv4_mapped:
        ip = ip.ipv4_mapped
    return ip.is_global and not (ip.is_multicast or ip.is_reserved or ip.is_loopback or ip.is_link_local)


def check(url: str, resolve=None) -> None:
    """Raises BlockedURL unless every address the URL's host resolves to is public."""
    p = urlparse(url)
    if p.scheme not in ("http", "https"):
        raise BlockedURL(url, "only web links")
    host = (p.hostname or "").rstrip(".").lower()
    if not host:
        raise BlockedURL(url, "no host")
    try:
        port = p.port
    except ValueError:
        raise BlockedURL(url, "bad port") from None
    if port not in ALLOWED_PORTS:
        raise BlockedURL(url, "unusual port")
    if host == "localhost" or host.endswith(BLOCKED_SUFFIXES) or "." not in host and ":" not in host:
        raise BlockedURL(url, "private name")
    try:
        literal = ipaddress.ip_address(host)
    except ValueError:
        literal = None
    if literal is not None:
        if not _public(literal):
            raise BlockedURL(url, "private address")
        return
    try:
        infos = (resolve or socket.getaddrinfo)(host, port or (443 if p.scheme == "https" else 80), proto=socket.IPPROTO_TCP)
    except (socket.gaierror, UnicodeError, OSError):
        raise BlockedURL(url, "unknown host") from None
    for info in infos:
        addr = info[4][0].split("%")[0]
        if not _public(ipaddress.ip_address(addr)):
            raise BlockedURL(url, "private address")


def guard(request: httpx.Request) -> None:
    """httpx request hook: runs before the first request and before each redirect."""
    check(str(request.url))
