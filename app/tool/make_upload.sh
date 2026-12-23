#!/bin/bash
# Builds the file for Google Play and checks it. Run from anywhere:  bash ~/spotlist/app/tool/make_upload.sh
# Before each new upload, raise the version in app/pubspec.yaml (1.3.0+7 -> 1.3.1+8) and appVersionLabel in lib/ui.dart:
# Google Play refuses a build number it has seen before.
set -u
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
export LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8 PATH=$ROOT/.toolchain/flutter/bin:$PATH
export JAVA_HOME=$ROOT/.toolchain/jdk/Contents/Home ANDROID_HOME=$HOME/Library/Android/sdk
SERVER=https://server-production-124c3b40.up.railway.app
[ -f "$ROOT/app/android/key.properties" ] || { echo "The signing key is missing (app/android/key.properties)."; exit 1; }
cd "$ROOT/app"
V=$(sed -n 's/^version: //p' pubspec.yaml); LABEL="${V%+*} (${V#*+})"
grep -q "'$LABEL'" lib/ui.dart || { echo "pubspec.yaml says $LABEL but appVersionLabel in lib/ui.dart doesn't."; exit 1; }
BUILT=build/app/outputs/bundle/release/app-release.aab
rm -f "$BUILT"
# Flutter ends with "failed to strip debug symbols" on this Mac: it only means that Google's optional
# command-line tools aren't here to double-check. check_upload.py looks at the libraries themselves.
flutter build appbundle --release --dart-define=SPOTLIST_SERVER=$SERVER | grep -vE "available\)|failed to strip|flutter doctor|report any issues|file an issue"
[ -f "$BUILT" ] || { echo "The build failed."; exit 1; }
mkdir -p "$ROOT/play-store/upload"
OUT="$ROOT/play-store/upload/spotlist-${V%+*}-${V#*+}.aab"
cp "$BUILT" "$OUT"
"$ROOT/backend/.venv/bin/python" "$ROOT/app/tool/check_upload.py" "$OUT" && echo "$OUT"
