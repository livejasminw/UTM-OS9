#!/bin/bash
# Fetches mGBA at a fixed commit and builds it as a static library for iPhone (arm64).
# Output: build/mgba/libmgba-all.a, headers in third_party/mgba/include and build/mgba/include.
set -euo pipefail

MGBA_REPO=https://github.com/mgba-emu/mgba.git
MGBA_COMMIT=c0cc8c24d12c43e1a5b36ff1aee52de10ba0dcc0

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC="$ROOT/third_party/mgba"
# MGBA_SDK=iphonesimulator MGBA_ARCH=x86_64 MGBA_BUILD=build/mgba-sim builds for the simulator instead
SDK="${MGBA_SDK:-iphoneos}"
ARCH="${MGBA_ARCH:-arm64}"
BUILD="$ROOT/${MGBA_BUILD:-build/mgba}"

if [ -f "$SRC/.duoadvance-patched" ]; then
    echo "mGBA source already fetched and patched"
else
if [ ! -d "$SRC/.git" ]; then
    rm -rf "$SRC"
    mkdir -p "$SRC"
    git -C "$SRC" init -q
    git -C "$SRC" remote add origin "$MGBA_REPO"
fi
git -C "$SRC" fetch -q --depth 1 origin "$MGBA_COMMIT"
git -C "$SRC" checkout -q --force FETCH_HEAD

python3 "$ROOT/scripts/patch_mgba.py" "$SRC"
touch "$SRC/.duoadvance-patched"
fi

cmake -S "$SRC" -B "$BUILD" -G "Unix Makefiles" \
    -DCMAKE_SYSTEM_NAME=iOS \
    -DCMAKE_OSX_SYSROOT="$SDK" \
    -DCMAKE_OSX_ARCHITECTURES="$ARCH" \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0 \
    -DCMAKE_BUILD_TYPE=Release \
    -DLIBMGBA_ONLY=ON \
    -DBUILD_STATIC=ON \
    -DBUILD_SHARED=OFF \
    -DM_CORE_GBA=ON \
    -DM_CORE_GB=ON \
    -DUSE_ZLIB=ON \
    -DUSE_FFMPEG=OFF \
    -DUSE_PNG=OFF \
    -DUSE_LIBZIP=OFF \
    -DUSE_MINIZIP=OFF \
    -DUSE_SQLITE3=OFF \
    -DUSE_ELF=OFF \
    -DUSE_LUA=OFF \
    -DUSE_JSON_C=OFF \
    -DUSE_FREETYPE=OFF \
    -DUSE_LZMA=OFF \
    -DUSE_DISCORD_RPC=OFF \
    -DUSE_EDITLINE=OFF \
    -DUSE_EPOXY=OFF \
    -DENABLE_SCRIPTING=OFF \
    -DENABLE_DEBUGGERS=OFF \
    -DENABLE_GDB_STUB=OFF \
    -DBUILD_GL=OFF \
    -DBUILD_GLES2=OFF \
    -DBUILD_GLES3=OFF \
    -DBUILD_QT=OFF \
    -DBUILD_SDL=OFF

cmake --build "$BUILD" --target mgba -j"$(sysctl -n hw.ncpu)"

# Gather mGBA and any bundled dependency it built into one archive for Xcode
LIBS=$(find "$BUILD" -name '*.a' ! -name 'libmgba-all.a')
echo "Static libraries: $LIBS"
rm -f "$BUILD/libmgba-all.a"
libtool -static -o "$BUILD/libmgba-all.a" $LIBS
ls -l "$BUILD/libmgba-all.a" "$BUILD/include/mgba/flags.h"
