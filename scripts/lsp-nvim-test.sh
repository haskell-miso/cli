#!/bin/sh
# Unpack a release tarball, and use miso lsp in a headless Neovim as a new
# user would: a new project, and the Neovim configuration of docs/manual.md,
# with the editor started above the project (scripts/lsp-nvim-test.lua).
# Usage: scripts/lsp-nvim-test.sh miso-SYSTEM.tar.gz NVIM...
set -eu
top=$(pwd)
tmp=$(mktemp -d)
tar -C "$tmp" -xzf "$1"
shift
export MISO_HOME="$tmp/home" PATH="$(ls -d "$tmp"/miso-*)/bin:$PATH"
export XDG_CONFIG_HOME="$tmp/xdg" XDG_DATA_HOME="$tmp/xdg" XDG_STATE_HOME="$tmp/xdg" XDG_CACHE_HOME="$tmp/xdg"
sed -n '/^### miso lsp/,/^### miso docs/p' "$top/docs/manual.md" | sed -n '/^```lua$/,/^```$/p' | sed '/^```/d' > "$tmp/init.lua"
[ -s "$tmp/init.lua" ] || { echo "lsp-nvim test: no Neovim configuration in docs/manual.md" >&2; exit 1; }
mkdir "$tmp/repo"
cd "$tmp/repo"
miso new hello
(cd hello && miso install)
for nvim; do
  "$nvim" --version | head -1
  "$nvim" --headless -u "${INIT:-$tmp/init.lua}" hello/app/Main.hs -c "luafile $top/scripts/lsp-nvim-test.lua" || {
    echo "lsp-nvim test: failed with $("$nvim" --version | head -1)" >&2
    cat "$tmp"/xdg/nvim/lsp.log 2>/dev/null | tail -30 >&2
    exit 1
  }
done
