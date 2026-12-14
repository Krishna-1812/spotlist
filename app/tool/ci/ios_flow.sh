#!/usr/bin/env bash
# Runs the full device test (integration_test/app_flow_test.dart) on the booted iPhone simulator, against a
# throwaway local server. Usage: ios_flow.sh <output folder>   (run after ios_smoke.sh, which boots it)
set -euo pipefail

OUT=$1
mkdir -p "$OUT"
UDID=$(xcrun simctl list devices booted -j | python3 -c '
import json, sys
for items in json.load(sys.stdin)["devices"].values():
    for d in items:
        if d.get("state") == "Booted":
            print(d["udid"]); raise SystemExit
')

bash tool/ci/start_test_server.sh "$OUT/server.log"
SCREENSHOT_DIR="$OUT" flutter drive \
  --driver=test_driver/integration_test.dart \
  --target=integration_test/app_flow_test.dart \
  --dart-define=SPOTLIST_SERVER=http://127.0.0.1:8787 \
  -d "$UDID" 2>&1 | tee "$OUT/flow.txt"
