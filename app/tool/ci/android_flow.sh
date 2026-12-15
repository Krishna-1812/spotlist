#!/usr/bin/env bash
# Runs the full device test (integration_test/app_flow_test.dart) on the running Android emulator, against a
# throwaway local server. Usage: android_flow.sh <prebuilt test APK> <output folder>
# The APK is built beforehand (flutter build apk --debug -t integration_test/app_flow_test.dart
# --dart-define=SPOTLIST_SERVER=http://10.0.2.2:8787) so Gradle isn't using memory next to the emulator.
set -euo pipefail

APK=$1
OUT=$2
mkdir -p "$OUT"

bash tool/ci/start_test_server.sh "$OUT/server.log"
adb logcat -c
status=0
SCREENSHOT_DIR="$OUT" flutter drive \
  --driver=test_driver/integration_test.dart \
  --target=integration_test/app_flow_test.dart \
  --use-application-binary="$APK" \
  -d emulator-5554 2>&1 | tee "$OUT/flow.txt" || status=$?
adb logcat -d > "$OUT/flow-logcat.txt"
found=0
bash "$(dirname "$0")/android_crashes.sh" "$OUT/flow-logcat.txt" > "$OUT/flow-errors.txt" || found=$?
case $found in
  0)
    echo "::error::The log shows Spotlist crashing (see flow-errors.txt)"
    head -40 "$OUT/flow-errors.txt"
    status=1
    ;;
  1) rm -f "$OUT/flow-errors.txt" ;;
  *)
    echo "::error::Couldn't read the emulator's log"
    status=1
    ;;
esac
exit $status
