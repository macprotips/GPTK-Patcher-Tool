#!/bin/bash
# Builds a Developer ID-signed, notarized, stapled app and packages it as a zip in dist/.
# One-time setup (prompts for an app-specific password from appleid.apple.com):
#   xcrun notarytool store-credentials notary --apple-id you@example.com --team-id <TEAMID>
# Usage: scripts/release.sh
set -euo pipefail
cd "$(dirname "$0")/.."

IDENTITY="${IDENTITY:-Developer ID Application}"
PROFILE="${NOTARY_PROFILE:-notary}"

scripts/build-app.sh
APP="build/GPTK Patcher Tool.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"

echo "Signing with ${IDENTITY}..."
# KosmicKrisp requires the loader, switch and probe.
for part in MacOS/GPTKPatcher Resources/KosmicKrisp/{libvulkan.1.dylib,libMoltenVK.dylib,vulkan-probe}; do
    file="$APP/Contents/$part"
    for arch in arm64 x86_64; do
        lipo "$file" -verify_arch "$arch" || { echo "Missing $arch binary: $file." >&2; exit 1; }
    done
done
# Notarization needs nested code signed first, with its own hardened runtime and timestamp.
find "$APP/Contents/Resources" -name '*.dylib' -print0 2>/dev/null |
    while IFS= read -r -d '' lib; do
        echo "  $(basename "$(dirname "$lib")")/$(basename "$lib")"
        codesign --force --options runtime --timestamp --sign "$IDENTITY" "$lib"
    done
# The entitlement lets the probe load KosmicKrisp builds signed by others.
codesign --force --options runtime --timestamp --entitlements kosmickrisp/probe.entitlements \
    --sign "$IDENTITY" "$APP/Contents/Resources/KosmicKrisp/vulkan-probe"
codesign --force --options runtime --timestamp --sign "$IDENTITY" "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
"$APP/Contents/MacOS/GPTKPatcher" --cli --help >/dev/null

# Nothing goes in dist/ until it is notarized and stapled.
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
UPLOAD="$WORK/upload.zip"
ditto -c -k --keepParent "$APP" "$UPLOAD"

echo "Submitting to Apple for notarization..."
xcrun notarytool submit "$UPLOAD" --keychain-profile "$PROFILE" --wait

echo "Stapling..."
xcrun stapler staple "$APP"
xcrun stapler validate "$APP"
spctl --assess --type execute --verbose=2 "$APP"

mkdir -p dist
ZIP="dist/GPTK-Patcher-Tool-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
echo "Ready: $ZIP"
