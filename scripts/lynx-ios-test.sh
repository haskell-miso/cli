#!/usr/bin/env bash
# Run the lynx template's app (miso new NAME --template lynx) on an iOS
# simulator, tap its buttons, and check the count it logs after each tap
# (counter: N, in the simulator's log) and that Lynx reported no error.  Like
# miso's sample-app-native/ios/conformance-test.sh, and
# scripts/lynx-android-test.sh.
#
#   scripts/lynx-ios-test.sh PRODUCTS [OUT_DIR]
#
# PRODUCTS is the Build/Products directory of `xcodebuild build-for-testing`
# of the project's ios/ for the simulator (after miso build copied the bundle
# into ios/Resource/).  OUT_DIR (default: lynx-ios-out) gets screenshots, the
# simulator log and the xcodebuild log.
#
# It creates a simulator (an iPhone on the newest iOS runtime installed),
# boots it, and deletes it at the end.  simctl cannot tap, so the app's
# MisoLynxUITests runner (ios/UITests/TapServer.m) launches the app and taps
# where this script asks.
set -euo pipefail

products=${1:?usage: lynx-ios-test.sh PRODUCTS [OUT_DIR]}
out=${2:-lynx-ios-out}
products=$(cd "$products" && pwd)
app="$products/Debug-iphonesimulator/MisoLynx.app"
xctestrun=$(find "$products" -maxdepth 1 -name '*.xctestrun' | head -n 1)
if [ ! -d "$app" ] || [ -z "$xctestrun" ]; then
  echo "no Debug-iphonesimulator/MisoLynx.app or .xctestrun in $1" >&2
  exit 2
fi
mkdir -p "$out"
out=$(cd "$out" && pwd)

log="$out/simulator.log"
taps=$(mktemp -d)
shots=$(mktemp -d)
udid=
log_pid=
server_pid=
tap_count=0

cleanup() {
  if [ -n "$server_pid" ]; then
    { printf 'stop\n' > "$taps/next" && mv "$taps/next" "$taps/$((tap_count + 1))"; } || true
    sleep 5
    kill "$server_pid" 2>/dev/null || true
  fi
  if [ -n "$log_pid" ]; then kill "$log_pid" 2>/dev/null || true; fi
  if [ -n "$udid" ]; then
    xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
    xcrun simctl delete "$udid" >/dev/null 2>&1 || true
  fi
  rm -rf "$taps" "$shots"
}
trap cleanup EXIT

# Errors Lynx reported: the app logs one "MisoLynx: Lynx error" line each.
errors() {
  grep -F 'MisoLynx: Lynx error' "$log" || true
}

screenshot() {
  xcrun simctl io "$udid" screenshot --type=png "$1" >/dev/null 2>&1
}

