#!/usr/bin/env bash
# Opens Spotlist on the running Android emulator and saves what it shows.
# Usage: android_smoke.sh <apk> <output folder>
# Fails if the app isn't running after launch or the log shows a crash.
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
if grep -nE "FATAL EXCEPTION|E/flutter" "$OUT/logcat.txt" > "$OUT/errors.txt"; then
  echo "::error::The log shows a crash or a Flutter error (see errors.txt)"
  head -40 "$OUT/errors.txt"
  status=1
fi
exit $status
