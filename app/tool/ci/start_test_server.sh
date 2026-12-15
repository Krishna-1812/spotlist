#!/usr/bin/env bash
# Starts a throwaway Spotlist server on port 8787 with an empty database, for the device tests.
# It has no Claude or Apify keys, so only Google Maps links are read (through OpenStreetMap), and it never
# touches the live server or its data. Usage: start_test_server.sh [log file]
set -euo pipefail

cd "$(dirname "$0")/../../../backend"
DATA=$(mktemp -d)
LOG=${1:-$DATA/server.log}
mkdir -p "$(dirname "$LOG")"

# Python 3.12, as in the Dockerfile that production runs.
env -u ANTHROPIC_API_KEY -u APIFY_TOKEN -u GOOGLE_PLACES_API_KEY \
  UV_PYTHON=3.12 SPOTLIST_DB="$DATA/spotlist.db" SPOTLIST_BACKUPS=off \
  nohup uv run uvicorn app.main:app --host 0.0.0.0 --port 8787 --timeout-keep-alive 75 > "$LOG" 2>&1 &
echo $! > "$DATA/server.pid"

for _ in $(seq 1 90); do
  if curl -sf http://127.0.0.1:8787/api/health > /dev/null; then
    echo "Test server ready (log: $LOG)"
    exit 0
  fi
  sleep 1
done
echo "::error::The test server didn't start"
cat "$LOG"
exit 1
