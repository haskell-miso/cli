#!/bin/sh
# Make the lynx template's project as a new user would (miso new --template
# lynx, miso doctor, miso build) in DIR/hello, and check the bundle and its
# copies in the apps, and that miso dev serves the bundle and bundles it
# again on a change.  CI then builds and runs the apps
# (scripts/lynx-android-test.sh, scripts/lynx-ios-test.sh).
#
#   scripts/lynx-test.sh miso-SYSTEM.tar.gz DIR      (emcc and node on the PATH)
set -eu
tarball=$1
dir=$2
mkdir -p "$dir"
dir=$(cd "$dir" && pwd)
tmp=$(mktemp -d)
tar -C "$tmp" -xzf "$tarball"
export MISO_HOME=$tmp/home PATH="$(ls -d "$tmp"/miso-*)/bin:$PATH"
miso version
emcc --version | head -1
echo "node $(node --version), npm $(npm --version)"

fail() { echo "lynx test: $1" >&2; [ -f "${2:-}" ] && cat "$2" >&2; exit 1; }

cd "$dir"
rm -rf hello
miso new hello --template lynx > new.log 2>&1 || fail "miso new --template lynx failed" new.log
cd hello
for f in miso.yml app/Main.hs package.json lynx.config.mjs android/gradlew ios/project.yml harmony/oh-package.json5; do
  [ -e "$f" ] || fail "miso new --template lynx made no $f" ../new.log
done
[ -x android/gradlew ] || fail "android/gradlew is not executable"
[ ! -e android/conformance-test.sh ] || fail "the template has miso's conformance test"
NO_COLOR=1 miso doctor > doctor.log 2>&1 || fail "miso doctor found problems" doctor.log
grep -q 'node and npm' doctor.log || fail "miso doctor did not check node and npm" doctor.log
miso build > build.log 2>&1 || fail "miso build failed" build.log
bundle=dist/main.lynx.bundle
[ -s $bundle ] || fail "miso build made no $bundle" build.log
want=$(cut -d' ' -f1 $bundle.sha256)
for f in android/app/src/main/assets/main.lynx.bundle ios/Resource/main.lynx.bundle harmony/entry/src/main/resources/rawfile/main.lynx.bundle; do
  cmp -s $bundle "$f" || fail "$f is not the bundle miso build made" build.log
done
got=$( (sha256sum $bundle 2>/dev/null || shasum -a 256 $bundle) | cut -d' ' -f1)
[ "$got" = "$want" ] || fail "$bundle.sha256 is not the bundle's sha256"
cmp -s $bundle.sha256 android/app/src/main/assets/main.lynx.bundle.sha256 || fail "android/ has no copy of $bundle.sha256"
# miso dev serves the bundle with rspeedy dev, bundles it again when a source
# changes (without emcc: the runtime of the first build runs the new
# combinators, of a program that uses other foreign imports too), and stops
# rspeedy dev when it is stopped
miso dev > dev.log 2>&1 &
dev=$!
trap 'kill $dev 2>/dev/null || true' EXIT
until grep -q 'Serving the bundle' dev.log; do
  kill -0 $dev 2>/dev/null || fail "miso dev stopped" dev.log
  sleep 1
done
url=$(grep -o 'http://[^ ]*main\.lynx\.bundle' dev.log | head -1)
rlog=.miso/lynx/rspeedy.log
bundled() { curl -fsS -o dev.bundle "$url" && [ -s dev.bundle ]; }
tries=0
until bundled; do
  tries=$((tries + 1)); [ $tries -lt 120 ] || fail "miso dev did not serve $url" $rlog
  sleep 1
done
imports() { LC_ALL=C sed -n '/^#####FFI$/,/^#####Names$/p' .miso/lynx/app.comb | cksum; }
before=$(imports)
sed 's/"+"/"more"/; s/ms (show n)/ms (show (sqrt (fromIntegral n) :: Double))/' app/Main.hs > Main.hs.new && mv Main.hs.new app/Main.hs
tries=0
until sed -n '/building .miso\/lynx\/comb.js/,$p' $rlog | grep -q '^ready'; do
  kill -0 $dev 2>/dev/null || fail "miso dev stopped after a change" dev.log
  tries=$((tries + 1)); [ $tries -lt 180 ] || fail "rspeedy dev did not bundle the change" $rlog
  sleep 1
done
[ "$(imports)" != "$before" ] || fail "the change did not use another foreign import" dev.log
[ "$(ls "$MISO_HOME"/rts/rts-*.js | wc -l)" -eq 1 ] || fail "miso dev built another runtime for a program that uses another foreign import of a package" dev.log
kill $dev
wait $dev 2>/dev/null || true
trap - EXIT
tries=0
while curl -fsS -o /dev/null "$url" 2>/dev/null; do
  tries=$((tries + 1)); [ $tries -lt 15 ] || fail "rspeedy dev still serves $url after miso dev stopped" dev.log
  sleep 1
done
echo "lynx test: ok ($(du -h $bundle | cut -f1) bundle, in $dir/hello)"
