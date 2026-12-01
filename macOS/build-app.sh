#!/bin/sh
set -eu
cd "$(dirname "$0")"
module_cache="${CLANG_MODULE_CACHE_PATH:-$PWD/.build/module-cache}"
export CLANG_MODULE_CACHE_PATH="$module_cache"
swift build -c release --cache-path "$PWD/.build/cache" --product ContinuityMac "$@"
binary_dir="$(swift build -c release --cache-path "$PWD/.build/cache" --show-bin-path "$@")"
bundle="$PWD/build/Continuity.app"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
cp -X Info.plist "$bundle/Contents/Info.plist"
cp -X "$binary_dir/ContinuityMac" "$bundle/Contents/MacOS/"
cp -X Resources/GalaxyM34.png "$bundle/Contents/Resources/"
# Finder, a file provider, or a copied binary can add extended attributes that
# invalidate an ad-hoc signature. The bundle is generated here, so clearing
# its metadata does not affect user files.
xattr -cr "$bundle" 2>/dev/null || true
codesign --force --sign "${CONTINUITY_SIGN_IDENTITY:--}" "$bundle"
codesign --verify --strict "$bundle"
printf '%s\n' "$bundle"
