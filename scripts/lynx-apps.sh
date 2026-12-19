#!/bin/sh
# Put the apps of the lynx template (miso new --template lynx) in a release:
# miso's sample-app-native hosts for iOS, Android and HarmonyOS, at the miso
# the release pins, in OUT/templates/lynx/.  They load the bundle miso build
# makes.  Their test scripts and READMEs, which are about miso's own sample
# app, stay out.
#
# flake.nix and scripts/build-release.sh run it.
# Usage: scripts/lynx-apps.sh MISO_SOURCE OUT
set -eu
src=$1/sample-app-native
out=$2/templates/lynx
mkdir -p "$out"
for app in android ios harmony; do
  [ -d "$src/$app" ] || { echo "lynx-apps: no $src/$app" >&2; exit 1; }
  cp -R "$src/$app" "$out/"
done
chmod -R u+w "$out"
rm -f "$out"/*/conformance-test.sh "$out"/*/README.md
