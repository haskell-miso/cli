#!/bin/sh
# The website, in site/public/: the page (app/Main.hs, rendered by miso run)
# and static/.  Needs the miso CLI and a C compiler; then `miso serve` in
# site/ serves it.  It fails when the page leaves out a command that
# `miso help` lists.  demo/ has the scripts that make the terminal demo.
set -eu
cd "$(dirname "$0")"
rm -rf public
mkdir -p public
cp -R static/. public/
miso run
missing=$(NO_COLOR=1 miso help | sed -n 's/^  \([a-z][a-z]*\) .*/\1/p' | while read -r c; do
  grep -q "miso $c\\b" public/index.html || echo "$c"
done)
if [ -n "$missing" ]; then
  echo "site/app/Main.hs does not describe: $missing" >&2
  exit 1
fi
