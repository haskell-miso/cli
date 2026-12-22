#!/bin/sh
# Draw site/demo/session.cast as site/static/terminal-light.svg and
# terminal-dark.svg (render.py), with python, pyte, fontTools and
# JetBrains Mono from nixpkgs.  The README shows them too.
set -eu
here=$(cd "$(dirname "$0")" && pwd)
py=$(nix build --no-link --print-out-paths --impure --expr \
  '(builtins.getFlake "nixpkgs").legacyPackages.${builtins.currentSystem}.python3.withPackages (p: [ p.pyte p.fonttools p.brotli ])')
fonts=$(nix build --no-link --print-out-paths nixpkgs#jetbrains-mono)
"$py/bin/python3" "$here/render.py" "$here/session.cast" "$fonts/share/fonts/truetype" "$here/../static"
