#!/bin/bash
# Builds every installable tool in Plugins/, signs it, zips it, and writes build-store/catalog.json.
#
#   Scripts/package-tools.sh <download-base-url>
#
# The base URL is where the zips will be downloadable from, e.g.
#   https://github.com/SambhavRijal/pocketknife/releases/download/v0.2.0
#
# Environment (all optional):
#   SIGN_IDENTITY   codesign identity to re-sign each bundle with (must match the app's certificate)
#   KEYCHAIN        keychain that holds SIGN_IDENTITY
#   XCODEBUILD_ARGS extra xcodebuild settings (CI passes the same signing settings as the app build)
set -euo pipefail
cd "$(dirname "$0")/.."

BASE_URL="${1:?usage: Scripts/package-tools.sh <download-base-url>}"
BASE_URL="${BASE_URL%/}"
OUT="build-store"
rm -rf "$OUT"
mkdir -p "$OUT/entries"

if command -v xcodegen >/dev/null 2>&1; then
  xcodegen generate --quiet
fi

for DIR in Plugins/*/; do
  TOOL="$(basename "$DIR")"
  [ -f "$DIR/store.json" ] || continue
  echo "==> $TOOL"

  # shellcheck disable=SC2086
  xcodebuild -project Pocketknife.xcodeproj -scheme "${TOOL}Plugin" -configuration Release \
    -derivedDataPath "$OUT/derived" ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
    ${XCODEBUILD_ARGS:-} build -quiet

  # The tool's bundle is the one declaring a PKPluginID (packages put their own resource
  # bundles in the same folder).
  BUNDLE=""
  for CANDIDATE in "$OUT"/derived/Build/Products/Release/*.bundle; do
    if /usr/libexec/PlistBuddy -c 'Print :PKPluginID' "$CANDIDATE/Contents/Info.plist" >/dev/null 2>&1; then
      BUNDLE="$CANDIDATE"
      break
    fi
  done
  [ -n "$BUNDLE" ] || { echo "No tool bundle was built for $TOOL" >&2; exit 1; }
  PLIST="$BUNDLE/Contents/Info.plist"
  ID="$(/usr/libexec/PlistBuddy -c 'Print :PKPluginID' "$PLIST")"
  VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$PLIST")"
  KITAPI="$(/usr/libexec/PlistBuddy -c 'Print :PKKitAPI' "$PLIST")"

  if [ -n "${SIGN_IDENTITY:-}" ]; then
    codesign --force --options runtime --timestamp=none \
      ${KEYCHAIN:+--keychain "$KEYCHAIN"} --sign "$SIGN_IDENTITY" "$BUNDLE"
  fi
  codesign --verify --strict --verbose=1 "$BUNDLE"

  ZIP_NAME="${TOOL}-${VERSION}.zip"
  ditto -c -k --keepParent "$BUNDLE" "$OUT/$ZIP_NAME"
  SHA="$(shasum -a 256 "$OUT/$ZIP_NAME" | awk '{print $1}')"
  SIZE="$(stat -f%z "$OUT/$ZIP_NAME")"

  # Optional artwork: Plugins/<Tool>/icon.png and screenshot-*.png become release assets.
  ART=()
  if [ -f "$DIR/icon.png" ]; then
    cp "$DIR/icon.png" "$OUT/$ID-icon.png"; ART+=("icon=$BASE_URL/$ID-icon.png")
  fi
  N=0
  for SHOT in "$DIR"/screenshot-*.png; do
    [ -f "$SHOT" ] || continue
    N=$((N + 1)); cp "$SHOT" "$OUT/$ID-screenshot-$N.png"; ART+=("screenshot=$BASE_URL/$ID-screenshot-$N.png")
  done

  python3 - "$DIR/store.json" "$OUT/entries/$ID.json" "${ART[@]+"${ART[@]}"}" <<PY
import json, sys, datetime
entry = json.load(open(sys.argv[1]))
for art in sys.argv[3:]:
    kind, url = art.split("=", 1)
    if kind == "icon":
        entry["icon"] = url
    else:
        entry.setdefault("screenshots", []).append(url)
entry.setdefault("released", datetime.date.today().isoformat())
entry.update({
    "id": "$ID",
    "version": "$VERSION",
    "kitAPI": int("$KITAPI"),
    "size": int("$SIZE"),
    "sha256": "$SHA",
    "url": "$BASE_URL/$ZIP_NAME",
})
json.dump(entry, open(sys.argv[2], "w"), indent=2)
PY
  # Next tool's bundle must not be mistaken for this one.
  mv "$BUNDLE" "$OUT/$(basename "$BUNDLE")"
done

python3 - "$OUT" <<'PY'
import json, glob, os, sys
out = sys.argv[1]
tools = [json.load(open(p)) for p in sorted(glob.glob(os.path.join(out, "entries", "*.json")))]
json.dump({"schema": 1, "tools": tools}, open(os.path.join(out, "catalog.json"), "w"), indent=2)
print(f"catalog.json: {len(tools)} tool(s)")
PY
