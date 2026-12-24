#!/bin/sh
# Unpack a release tarball, and use miso lsp in editors as a new user would:
# a new project in a git repository, the configurations of docs/manual.md,
# and the editor started above the project.  Neovim and Emacs run scripts
# (scripts/lsp-editor-test.lua, .el); Helix, which has none, runs in tmux.
# Usage: scripts/lsp-editor-test.sh miso-SYSTEM.tar.gz EDITOR..., where an
# EDITOR is an nvim, emacs (with haskell-mode) or hx.
set -eu
top=$(pwd)
tmp=$(mktemp -d)
tar -C "$tmp" -xzf "$1"
shift
export MISO_HOME="$tmp/home" PATH="$(ls -d "$tmp"/miso-*)/bin:$PATH"
export XDG_CONFIG_HOME="$tmp/xdg" XDG_DATA_HOME="$tmp/xdg" XDG_STATE_HOME="$tmp/xdg" XDG_CACHE_HOME="$tmp/cache"

# the configuration of the manual, in a language
manual() {
  sed -n '/^### miso lsp/,/^### miso docs/p' "$top/docs/manual.md" | sed -n '/^```'"$1"'$/,/^```$/p' | sed '/^```/d' > "$2"
  [ -s "$2" ] || { echo "lsp test: no $1 configuration in docs/manual.md" >&2; exit 1; }
}
mkdir -p "$tmp/xdg/helix" "$tmp/repo"
manual lua "$tmp/init.lua"
manual elisp "$tmp/init.el"
manual toml "$tmp/xdg/helix/languages.toml"

cd "$tmp/repo"
git init -q .
miso new hello
(cd hello && miso install)
cp hello/app/Main.hs "$tmp/Main.hs"

# Helix: keys in, and what the screen shows
mux() { tmux -L miso-lsp-test "$@"; }
keys() { mux send-keys "$@"; sleep 0.3; }
type() { mux send-keys -l "$1"; sleep 0.3; }
screen() { mux capture-pane -p; }
# wait until the screen has (or with !, does not have) a text (a
# grep pattern), trying
# COMMAND again every few seconds: ok MSG [!] TEXT [COMMAND...]
ok() {
  msg=$1 want=0
  shift
  if [ "$1" = ! ]; then want=1; shift; fi
  text=$1
  shift
  i=0
  while screen | grep -q -- "$text"; [ $? -ne $want ]; do
    i=$((i + 1))
    if [ $i -gt 120 ]; then echo "lsp test: $msg: not so, the screen is" >&2; screen >&2; return 1; fi
    if [ $# -gt 0 ] && [ $((i % 6)) -eq 1 ]; then "$@"; fi
    sleep 0.5
  done
  echo "ok: $msg"
}
search() { keys Escape; type "/$1"; keys Enter; }
hover() { keys Escape; keys Space; type k; }
helix() {
  mux kill-server 2>/dev/null || true
  mux new-session -d -x 180 -y 50 "'$1' hello/app/Main.hs; sleep 5"
  ok "Helix opens the file" 'module Main where' || return 1
  search 'app = component'
  ok "hover on component of miso has its type" 'component ::' hover || return 1
  keys Escape
  ok "no errors in a new project" ! '●' || return 1
  search 'component 0 update_'
  type gd
  ok "go to definition of update_" ' 19:1' || return 1
  # a new line at the end, not indented
  type geo; keys C-u; type startA
  ok "completion of startA has startApp" 'startApp *function' keys C-x || return 1
  keys Escape; keys Escape; type u
  type geo; keys C-u; type 'oops = nope'
  keys Escape; keys Escape; type :w; keys Enter
  ok "an error is shown, on save" 'undefined value: nope' || return 1
  ok "with its mark" '●' || return 1
  type u; type :w; keys Enter
  ok "and is gone when it is fixed" ! '●' || return 1
  type ':qa!'; keys Enter
  mux kill-server 2>/dev/null || true
}

for editor; do
  cp "$tmp/Main.hs" hello/app/Main.hs
  "$editor" --version | head -1
  case $(basename "$editor") in
    nvim*) "$editor" --headless -u "$tmp/init.lua" hello/app/Main.hs -c "luafile $top/scripts/lsp-editor-test.lua" ;;
    # (package-initialize: --batch alone does not do it)
    emacs*) "$editor" --batch -f package-initialize -l "$tmp/init.el" -l "$top/scripts/lsp-editor-test.el" ;;
    hx*) helix "$editor" ;;
    *) echo "lsp test: $editor is not an nvim, emacs or hx" >&2; exit 1 ;;
  esac || {
    echo "lsp test: failed with $("$editor" --version | head -1)" >&2
    tail -n 30 "$tmp"/xdg/nvim/lsp.log "$tmp"/cache/helix/helix.log 2>/dev/null >&2 || true
    mux kill-server 2>/dev/null || true
    exit 1
  }
done
