#!/usr/bin/env bash
# Run the lynx template's app (miso new NAME --template lynx) on an Android
# device or emulator that adb sees, tap its buttons, and check the count it
# logs after each tap (counter: N, in the device log) and that Lynx reported
# no error.  Like miso's sample-app-native/android/conformance-test.sh.
#
#   scripts/lynx-android-test.sh APK [OUT_DIR]
#
# OUT_DIR (default: lynx-android-out) gets screenshots and the device log.
set -euo pipefail

apk=${1:?usage: lynx-android-test.sh APK [OUT_DIR]}
out=${2:-lynx-android-out}
[ -f "$apk" ] || { echo "no .apk at $apk" >&2; exit 2; }
mkdir -p "$out"
out=$(cd "$out" && pwd)

package=io.dmj.miso
log="$out/logcat.txt"
raw=$(mktemp)
logcat_pid=

cleanup() {
  rm -f "$raw"
  if [ -n "$logcat_pid" ]; then kill "$logcat_pid" 2>/dev/null || true; fi
}
trap cleanup EXIT

# Errors Lynx reported: one "onErrorOccurred type ..." line each.
errors() {
  grep -F 'onErrorOccurred type' "$log" || true
}

fail() {
  echo "FAIL: $*" >&2
  adb exec-out screencap -p > "$out/failure.png" 2>/dev/null || true
  echo "--- the counter's and Lynx's errors in the device log:" >&2
  grep -F '"counter: ' "$log" | tail -n 10 >&2 || true
  errors | tail -n 5 >&2
  exit 1
}

# Waits for the app to log "counter: N".
expect() {
  local deadline=$((SECONDS + 60))
  until grep -qF -- "\"counter: $1\"" "$log"; do
    if [ -n "$(errors)" ]; then fail "Lynx reported an error while waiting for counter: $1"; fi
    if [ "$SECONDS" -ge "$deadline" ]; then fail "timed out waiting for counter: $1"; fi
    sleep 0.5
  done
  echo "ok: counter: $1"
}

# A freshly booted emulator can still be applying configuration changes when
# the app starts; each one relaunches the activity, which loads the app
# again.  Wait until every load Lynx started has finished and none has
# started for 5 seconds.
settle() {
  local deadline=$((SECONDS + 180)) last=-1 since=$SECONDS starts ends
  while :; do
    starts=$(grep -c 'App::LoadApp start' "$log" || true)
    ends=$(grep -c 'App::LoadApp end' "$log" || true)
    if [ "$starts" != "$last" ]; then last=$starts; since=$SECONDS; fi
    if [ "$starts" -ge 1 ] && [ "$starts" = "$ends" ] && [ $((SECONDS - since)) -ge 5 ]; then break; fi
    if [ -n "$(errors)" ]; then fail "Lynx reported an error while the app was loading"; fi
    if [ "$SECONDS" -ge "$deadline" ]; then fail "the app did not finish loading ($starts started, $ends finished)"; fi
    sleep 0.5
  done
  echo "ok: app loaded"
}

# Prints "name top bottom" for each button found on the screen: the longest
# run of rows of its color in the column at the middle of the width.
buttons() {
  adb exec-out screencap > "$raw"
  python3 - "$raw" <<'PY'
import struct, sys
data = open(sys.argv[1], 'rb').read()
w, h = struct.unpack_from('<II', data)
start = len(data) - w * h * 4
x = w // 2
colors = {'plus': (70, 130, 180), 'minus': (205, 92, 92)}   # steelblue, indianred
for name, c in colors.items():
    best, run = None, None
    for y in range(h):
        i = start + (y * w + x) * 4
        if all(abs(a - b) <= 6 for a, b in zip(data[i:i + 3], c)):
            run = [run[0], y] if run and run[1] == y - 1 else [y, y]
            if best is None or run[1] - run[0] > best[1] - best[0]:
                best = list(run)
    if best and best[1] - best[0] >= 20:
        print(name, best[0], best[1])
PY
}

tap() {
  local y
  y=$(awk -v n="$1" '$1 == n { print int(($2 + $3) / 2) }' "$out/buttons.txt")
  [ -n "$y" ] || fail "no $1 button on the screen"
  adb shell input tap "$width_half" "$y"
}

adb wait-for-device
echo "Installing $apk"
adb uninstall "$package" >/dev/null 2>&1 || true
adb install "$apk" > /dev/null
adb logcat -c
adb logcat -v threadtime > "$log" &
logcat_pid=$!
adb shell am start -W -n "$package/.MainActivity" > /dev/null
width=$(adb shell wm size | awk '/size/ { split($NF, a, "x"); w = a[1] } END { print w }')
width_half=$((width / 2))

settle
deadline=$((SECONDS + 30))
until buttons > "$out/buttons.txt" && grep -q '^plus ' "$out/buttons.txt" && grep -q '^minus ' "$out/buttons.txt"; do
  [ "$SECONDS" -lt "$deadline" ] || fail "no + and - buttons on the screen ($(tr '\n' ' ' < "$out/buttons.txt"))"
  sleep 0.5
done
adb exec-out screencap -p > "$out/1-start.png"

tap plus; expect 1
tap plus; expect 2
tap minus; expect 1
adb exec-out screencap -p > "$out/2-end.png"
if [ -n "$(errors)" ]; then fail "Lynx reported an error"; fi
echo "PASS: the lynx template counts on Android"
