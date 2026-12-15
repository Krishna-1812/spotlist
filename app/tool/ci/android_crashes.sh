#!/usr/bin/env bash
# Prints the lines of an Android log that show Spotlist crashing (with the stack trace after each), or
# Flutter reporting an error. Other apps on the emulator, such as the wallpaper picker or Play services,
# crash now and then; those aren't Spotlist's and don't count.
# Usage: android_crashes.sh <logcat.txt> [flutter]. Pass "flutter" to also count Flutter's error lines.
# Exits 0 when it found something, 1 when the log is clean, 2 when the log can't be read.
set -uo pipefail

LOG=$1
[ -s "$LOG" ] || { echo "No log at $LOG" >&2; exit 2; }

PKG='app\.spotlist\.spotlist'
# A Java or Kotlin crash names the process on the line after FATAL EXCEPTION; a native crash's tombstone
# names it between >>> and <<<.
pattern="AndroidRuntime: Process: $PKG[,:]|>>> $PKG <<<|ANR in $PKG"
# `adb logcat` writes "E flutter : ..." (threadtime); older tools write "E/flutter: ...".
[ "${2:-}" = flutter ] && pattern="$pattern| E flutter *:|E/flutter"

grep -nE -A 12 "$pattern" "$LOG"
