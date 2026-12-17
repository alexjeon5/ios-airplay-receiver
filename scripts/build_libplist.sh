#!/bin/bash
# Builds libplist (C API only) for iOS device + simulator without autotools
# (same approach as jqssun/android-airplay-server) and packages
# Frameworks/libplist.xcframework.
source "$(dirname "$0")/common.sh"

SRC="$EXTERNAL/libplist"
OUT="$BUILD/libplist"
VERSION="$(git -C "$SRC" describe --tags 2>/dev/null || echo 2.8.1)"
[ -f "$SRC/src/plist.c" ] || { echo "missing $SRC (run: git submodule update --init)"; exit 1; }

SOURCES=(src/base64.c src/bplist.c src/bytearray.c src/common.c src/hashtable.c src/jplist.c
         src/jsmn.c src/oplist.c src/out-default.c src/out-limd.c src/out-plutil.c src/plist.c
         src/ptrarray.c src/time64.c src/xplist.c
         libcnary/cnary.c libcnary/node.c libcnary/node_list.c)
DEFINES=(-DPACKAGE_VERSION="\"$VERSION\"" -DHAVE_STRNDUP -DHAVE_GMTIME_R -DHAVE_LOCALTIME_R
         -DHAVE_STRPTIME -DHAVE_TIMEGM -DHAVE_TM_TM_GMTOFF -DHAVE_TM_TM_ZONE)

for slice in "${SLICES[@]}"; do
    plat="${slice%%:*}"; arch="${slice##*:}"
    dir="$OUT/$plat-$arch"
    log "libplist $plat $arch"
    rm -rf "$dir"; mkdir -p "$dir/obj"
    sdk="$(xcrun --sdk "$plat" --show-sdk-path)"
    for f in "${SOURCES[@]}"; do
        xcrun --sdk "$plat" clang -c -O2 -arch "$arch" -isysroot "$sdk" "$(min_flag "$plat")" \
            -fvisibility=hidden -w "${DEFINES[@]}" \
            -I"$SRC/include" -I"$SRC/src" -I"$SRC/libcnary/include" \
            "$SRC/$f" -o "$dir/obj/$(echo "$f" | tr / _).o"
    done
    xcrun ar rcs "$dir/libplist-2.0.a" "$dir"/obj/*.o
done

log "Packaging libplist.xcframework"
mkdir -p "$OUT/universal-sim" "$OUT/headers/plist"
lipo -create "$OUT/iphonesimulator-arm64/libplist-2.0.a" "$OUT/iphonesimulator-x86_64/libplist-2.0.a" \
     -output "$OUT/universal-sim/libplist-2.0.a"
cp "$SRC/include/plist/plist.h" "$OUT/headers/plist/"
rm -rf "$FRAMEWORKS/libplist.xcframework"; mkdir -p "$FRAMEWORKS"
xcodebuild -create-xcframework \
    -library "$OUT/iphoneos-arm64/libplist-2.0.a" -headers "$OUT/headers" \
    -library "$OUT/universal-sim/libplist-2.0.a" -headers "$OUT/headers" \
    -output "$FRAMEWORKS/libplist.xcframework" >/dev/null
log "done: $FRAMEWORKS/libplist.xcframework ($VERSION)"
