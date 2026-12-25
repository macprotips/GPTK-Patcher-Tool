#!/bin/bash
# Builds a universal release binary and assembles a runnable app bundle in build/.
# Usage: scripts/build-app.sh            (then open "build/GPTK Patcher Tool.app")
set -euo pipefail
cd "$(dirname "$0")/.."

source scripts/toolchain.sh

ARCHS=(--arch arm64 --arch x86_64)
LOG="$(mktemp)"
if ! swift build -c release "${ARCHS[@]}" >"$LOG" 2>&1; then
    cat "$LOG"; rm -f "$LOG"; exit 1
fi
tail -n 1 "$LOG"; rm -f "$LOG"
BIN="$(swift build -c release "${ARCHS[@]}" --show-bin-path)/GPTKPatcher"

APP="build/GPTK Patcher Tool.app"
rm -rf "$APP" build/GPTKPatcher.app "build/CrossOver GPTK Patcher.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/GPTKPatcher"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# The included MoltenVK, from scripts/build-moltenvk.sh. MOLTENVK_BUNDLE picks another build.
BUNDLE_SRC="${MOLTENVK_BUNDLE:-}"
if [ -z "$BUNDLE_SRC" ]; then
    BUNDLE_SRC="$(ls -td "$HOME/Library/Application Support/GPTKPatcher/MoltenVK-builds"/MoltenVK-standard-* 2>/dev/null | head -1 || true)"
fi
if [ -n "$BUNDLE_SRC" ] && [ -f "$BUNDLE_SRC/libMoltenVK.dylib" ]; then
    mkdir -p "$APP/Contents/Resources/MoltenVK/standard"
    cp "$BUNDLE_SRC/libMoltenVK.dylib" "$APP/Contents/Resources/MoltenVK/standard/"
    for extra in LICENSE NOTICE.txt; do
        [ -f "$BUNDLE_SRC/$extra" ] && cp "$BUNDLE_SRC/$extra" "$APP/Contents/Resources/MoltenVK/standard/"
    done
    echo "Packaged MoltenVK from $BUNDLE_SRC"
else
    echo "No MoltenVK build to package. Run scripts/build-moltenvk.sh standard first, or set MOLTENVK_BUNDLE." >&2
fi

# What KosmicKrisp needs: the switch, and the Vulkan loader from scripts/build-vulkan-loader.sh.
# VULKAN_LOADER picks another build.
LOADER_SRC="${VULKAN_LOADER:-}"
if [ -z "$LOADER_SRC" ]; then
    LOADER_SRC="$(ls -td "$HOME/Library/Application Support/GPTKPatcher/VulkanLoader-builds"/* 2>/dev/null | head -1 || true)"
fi
if [ -n "$LOADER_SRC" ] && [ -f "$LOADER_SRC/libvulkan.1.dylib" ]; then
    KK="$APP/Contents/Resources/KosmicKrisp"
    mkdir -p "$KK"
    cp "$LOADER_SRC/libvulkan.1.dylib" "$LOADER_SRC/LICENSE" "$LOADER_SRC/NOTICE.txt" "$KK/"
    xcrun clang -dynamiclib -arch x86_64 -arch arm64 -mmacosx-version-min=14.0 -O2 \
        -install_name @rpath/libMoltenVK.dylib kosmickrisp/switch.c -o "$KK/libMoltenVK.dylib"
    xcrun clang -arch x86_64 -arch arm64 -mmacosx-version-min=14.0 -O2 kosmickrisp/probe.c -o "$KK/vulkan-probe"
    echo "Packaged the Vulkan loader from $LOADER_SRC"
else
    echo "No Vulkan loader to package. Run scripts/build-vulkan-loader.sh first, or set VULKAN_LOADER." >&2
fi

# Nested code has to be signed before the app.
find "$APP/Contents/Resources" \( -name '*.dylib' -o -name vulkan-probe \) -print0 2>/dev/null |
    while IFS= read -r -d '' lib; do codesign --force --sign - "$lib"; done
codesign --force --sign - "$APP" >/dev/null
echo "Built $APP"
