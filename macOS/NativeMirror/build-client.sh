#!/bin/sh
set -eu

project="$(cd "$(dirname "$0")/.." && pwd)"
mirror_version="$1"
mirror_cache="$2"
output="$3"
mirror_checksum=a24b996ac23d0f674d3237c00b39a97829d8acbe9e1657a6c216fd51ea488ee5
archive="$mirror_cache/scrcpy-source-$mirror_version.tar.gz"
if [ ! -f "$archive" ]; then
    curl --fail --location --silent --show-error --retry 2 --max-time 120 \
        "https://codeload.github.com/Genymobile/scrcpy/tar.gz/refs/tags/v$mirror_version" \
        --output "$archive.partial"
    mv "$archive.partial" "$archive"
fi
printf '%s  %s\n' "$mirror_checksum" "$archive" | shasum -a 256 -c -

prefix="${HOMEBREW_PREFIX:-}"
if [ -z "$prefix" ]; then
    case "$(uname -m)" in
        arm64) prefix=/opt/homebrew ;;
        x86_64) prefix=/usr/local ;;
    esac
fi
for package in sdl3 ffmpeg; do
    if [ ! -d "$prefix/opt/$package/include" ]; then
        printf '%s\n' "The native mirror client requires Homebrew's sdl3 and ffmpeg." >&2
        exit 1
    fi
done

scratch="$(mktemp -d "$mirror_cache/native.XXXXXX")"
trap 'rm -rf "$scratch"' EXIT
tar -xzf "$archive" -C "$scratch"
cd "$scratch/scrcpy-$mirror_version"
patch -s -p1 < "$project/NativeMirror/scrcpy-window.patch"
cd app

cat > "$scratch/config.h" <<CONFIG
#define SCRCPY_VERSION "$mirror_version"
#define PREFIX "$prefix"
#define PORTABLE 1
#define DEFAULT_LOCAL_PORT_RANGE_FIRST 27183
#define DEFAULT_LOCAL_PORT_RANGE_LAST 27199
#define HAVE_VIDEOTOOLBOX 1
#define HAVE_STRDUP 1
#define HAVE_ASPRINTF 1
#define HAVE_VASPRINTF 1
#define HAVE_NRAND48 1
#define HAVE_JRAND48 1
CONFIG

# Reuse upstream's portable client source list, plus its macOS implementations.
sources="$(sed -n "/^src = \[/,/^\]/s/^    '\(src\/[^']*\.c\)',/\1/p" meson.build)"
xcrun clang -fobjc-arc -O2 -mmacosx-version-min=13.0 -DNDEBUG -D_DARWIN_C_SOURCE \
    -I"$scratch" -Isrc -I"$project/NativeMirror" \
    -I"$prefix/opt/ffmpeg/include" -I"$prefix/opt/sdl3/include" \
    -L"$prefix/opt/ffmpeg/lib" -L"$prefix/opt/sdl3/lib" \
    $sources src/sys/unix/file.c src/sys/unix/process.c src/interop/interop_videotoolbox.c \
    "$project/NativeMirror/Chrome.m" \
    -lavformat -lavcodec -lavutil -lswresample -lSDL3 \
    -framework AppKit -framework CoreVideo -framework CoreMedia -framework VideoToolbox -framework Metal \
    -o "$output"
