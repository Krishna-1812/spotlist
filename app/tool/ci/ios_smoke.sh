#!/usr/bin/env bash
# Opens Spotlist on the newest available iPhone simulator and saves what it shows.
# Usage: ios_smoke.sh <Runner.app> <output folder>
# Fails if the app isn't running after launch.
set -euo pipefail

APP=$1
OUT=$2
mkdir -p "$OUT"

# App Store uploads are refused when the share extension's version differs from the app's.
plist() { /usr/libexec/PlistBuddy -c "Print :$2" "$1/Info.plist"; }
# Read from the app, so changing the ID in Xcode can't leave this script opening an app that isn't there.
BUNDLE=$(plist "$APP" CFBundleIdentifier)
app_v="$(plist "$APP" CFBundleShortVersionString) ($(plist "$APP" CFBundleVersion))"
ext_v="$(plist "$APP/PlugIns/ShareExtension.appex" CFBundleShortVersionString) ($(plist "$APP/PlugIns/ShareExtension.appex" CFBundleVersion))"
echo "App $app_v, share extension $ext_v" | tee "$OUT/versions.txt"
if [ "$app_v" != "$ext_v" ]; then
  echo "::error::The share extension's version ($ext_v) differs from the app's ($app_v)"
  exit 1
fi

# Newest iOS runtime, first iPhone on it.
read -r UDID NAME < <(xcrun simctl list devices available -j | python3 -c '
import json, re, sys
devices = json.load(sys.stdin)["devices"]
def ver(runtime):
    return tuple(int(n) for n in re.findall(r"\d+", runtime.split("iOS-")[-1]))
best = None
for runtime, items in devices.items():
    if "iOS" not in runtime:
        continue
    for d in items:
        if d["name"].startswith("iPhone"):
            key = (ver(runtime), d["name"])
            if best is None or key > best[0]:
                best = (key, d, runtime)
key, d, runtime = best
print(d["udid"], d["name"] + " (" + runtime.split(".")[-1] + ")")
')
echo "$NAME" > "$OUT/device.txt"
echo "Simulator: $NAME"

xcrun simctl boot "$UDID" || true
xcrun simctl bootstatus "$UDID" -b
xcrun simctl install "$UDID" "$APP"
xcrun simctl launch "$UDID" "$BUNDLE"
# A debug build sits on the splash screen for about 20 s.
sleep 45
xcrun simctl io "$UDID" screenshot "$OUT/01-open.png"

xcrun simctl spawn "$UDID" log show --last 3m --style compact \
  --predicate 'process == "Runner"' > "$OUT/log.txt" 2>&1 || true

# Read the whole list first: `| grep -q` stops reading at the first match, and with pipefail the cut-off
# launchctl then counts as a failure, reporting a running app as gone.
running=$(xcrun simctl spawn "$UDID" launchctl list || true)
if ! grep -q "$BUNDLE" <<< "$running"; then
  echo "::error::Spotlist was not running after it was opened"
  exit 1
fi
