#!/bin/bash
# Builds the Khronos Vulkan loader the app ships for KosmicKrisp, as a universal library.
#
#   scripts/build-vulkan-loader.sh [--ref vulkan-sdk-1.4.363.0] [--out DIR]
#
# KosmicKrisp only exports the entry points a loader calls, and Wine looks for the ordinary
# Vulkan ones, so the loader sits between them. A KosmicKrisp build may bring its own; this one
# is used instead so every build is reached the same way.
set -euo pipefail

ref="vulkan-sdk-1.4.363.0"
out="$HOME/Library/Application Support/GPTKPatcher/VulkanLoader-builds"
while [ $# -gt 0 ]; do
    case "$1" in
        --ref) ref="$2"; shift 2 ;;
        --out) out="$2"; shift 2 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done
command -v cmake >/dev/null || { echo "CMake is required to build the Vulkan loader." >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
echo "Cloning Vulkan-Loader ${ref}…"
git clone --quiet --depth 1 --branch "$ref" https://github.com/KhronosGroup/Vulkan-Loader.git "$work/src"
commit="$(git -C "$work/src" rev-parse --short HEAD)"

echo "Building…"
cmake -S "$work/src" -B "$work/build" -G Ninja -DUPDATE_DEPS=ON -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_OSX_ARCHITECTURES="x86_64;arm64" -DCMAKE_OSX_DEPLOYMENT_TARGET=14.0 \
    -DBUILD_TESTS=OFF >/dev/null
cmake --build "$work/build" >/dev/null

target="$out/$ref"
rm -rf "$target"
mkdir -p "$target"
cp "$(find "$work/build/loader" -name 'libvulkan.1.*.dylib' -type f | head -1)" "$target/libvulkan.1.dylib"
install_name_tool -id @rpath/libvulkan.1.dylib "$target/libvulkan.1.dylib"
cp "$work/src/LICENSE.txt" "$target/LICENSE"
cat > "$target/NOTICE.txt" <<NOTE
Vulkan loader $ref (commit $commit), unmodified, built from
https://github.com/KhronosGroup/Vulkan-Loader. Licensed under the Apache License 2.0,
included as LICENSE.
NOTE
lipo -info "$target/libvulkan.1.dylib"
echo "Built $target/libvulkan.1.dylib"
