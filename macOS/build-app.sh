#!/bin/sh
set -eu
cd "$(dirname "$0")"
module_cache="${CLANG_MODULE_CACHE_PATH:-$PWD/.build/module-cache}"
export CLANG_MODULE_CACHE_PATH="$module_cache"
swift build -c release --cache-path "$PWD/.build/cache" --product ContinuityMac "$@"
binary_dir="$(swift build -c release --cache-path "$PWD/.build/cache" --show-bin-path "$@")"
bundle="$PWD/build/Continuity.app"
mirror_version=5.0.1
case "$(uname -m)" in
    arm64)
        mirror_arch=aarch64
        mirror_checksum=33611e51977a8289e2e124b220f727895181ef2eb9060e0987a4dc2db9cf0d6b
        ;;
    x86_64)
        mirror_arch=x86_64
        mirror_checksum=31a5467a9e907f162b093267cbbab1276f15c6e709c2ea8159566a8d165beb50
        ;;
esac
mirror_release="scrcpy-macos-$mirror_arch-v$mirror_version"
mirror_cache="$PWD/.build/mirroring"
mirror_archive="$mirror_cache/$mirror_release.tar.gz"
mkdir -p "$mirror_cache"
if [ ! -f "$mirror_archive" ]; then
    curl --fail --location --silent --show-error --retry 2 --max-time 120 \
        "https://github.com/Genymobile/scrcpy/releases/download/v$mirror_version/$mirror_release.tar.gz" \
        --output "$mirror_archive.partial"
    mv "$mirror_archive.partial" "$mirror_archive"
fi
printf '%s  %s\n' "$mirror_checksum" "$mirror_archive" | shasum -a 256 -c -
tar -xzf "$mirror_archive" -C "$mirror_cache"
mirror_files="$mirror_cache/$mirror_release"

mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Helpers" "$bundle/Contents/Resources/Mirroring"
cp -X Info.plist "$bundle/Contents/Info.plist"
cp -X "$binary_dir/ContinuityMac" "$bundle/Contents/MacOS/"
cp -X Resources/GalaxyM34.png "$bundle/Contents/Resources/"
cp -X Resources/AppIcon.icns "$bundle/Contents/Resources/"
sh NativeMirror/build-client.sh "$mirror_version" "$mirror_cache" "$bundle/Contents/Helpers/scrcpy"
cp -X "$mirror_files/scrcpy-server" "$mirror_files/scrcpy.png" "$mirror_files/disconnected.png" \
    "$mirror_files/LICENSE" "$bundle/Contents/Resources/Mirroring/"
# Finder, a file provider, or a copied binary can add extended attributes that
# invalidate an ad-hoc signature. The bundle is generated here, so clearing
# its metadata does not affect user files.
xattr -cr "$bundle" 2>/dev/null || true
codesign --force --sign "${CONTINUITY_SIGN_IDENTITY:--}" "$bundle/Contents/Helpers/scrcpy"
codesign --force --sign "${CONTINUITY_SIGN_IDENTITY:--}" "$bundle"
codesign --verify --strict "$bundle"
printf '%s\n' "$bundle"
