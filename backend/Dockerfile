# Spotlist server. Railway builds this; the SQLite database lives on a volume mounted at /data.
FROM python:3.12-slim
COPY --from=ghcr.io/astral-sh/uv:0.11.7 /uv /usr/local/bin/uv
WORKDIR /srv
ENV UV_COMPILE_BYTECODE=1 UV_LINK_MODE=copy PYTHONUNBUFFERED=1
COPY pyproject.toml uv.lock ./
RUN uv sync --frozen --no-dev --no-install-project
COPY app ./app
ENV PATH="/srv/.venv/bin:$PATH" SPOTLIST_DB=/data/spotlist.db
# One process: link reading runs as in-process background tasks next to the SQLite file.
# --no-access-log: uvicorn's own log writes down internet addresses and coordinates; main.py logs each request without.
# Keep-alive outlasts the app's own 10 s idle limit and the proxy's, so the server is never the side that closes a
# connection someone is about to reuse (that showed up in the app as a false "You're offline").
CMD ["sh", "-c", "uvicorn app.main:app --host 0.0.0.0 --port ${PORT:-8787} --proxy-headers --forwarded-allow-ips='*' --no-access-log --timeout-keep-alive 75"]
