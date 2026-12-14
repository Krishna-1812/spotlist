"""The link reader must never fetch private addresses (SSRF), including through redirects."""
import socket

import httpx
import pytest

from app import netguard


def fake_dns(table):
    def resolve(host, port, proto=0):
        if host not in table:
            raise socket.gaierror("no such host")
        return [(socket.AF_INET, socket.SOCK_STREAM, 6, "", (addr, port)) for addr in table[host]]
    return resolve


DNS = fake_dns({
    "www.instagram.com": ["157.240.1.174"],
    "sneaky.example": ["10.0.0.5"],
    "mixed.example": ["93.184.215.14", "127.0.0.1"],
    "public.example": ["93.184.215.14"],
})


@pytest.mark.parametrize("url", [
    "http://localhost:8080/api/health",
    "http://127.0.0.1/",
    "http://[::1]/",
    "http://169.254.169.254/latest/meta-data/",
    "http://10.1.2.3/",
    "http://192.168.0.10/",
    "http://172.16.5.4/",
    "http://100.64.0.1/",
    "http://0.0.0.0/",
    "http://[::ffff:127.0.0.1]/",
    "http://server.railway.internal/",
    "http://printer.local/",
    "http://intranet/",
    "http://sneaky.example/",
    "http://mixed.example/",
    "https://public.example:8443/",
    "ftp://public.example/",
    "file:///etc/passwd",
    "http://nowhere.example/",
])
def test_private_or_odd_links_are_refused(url):
    with pytest.raises(netguard.BlockedURL):
        netguard.check(url, resolve=DNS)


@pytest.mark.parametrize("url", [
    "https://www.instagram.com/reel/ABC/",
    "http://public.example/page",
    "https://93.184.215.14/",
])
def test_public_links_pass(url):
    netguard.check(url, resolve=DNS)


def test_blocked_counts_as_an_http_error():
    # The readers already treat httpx.HTTPError as "couldn't read this link".
    assert issubclass(netguard.BlockedURL, httpx.HTTPError)


def test_a_redirect_to_a_private_address_is_refused():
    seen = []

    def handler(req: httpx.Request):
        seen.append(str(req.url))
        if req.url.host == "93.184.215.14":
            return httpx.Response(302, headers={"Location": "http://127.0.0.1:8080/secret"})
        return httpx.Response(200, text="secret")

    with httpx.Client(transport=httpx.MockTransport(handler), event_hooks={"request": [netguard.guard]}) as h:
        with pytest.raises(netguard.BlockedURL):
            h.get("http://93.184.215.14/go", follow_redirects=True)
    assert seen == ["http://93.184.215.14/go"]

