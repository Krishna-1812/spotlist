#!/usr/bin/env bash
# Opens Spotlist on the running Android emulator and saves what it shows.
# Usage: android_smoke.sh <apk> <output folder>
# Fails if the app isn't running after launch, or the log shows it crashing or a Flutter error.
set -euo pipefail

APK=$1
OUT=$2
PKG=app.spotlist.spotlist
mkdir -p "$OUT"

adb wait-for-device
adb shell getprop ro.build.version.release > "$OUT/android-version.txt"
adb install -r "$APK"
adb logcat -c

adb shell monkey -p "$PKG" -c android.intent.category.LAUNCHER 1
sleep 25
adb exec-out screencap -p > "$OUT/01-open.png"

adb logcat -d > "$OUT/logcat.txt"

status=0
if [ -z "$(adb shell pidof "$PKG" || true)" ]; then
  echo "::error::Spotlist was not running after it was opened"
  status=1
fi
found=0
bash "$(dirname "$0")/android_crashes.sh" "$OUT/logcat.txt" flutter > "$OUT/errors.txt" || found=$?
case $found in
  0)
    echo "::error::The log shows Spotlist crashing or a Flutter error (see errors.txt)"
    head -40 "$OUT/errors.txt"
    status=1
    ;;
  1) rm -f "$OUT/errors.txt" ;;
  *)
    echo "::error::Couldn't read the emulator's log"
    status=1
    ;;
esac
exit $status
