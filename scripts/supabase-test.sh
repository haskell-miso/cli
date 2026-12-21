#!/bin/sh
# Use the supabase template as a new user would, as its README says: miso
# new --template supabase in DIR/todos, supabase start (the local Supabase
# of its supabase/config.toml and migration), then the app in headless
# Chrome (scripts/supabase-app-test.mjs) as miso dev --port 8000 serves it,
# and as miso build makes it for each browser target (served by miso
# serve): sign-ins, and the todos.  The logs, and each run's screenshot and
# console, go in DIR.
#
#   scripts/supabase-test.sh miso-SYSTEM.tar.gz DIR
#     (emcc, node, Chrome, Docker and the supabase CLI on the PATH)
set -eu
tarball=$1
dir=$2
here=$(cd "$(dirname "$0")" && pwd)
mkdir -p "$dir"
dir=$(cd "$dir" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
tar -C "$tmp" -xzf "$tarball"
export MISO_HOME=$tmp/home PATH="$(ls -d "$tmp"/miso-*)/bin:$PATH"

fail() { echo "supabase test: $1" >&2; [ -f "${2:-}" ] && cat "$2" >&2; exit 1; }

for c in emcc node supabase docker curl; do
  command -v $c > /dev/null || fail "no $c on the PATH"
done
miso version
emcc --version | head -1
echo "node $(node --version), supabase $(supabase --version)"

cd "$dir"
rm -rf todos
miso new todos --template supabase > new.log 2>&1 || fail "miso new --template supabase failed" new.log
cd todos
for f in miso.yml app/Main.hs static/index.html static/style.css supabase/config.toml .github/workflows/build.yml README.md; do
  [ -e "$f" ] || fail "miso new --template supabase made no $f" ../new.log
done
ls supabase/migrations/*.sql > /dev/null 2>&1 || fail "miso new --template supabase made no migration" ../new.log

# miso dev or miso serve (pid), and the local Supabase, stop at the end
# (and the extracted miso goes)
pid=
stop() {
  [ -z "$pid" ] || kill "$pid" 2>/dev/null || true
  supabase stop --no-backup > /dev/null 2>&1 || true
  rm -rf "$tmp"
}
trap stop EXIT
supabase start > "$dir/supabase.log" 2>&1 || fail "supabase start failed" "$dir/supabase.log"

# the app at http://127.0.0.1:8000/, where sign-ins come back to
use() {
  node "$here/supabase-app-test.mjs" http://127.0.0.1:8000/ "$dir/$1" || fail "the app did not work ($1)" "$2"
  kill "$pid" 2> /dev/null || true
  wait "$pid" 2> /dev/null || true
  pid=
  echo "supabase test: $1 ok"
}

# miso dev, as the README runs it
NO_COLOR=1 miso dev --port 8000 > "$dir/dev.log" 2>&1 &
pid=$!
i=0
until grep -q '^==> Built ' "$dir/dev.log"; do
  i=$((i + 1))
  [ $i -le 600 ] || fail "miso dev did not build" "$dir/dev.log"
  kill -0 "$pid" 2> /dev/null || fail "miso dev stopped" "$dir/dev.log"
  sleep 1
done
use dev "$dir/dev.log"

# miso build, as it is deployed: public/, for each browser target
for target in browser browser_js; do
  sed "s/^target: .*/target: $target/" miso.yml > miso.yml.new
  mv miso.yml.new miso.yml
  miso build > "$dir/build-$target.log" 2>&1 || fail "miso build ($target) failed" "$dir/build-$target.log"
  NO_COLOR=1 miso serve --port 8000 > "$dir/serve-$target.log" 2>&1 &
  pid=$!
  i=0
  until curl -sf -o /dev/null http://127.0.0.1:8000/; do
    i=$((i + 1))
    [ $i -le 30 ] || fail "miso serve did not serve public/ ($target)" "$dir/serve-$target.log"
    sleep 1
  done
  use "$target" "$dir/serve-$target.log"
done
echo "supabase test: ok"