fail() {
  echo "FAIL: $*" >&2
  screenshot "$out/failure.png" || true
  echo "--- the counter's and Lynx's errors in the simulator log:" >&2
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

# Waits until every load of the app that Lynx started has finished, and none
# has started for 5 seconds: then the app handles taps.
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

# Prints "screen WIDTH HEIGHT" and "name top bottom" for each button found on
# the screen: the longest run of rows of its color in a column at 10% of the
# width (inside the buttons, left of their labels).  simctl's screenshots are
# sRGB, like the buttons' colors.
buttons() {
  screenshot "$shots/screen.png"
  sips -s format bmp "$shots/screen.png" --out "$shots/screen.bmp" >/dev/null
  python3 - "$shots/screen.bmp" <<'PY'
import struct, sys
d = open(sys.argv[1], 'rb').read()
off = struct.unpack_from('<I', d, 10)[0]
w, h, _, bpp, comp = struct.unpack_from('<iiHHI', d, 18)
top_down = h < 0
h = abs(h)
if comp in (3, 6):   # BI_BITFIELDS: the masks follow the 40-byte header
    masks = struct.unpack_from('<III', d, 54)
else:
    masks = (0xff0000, 0xff00, 0xff)
shifts = [(m & -m).bit_length() - 1 for m in masks]
size = bpp // 8
stride = (bpp * w + 31) // 32 * 4
x = w // 10
colors = {'plus': (70, 130, 180), 'minus': (205, 92, 92)}   # steelblue, indianred
print('screen', w, h)
for name, c in colors.items():
    best, run = None, None
    for y in range(h):
        row = y if top_down else h - 1 - y
        i = off + row * stride + x * size
        v = int.from_bytes(d[i:i + size], 'little')
        px = tuple((v & m) >> s for m, s in zip(masks, shifts))
        if all(abs(a - b) <= 6 for a, b in zip(px, c)):
            run = [run[0], y] if run and run[1] == y - 1 else [y, y]
            if best is None or run[1] - run[0] > best[1] - best[0]:
                best = list(run)
    if best and best[1] - best[0] >= 20:
        print(name, best[0], best[1])
PY
}

# Waits up to SECS for FILE, failing early if the tap server has exited.
wait_for() {
  local deadline=$((SECONDS + $2))
  until [ -e "$1" ]; do
    if ! kill -0 "$server_pid" 2>/dev/null; then
      tail -n 30 "$out/xcodebuild.log" >&2 || true
      server_pid=
      fail "the tap server (xcodebuild) exited; see xcodebuild.log"
    fi
    if [ "$SECONDS" -ge "$deadline" ]; then fail "$3"; fi
    sleep 0.2
  done
}

# Touches that have ended, and those that iOS cancelled. Lynx logs
# touchesEnded when a tap goes through and touchesCancelled when iOS cancels
# the touch, which it sometimes does to XCTest's taps on a loaded CI runner.
touch_ends() {
  grep -cE 'LynxTouchHandler: touches(Ended|Cancelled)' "$log" || true
}
cancelled_touches() {
  grep -cF 'LynxTouchHandler: touchesCancelled' "$log" || true
}

# Taps button NAME. A cancelled touch fired no tap and changed nothing, so it
# taps again, up to 3 times. The caller's expect checks what the tap did.
tap() {
  local y attempt ends cancels deadline
  y=$(awk -v n="$1" '$1 == n { print int(($2 + $3) / 2) }' "$out/buttons.txt")
  [ -n "$y" ] || fail "no $1 button on the screen"
  for attempt in 1 2 3; do
    ends=$(touch_ends)
    cancels=$(cancelled_touches)
    tap_count=$((tap_count + 1))
    awk -v y="$y" -v h="$height" 'BEGIN { printf "0.5 %.5f\n", y / h }' > "$taps/next"
    mv "$taps/next" "$taps/$tap_count"
    wait_for "$taps/$tap_count.done" 60 "the tap server did not tap $1"
    # If the touch's end never shows in the log, leave it to expect.
    deadline=$((SECONDS + 15))
    until [ "$(touch_ends)" -gt "$ends" ]; do
      [ "$SECONDS" -lt "$deadline" ] || return 0
      sleep 0.2
    done
    [ "$(cancelled_touches)" -gt "$cancels" ] || return 0
    echo "iOS cancelled the tap on $1 (try $attempt)"
  done
  fail "iOS cancelled 3 taps on $1 in a row"
}

# A new iPhone on the newest iOS runtime.
read -r runtime device_type <<EOF
$(xcrun simctl list -j runtimes available | python3 -c '
import json, re, sys
runtimes = [r for r in json.load(sys.stdin)["runtimes"]
            if r.get("isAvailable") and r["identifier"].split(".")[-1].startswith("iOS-")]
runtime = max(runtimes, key=lambda r: [int(p) for p in r["version"].split(".")])
def number(t):
    m = re.fullmatch(r"iPhone (\d+)", t["name"])
    return int(m.group(1)) if m else -1
phone = max(runtime["supportedDeviceTypes"], key=number)
print(runtime["identifier"], phone["identifier"])
')
EOF
echo "Simulator: $device_type on $runtime"
udid=$(xcrun simctl create lynx-template "$device_type" "$runtime")
xcrun simctl boot "$udid"
xcrun simctl bootstatus "$udid" -b > "$out/bootstatus.log" 2>&1
echo "Simulator booted"

xcrun simctl install "$udid" "$app"
xcrun simctl spawn "$udid" log stream --level debug --style compact \
  --predicate 'process == "MisoLynx"' > "$log" 2>&1 &
log_pid=$!

echo "Starting the tap server, which launches the app"
TEST_RUNNER_CONFORMANCE_TAPS="$taps" xcodebuild test-without-building \
  -xctestrun "$xctestrun" -destination "id=$udid" > "$out/xcodebuild.log" 2>&1 &
server_pid=$!
wait_for "$taps/ready" 300 "the tap server did not start the app in 5 minutes"

settle
deadline=$((SECONDS + 30))
until buttons > "$out/buttons.txt" && grep -q '^plus ' "$out/buttons.txt" && grep -q '^minus ' "$out/buttons.txt"; do
  [ "$SECONDS" -lt "$deadline" ] || fail "no + and - buttons on the screen ($(tr '\n' ' ' < "$out/buttons.txt"))"
  sleep 0.5
done
height=$(awk '$1 == "screen" { print $3 }' "$out/buttons.txt")
screenshot "$out/1-start.png"

tap plus; expect 1
tap plus; expect 2
tap minus; expect 1
screenshot "$out/2-end.png"
if [ -n "$(errors)" ]; then fail "Lynx reported an error"; fi
echo "PASS: the lynx template counts on iOS"
