#!/bin/bash
# Builds ungive/mediaremote-adapter and copies it into the Dynamic Island tool, so Now Playing
# works with every app (browsers too), not just Music and Spotify. Run on a Mac with Xcode's
# command-line tools and CMake (brew install cmake), then rebuild the tool.
#
#   Scripts/fetch-mediaremote-adapter.sh [git-ref]
#
# mediaremote-adapter is BSD-3-Clause licensed; keep its LICENSE next to it (copied below).
set -euo pipefail
cd "$(dirname "$0")/.."
REF="${1:-master}"
DEST="Plugins/DynamicIsland/Resources/Island/MediaRemoteAdapter"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

git clone --depth 1 --branch "$REF" https://github.com/ungive/mediaremote-adapter.git "$WORK/src"
cmake -S "$WORK/src" -B "$WORK/build" -DCMAKE_BUILD_TYPE=Release -DCMAKE_OSX_ARCHITECTURES="arm64;x86_64"
cmake --build "$WORK/build" --config Release

FRAMEWORK="$(find "$WORK/build" -name 'MediaRemoteAdapter.framework' -type d -maxdepth 3 | head -1)"
SCRIPT="$(find "$WORK/src" -name 'mediaremote-adapter.pl' | head -1)"
[ -n "$FRAMEWORK" ] && [ -n "$SCRIPT" ] || { echo "Build output not found" >&2; exit 1; }

rm -rf "$DEST"
mkdir -p "$DEST"
cp -R "$FRAMEWORK" "$DEST/"
cp "$SCRIPT" "$DEST/"
cp "$WORK/src/LICENSE" "$DEST/LICENSE" 2>/dev/null || true
echo "Copied to $DEST. Rebuild the Dynamic Island tool to include it."
