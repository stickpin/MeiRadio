#!/bin/bash
# Builds the Release app for both Apple silicon and Intel, and the two files for the update server.
#
#   scripts/release.sh          build/release/<version>/MeiRadio-<version>.zip and latest.json
#   scripts/release.sh --test   build/test/MeiRadio-<version>-test.zip only
#
# The app itself ends up in build/Build/Products/Release/MeiRadio.app.
# The version comes from the Xcode project, the notes from its section in CHANGELOG.md.
set -euo pipefail
cd "$(dirname "$0")/.."

setting() { sed -nE "s/^[[:space:]]*$1 = \"?([^\";]*)\"?;\$/\1/p" MeiRadio.xcodeproj/project.pbxproj | sort -u; }
VERSION="$(setting MARKETING_VERSION)"
MINIMUM="$(setting MACOSX_DEPLOYMENT_TARGET)"
[[ "$VERSION" =~ ^[0-9.]+$ && "$MINIMUM" =~ ^[0-9.]+$ ]] || {
    echo "MARKETING_VERSION and MACOSX_DEPLOYMENT_TARGET must be the same everywhere in the Xcode project." >&2; exit 1; }
APP="build/Build/Products/Release/MeiRadio.app"
NOTES="$(mktemp)"
trap 'rm -f "$NOTES"' EXIT

if [[ "${1:-}" == "--test" ]]; then
    ZIP="build/test/MeiRadio-$VERSION-test.zip"
else
    ZIP="build/release/$VERSION/MeiRadio-$VERSION.zip"
    awk -v head="## $VERSION" '/^## / { found = ($0 == head); next } found' CHANGELOG.md > "$NOTES"
    grep -q '[^[:space:]]' "$NOTES" || { echo "CHANGELOG.md has no section \"## $VERSION\"." >&2; exit 1; }
fi

rm -rf "$APP"
mkdir -p build
xcodebuild -project MeiRadio.xcodeproj -scheme MeiRadio -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath build \
    ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO CODE_SIGN_IDENTITY=- CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
    build > build/release.log 2>&1 || { grep -E "error:" build/release.log >&2; exit 1; }
codesign --verify --deep --strict "$APP"

mkdir -p "$(dirname "$ZIP")"
rm -f "$ZIP"
ditto -c -k --keepParent --norsrc "$APP" "$ZIP"
echo "MeiRadio $VERSION is in $APP"
if [[ "${1:-}" == "--test" ]]; then
    echo "To try it on another Mac: $ZIP"
    exit
fi
OUT="$(dirname "$ZIP")"
INFO="$OUT/latest.json"
rm -f "$INFO"
plutil -create xml1 "$INFO"
plutil -insert app -string "$(plutil -extract CFBundleIdentifier raw "$APP/Contents/Info.plist")" "$INFO"
plutil -insert version -string "$VERSION" "$INFO"
plutil -insert file -string "$(basename "$ZIP")" "$INFO"
plutil -insert size -integer "$(stat -f %z "$ZIP")" "$INFO"
plutil -insert sha256 -string "$(shasum -a 256 "$ZIP" | cut -d ' ' -f 1)" "$INFO"
plutil -insert minimumSystem -string "$MINIMUM" "$INFO"
# Without the blank line after the heading.
plutil -insert notes -string "$(sed '/[^[:space:]]/,$!d' "$NOTES")" "$INFO"
plutil -convert json -r "$INFO"
echo "For the update server: $OUT (upload the zip first, then latest.json)"
