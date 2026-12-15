#!/usr/bin/env bash
# Shares a link into Spotlist the way Instagram does, while another app is in front, and checks that Spotlist
# saves it without coming to the front. Then, signed out, that the same share opens Spotlist instead.
# Runs after android_flow.sh, on the same emulator and throwaway server (port 8787), with the debug test APK,
# which is debuggable, so run-as can give it a sign-in. Usage: android_share.sh <debug APK> <output folder>
set -euo pipefail

APK=$1
OUT=$2
mkdir -p "$OUT"
PKG=app.spotlist.spotlist
SERVER=http://127.0.0.1:8787
fail() { echo "::error::$1"; exit 1; }
front() { adb shell dumpsys activity activities | grep -m1 -E "topResumedActivity|mResumedActivity" || true; }

adb shell pm path "$PKG" > /dev/null 2>&1 || adb install -r "$APK" > /dev/null

# A fresh account on the test server, and the installed app signed in as it (Flutter keeps the sign-in and the
# server's address in its shared_preferences file).
TOKEN=$(curl -sf -X POST "$SERVER/api/auth/register" -H 'Content-Type: application/json' \
  -d '{"display_name":"Share test"}' | python3 -c 'import json,sys; print(json.load(sys.stdin)["token"])')
prefs() {
  local f
  f=$(mktemp)
  {
    echo "<?xml version='1.0' encoding='utf-8' standalone='yes' ?>"
    echo "<map>"
    [ -n "$1" ] && echo "    <string name=\"flutter.token\">$1</string>"
    echo "    <string name=\"flutter.share_server\">http://10.0.2.2:8787</string>"
    echo "</map>"
  } > "$f"
  # Stopped first: the app keeps its preferences in memory and would write its own copy back.
  adb shell am force-stop "$PKG"
  adb push "$f" /data/local/tmp/spotlist-prefs.xml > /dev/null
  adb shell "cat /data/local/tmp/spotlist-prefs.xml | run-as $PKG sh -c 'mkdir -p shared_prefs && cat > shared_prefs/FlutterSharedPreferences.xml'"
  adb shell rm -f /data/local/tmp/spotlist-prefs.xml
  rm -f "$f"
  adb shell "run-as $PKG cat shared_prefs/FlutterSharedPreferences.xml" | grep -q share_server \
    || fail "Couldn't give the app its preferences"
}
share() {
  timeout 30 adb shell am start -W -n "$PKG/.ShareActivity" -a android.intent.action.SEND -t text/plain \
    --es android.intent.extra.TEXT "'$1'" > /dev/null
}

adb logcat -c
prefs "$TOKEN"
# Settings stands in for Instagram: it's in front when the link is shared.
adb shell am start -W -a android.settings.SETTINGS > /dev/null
sleep 2
LINK="https://www.instagram.com/reel/Cshare${RANDOM}${RANDOM}/"
share "$LINK"
sleep 1
adb exec-out screencap -p > "$OUT/share-1-toast.png"
sleep 3
adb exec-out screencap -p > "$OUT/share-2-after.png"
now=$(front)
echo "In front after sharing: $now"
case "$now" in
  *"$PKG"*) fail "Sharing a link opened Spotlist; it should have saved it and stayed in the background" ;;
  *settings*) ;;
  *) fail "Couldn't tell what was in front after sharing ($now)" ;;
esac

# The server has it (WorkManager sends it as soon as the emulator has a connection).
saved=0
for _ in $(seq 1 30); do
  if curl -sf -H "Authorization: Bearer $TOKEN" "$SERVER/api/links" | grep -q "${LINK%/}"; then
    saved=1
    break
  fi
  sleep 1
done
[ "$saved" = 1 ] || fail "The shared link never reached the server"
echo "Saved on the server without opening Spotlist: $LINK"

# Signed out, the share can't be saved quietly, so Spotlist opens with it (and asks to sign in).
prefs ""
adb shell am start -W -a android.settings.SETTINGS > /dev/null
sleep 2
share "https://www.instagram.com/reel/Csignedout/"
sleep 6
adb exec-out screencap -p > "$OUT/share-3-signed-out.png"
now=$(front)
echo "In front after sharing signed out: $now"
# This APK's Flutter side is the device test, so stop it once it's up rather than let it run.
adb shell am force-stop "$PKG"
case "$now" in
  *"$PKG/.MainActivity"*) ;;
  *) fail "Signed out, sharing should have opened Spotlist ($now)" ;;
esac

adb logcat -d > "$OUT/share-logcat.txt"
found=0
bash "$(dirname "$0")/android_crashes.sh" "$OUT/share-logcat.txt" > "$OUT/share-errors.txt" || found=$?
case $found in
  0) head -40 "$OUT/share-errors.txt"; fail "The log shows Spotlist crashing while sharing (see share-errors.txt)" ;;
  1) rm -f "$OUT/share-errors.txt" ;;
  *) fail "Couldn't read the emulator's log" ;;
esac
echo "Share sheet: saves in the background, and opens Spotlist when signed out"
