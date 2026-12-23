import os
import socket

import pytest

# Every test signs up from the same address; the sign-up limit gets its own test (test_account.py).
os.environ.setdefault("SPOTLIST_SIGNUPS_HOURLY", "1000000")
os.environ.setdefault("SPOTLIST_SIGNUPS_DAILY", "1000000")
os.environ.setdefault("SPOTLIST_BACKUPS", "off")
os.environ["SPOTLIST_IMPORT_WORKER"] = "0"  # no background threads: tests run the workers themselves
os.environ["SPOTLIST_READERS"] = "0"        # a shared link is read before the request returns

for _k in ("HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY"):  # a proxy on this machine would be a way out
    os.environ.pop(_k, None)
    os.environ.pop(_k.lower(), None)

_connect = socket.socket.connect
_LOCAL = ("127.0.0.1", "::1", "localhost")


@pytest.fixture(autouse=True)
def offline(monkeypatch):
    """Nothing in the tests may reach the internet: a forgotten fake fails fast, and never costs money."""
    def connect(self, address):
        if self.family in (socket.AF_INET, socket.AF_INET6) and address[0] not in _LOCAL:
            raise ConnectionRefusedError(f"tests are offline: {address}")
        return _connect(self, address)

    def lookup(host, *a, **k):
        if host in _LOCAL:
            return _getaddrinfo(host, *a, **k)
        raise socket.gaierror(f"tests are offline: {host}")
    monkeypatch.setattr(socket.socket, "connect", connect)
    monkeypatch.setattr(socket, "getaddrinfo", lookup)


_getaddrinfo = socket.getaddrinfo


@pytest.fixture(autouse=True)
def reading_works():
    """An outage noticed by one test must not carry over to the next."""
    from app import extract
    extract._problem = None
    yield
    extract._problem = None
