#!/bin/sh
# miso as nix installs it (nix profile install): the tool is in the nix
# store, which nothing can write to, and only $MISO_HOME and the projects
# are miso's to write.  Every command of miso help is run from there, with
# what differs from an install.sh installation checked: miso doctor is fine
# with a store it cannot write, miso new copies the template's apps
# writable, and miso upgrade and miso uninstall leave the store to nix.
# (scripts/smoke-test.sh tests what the commands do, from a tarball.)
#
#   nix profile install .
#   scripts/nix-install-test.sh          (miso on the PATH, or in the nix profile)
#   scripts/nix-install-test.sh MISO     (that miso)
set -eu
fail() { echo "nix install test: $1" >&2; [ -f "${2:-}" ] && cat "$2" >&2; exit 1; }

# The miso nix installed: on the PATH, or in the profile (which a shell
# that started before nix was installed does not have on its PATH)
exe=${1:-}
if [ -z "$exe" ]; then
  for c in "$(command -v miso || true)" "$HOME/.nix-profile/bin/miso" "${XDG_STATE_HOME:-$HOME/.local/state}/nix/profile/bin/miso"; do
    if [ -n "$c" ] && [ -x "$c" ]; then exe=$c; break; fi
  done
fi
[ -n "$exe" ] || fail "no miso on the PATH or in the nix profile: nix profile install . first"
real=$(realpath "$exe" 2>/dev/null || readlink -f "$exe")
case "$real" in
  /nix/store/*) ;;
  *) fail "$exe is $real, not a miso in the nix store" ;;
esac
tool=$(dirname "$(dirname "$real")")
if [ "$(id -u)" != 0 ] && [ -w "$tool" ]; then fail "$tool is writable: not a nix store as nix makes it"; fi

tmp=$(mktemp -d)
# ($MISO_HOME is not there yet: miso makes it)
export MISO_HOME=$tmp/home NO_COLOR=1 PATH="$(dirname "$exe"):$PATH"
cd "$tmp"
# every command miso help lists is run below: the commands that ran are
# kept, and checked against miso help at the end
ran=$tmp/commands-ran
: > "$ran"
record() { printf '%s\n' "$1" >> "$ran"; }
miso() { record "${1:-}"; command miso "$@"; }
# the store before, to compare with at the end: nothing may change in it
snapshot() { (cd "$tool" && find . | sort && cksum bin/miso*); }
snapshot > store.before
no_read_only() { # DIR: everything in it can be written (links have no mode of their own)
  ro=$(find "$1" ! -type l ! -perm -u+w | head -5)
  [ -z "$ro" ] || fail "$1 has files that cannot be written (copied from the store as they are there): $ro"
}

miso version
miso help > help.log || fail "miso help failed" help.log

# doctor: no problem found.  The store is not writable, and need not be
miso doctor > doctor.log 2>&1 || fail "miso doctor found problems with a miso installed with nix" doctor.log
grep -q "✓ writable: $MISO_HOME" doctor.log || fail "miso doctor did not check \$MISO_HOME" doctor.log
grep -q "✓ installed with nix: $tool" doctor.log || fail "miso doctor did not say miso is installed with nix" doctor.log
[ -d "$MISO_HOME" ] || fail "miso doctor did not make \$MISO_HOME"
# and it still fails for a $MISO_HOME that cannot be written
mkdir locked && chmod a-w locked
if [ "$(id -u)" != 0 ]; then
  if MISO_HOME=$tmp/locked miso doctor > doctor.log 2>&1; then fail "miso doctor is fine with a \$MISO_HOME it cannot write" doctor.log; fi
  grep -q "✗ writable: $tmp/locked" doctor.log || fail "miso doctor did not name the \$MISO_HOME it cannot write" doctor.log
fi
chmod u+w locked && rmdir locked

# new: every template, with nothing read-only in the project (the lynx
# template's apps are copied from the store), so it can be edited and removed
miso templates > templates.log || fail "miso templates failed" templates.log
for template in $(awk '$1 != "==>" { print $1 }' templates.log); do
  miso new "t-$template" --template "$template" > new.log 2>&1 || fail "miso new --template $template failed" new.log
  [ -f "t-$template/miso.yml" ] || fail "miso new --template $template made no miso.yml" new.log
  no_read_only "t-$template"
  rm -rf "t-$template" || fail "the project of miso new --template $template cannot be removed"
done
grep -q '^ *lynx ' templates.log || fail "no lynx template: its apps are what miso new copies from the store" templates.log

# a native program: build, run, test
miso new hello > /dev/null
cd hello
sed 's/^target: browser$/target: native/' miso.yml > miso.yml.new && mv miso.yml.new miso.yml
cat >> miso.yml <<'YML'
tests:
  pass:
    main: Pass
YML
printf 'module Main where\nmain :: IO ()\nmain = putStrLn "from the nix store"\n' > app/Main.hs
mkdir -p test
printf 'module Pass(main) where\nmain :: IO ()\nmain = putStrLn "pass"\n' > test/Pass.hs
miso install > install.log 2>&1 || fail "miso install failed" install.log
miso build > build.log 2>&1 || fail "miso build failed" build.log
[ -x dist/hello ] || fail "miso build made no dist/hello" build.log
out=$(miso run | tail -1 | tr -d '\r')
[ "$out" = "from the nix store" ] || fail "miso run printed: $out"
miso test > test.log 2>&1 || fail "miso test failed" test.log
# what a build copies from the tool's package database can be written too
no_read_only .miso
no_read_only "$MISO_HOME"

# dependencies: lock, add (from Hackage), list, update, vendor, remove
miso lock > lock.log 2>&1 || fail "miso lock failed" lock.log
[ -s miso.lock ] || fail "miso lock wrote no miso.lock" lock.log
miso add split > add.log 2>&1 || fail "miso add split failed" add.log
miso list > list.log 2>&1 || fail "miso list failed" list.log
grep -q '^  split ' list.log || fail "miso list does not show split" list.log
grep -q '^  base ' list.log || fail "miso list does not show the tool's packages" list.log
miso update > update.log 2>&1 || fail "miso update failed" update.log
miso vendor > vendor.log 2>&1 || fail "miso vendor failed" vendor.log
[ -d vendor/split ] || fail "miso vendor did not copy split" vendor.log
# (miso's source comes with the tool, not from a checkout)
[ -f vendor/miso/miso.cabal ] || fail "miso vendor did not copy miso" vendor.log
no_read_only vendor
miso remove split > remove.log 2>&1 || fail "miso remove split failed" remove.log
no_read_only "$MISO_HOME"

# mhs and mcabal, which are in the tool, with its package database
miso mhs --version > mhs.log 2>&1 || fail "miso mhs --version failed" mhs.log
miso mcabal --version > mcabal.log 2>&1 || fail "miso mcabal --version failed" mcabal.log
printf 'answer :: Int\nanswer = 42\n' >> app/Main.hs
printf 'import Main\nanswer + 1\n:quit\n' | miso repl > repl.log 2>&1 || fail "miso repl failed" repl.log
tr -d '\r' < repl.log | grep -q '> 43$' || fail "miso repl did not evaluate answer + 1" repl.log

# lsp: the language server answers initialize
lspmsg() { printf 'Content-Length: %s\r\n\r\n%s' "${#1}" "$1"; }
{ lspmsg '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"capabilities":{}}}'
  lspmsg '{"jsonrpc":"2.0","id":2,"method":"shutdown"}'
  lspmsg '{"jsonrpc":"2.0","method":"exit"}'; } | miso lsp > lsp.log 2> lsp.err || fail "miso lsp failed" lsp.err
grep -q '"hoverProvider"' lsp.log || fail "miso lsp did not answer initialize" lsp.log

# watch: type checks
wait_for() { # PATTERN LOG: wait up to two minutes for the line
  i=0
  while ! grep -q "$1" "$2" 2>/dev/null; do
    i=$((i + 1))
    [ $i -le 240 ] || return 1
    sleep 0.5
  done
}
record watch
command miso watch > watch.log 2>&1 &
pid=$!
wait_for 'All good' watch.log || { kill $pid 2>/dev/null; fail "miso watch did not type check" watch.log; }
kill $pid 2>/dev/null || true

# serve: a page from public/
mkdir -p public && echo '<html><body>served</body></html>' > public/index.html
record serve
command miso serve --port 8798 > serve.log 2>&1 &
pid=$!
page=
for i in 1 2 3 4 5 6 7 8 9 10; do
  page=$(curl -s --noproxy '*' http://127.0.0.1:8798/ || true)
  [ -n "$page" ] && break
  sleep 1
done
kill $pid 2>/dev/null || true
case "$page" in *served*) ;; *) fail "miso serve did not serve the page: $page" serve.log ;; esac

# dev and docs need emcc, and are for browser programs and libraries
# (scripts/template-test.sh and docs-test.sh, with emcc): here, their errors
if miso dev > dev.log 2>&1; then fail "miso dev served a native program" dev.log; fi
grep -q 'miso dev is for browser and Lynx targets' dev.log || fail "no error for miso dev of a native program" dev.log
if miso docs > docs.log 2>&1; then fail "miso docs documented a project with no library" docs.log; fi
grep -q 'has no library to document' docs.log || fail "no error for miso docs without a library" docs.log
# lint: hlint where it is installed, and an error where it is not
if command -v hlint > /dev/null; then
  miso lint > lint.log 2>&1 || [ $? -eq 1 ] || fail "miso lint failed" lint.log
else
  if miso lint > lint.log 2>&1; then fail "miso lint ran without hlint" lint.log; fi
  grep -q 'runs hlint, which is not installed' lint.log || fail "no error for miso lint without hlint" lint.log
fi

# clean: what the builds made, not the store
miso clean > clean.log 2>&1 || fail "miso clean failed" clean.log
[ ! -e dist ] && [ ! -e .miso ] || fail "miso clean left dist/ or .miso/" clean.log

# a library: cabal; and init, in a folder with sources
cd "$tmp"
mkdir -p greet/src
printf 'name: greet\nversion: 0.3.0\nlibrary:\n  source-dirs: [src]\n' > greet/miso.yml
printf 'module Greet (greet) where\ngreet :: String\ngreet = "hello"\n' > greet/src/Greet.hs
(cd greet && miso cabal > ../cabal.log 2>&1) || fail "miso cabal failed" cabal.log
grep -q '^  exposed-modules: Greet$' cabal.log || fail "miso cabal did not list the library's modules" cabal.log
mkdir initp
(cd initp && miso init --yes > ../init.log 2>&1) || fail "miso init failed" init.log
grep -q '^name: initp$' initp/miso.yml || fail "miso init did not name the project after its folder" init.log

# upgrade: nix upgrades a miso in the store.  miso says so, and does not
# download or run the installer (which could only fail there)
printf 'touch "%s/installer-ran"\n' "$tmp" > fake-install.sh
if MISO_INSTALL_URL="file://$tmp/fake-install.sh" miso upgrade > upgrade.log 2>&1; then fail "miso upgrade upgraded a miso in the nix store" upgrade.log; fi
grep -q 'nix profile upgrade miso' upgrade.log || fail "miso upgrade did not say how to upgrade with nix" upgrade.log
[ ! -e installer-ran ] || fail "miso upgrade ran the installer on a miso in the nix store" upgrade.log

# the commands of miso help, for the check below
commands="$(command miso help | awk '/^  [a-z]/ { print $1 }') templates help"
record help

# uninstall: asks first (without a terminal, --yes), then removes
# $MISO_HOME, and leaves the tool to nix
[ -d "$MISO_HOME/store" ] || fail "nothing in \$MISO_HOME/store for miso uninstall to remove"
if miso uninstall < /dev/null > uninstall.log 2>&1; then fail "miso uninstall did not ask first" uninstall.log; fi
grep -q 'run miso uninstall --yes' uninstall.log || fail "no error for miso uninstall without a terminal" uninstall.log
miso uninstall --yes > uninstall.log 2>&1 || fail "miso uninstall --yes failed" uninstall.log
grep -q "not $tool (installed with nix: nix profile remove miso)" uninstall.log || fail "miso uninstall did not leave the tool to nix" uninstall.log
[ ! -e "$MISO_HOME" ] || fail "miso uninstall left \$MISO_HOME" uninstall.log
command miso version > /dev/null || fail "miso does not run after miso uninstall, which is not to remove it from the store"

# nothing changed in the store
snapshot > store.after
cmp -s store.before store.after || { diff store.before store.after >&2 || true; fail "the nix store changed"; }
# every command of miso help ran
missing=
for c in $commands; do
  grep -qx -- "$c" "$ran" || missing="$missing $c"
done
[ -z "$missing" ] || fail "commands of miso help that this test does not run:$missing"
echo "nix install test: ok ($tool)"
