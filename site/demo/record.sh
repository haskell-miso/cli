#!/bin/sh
# Record the terminal demo, site/demo/session.cast, with a miso release:
#
#   site/demo/record.sh miso-x86_64-linux.tar.gz
#
# It runs in a new, empty home, so the prompt is ~, with the tarball's miso
# installed there, and cc, emcc and python3 from the PATH.  A first build
# and a first miso dev, which are not recorded, fill emcc's cache, the
# package store and the dev runtime, as for anyone who has built a miso app
# before.  Then site/demo/render.sh draws session.cast.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
tarball=$(cd "$(dirname "$1")" && pwd)/$(basename "$1")
home=$(mktemp -d)
trap 'rm -rf "$home"' EXIT

mkdir -p "$home/.miso" "$home/unpack"
tar -xzf "$tarball" -C "$home/unpack"
cp -R "$home"/unpack/miso-*/. "$home/.miso/"
rm -rf "$home/unpack"

export HOME="$home" PATH="$home/.miso/bin:$PATH"
# (newer emcc than its binaryen says so on every build: not part of the demo)
export EMCC_CFLAGS=-Wno-version-check
cd "$home"
miso version

# warm up: a build, and miso dev until its first build is done
miso new warmup > /dev/null
(cd warmup && miso build > /dev/null && {
  miso dev > dev.log 2>&1 &
  pid=$!
  until grep -q 'reloading the page' dev.log; do sleep 1; done
  kill -INT "$pid"; wait "$pid" || true
})
rm -rf warmup

python3 "$here/record.py" "$here/session.cast"
