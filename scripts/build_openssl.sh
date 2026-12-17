#!/bin/bash
# Builds a static libcrypto for iOS device + simulator and packages
# Frameworks/OpenSSL.xcframework. Only libcrypto is needed by UxPlay.
# Out-of-tree build: the external/openssl submodule is never modified.
source "$(dirname "$0")/common.sh"

SRC="$EXTERNAL/openssl"
OUT="$BUILD/openssl"
[ -f "$SRC/Configure" ] || { echo "missing $SRC (run: git submodule update --init)"; exit 1; }

target_for() {
    case "$1:$2" in
        iphoneos:arm64) echo ios64-xcrun ;;
        iphonesimulator:arm64) echo iossimulator-arm64-xcrun ;;
        iphonesimulator:x86_64) echo iossimulator-x86_64-xcrun ;;
    esac
}

for slice in "${SLICES[@]}"; do
    plat="${slice%%:*}"; arch="${slice##*:}"
    dir="$OUT/$plat-$arch"
    if [ -f "$dir/libcrypto.a" ]; then log "OpenSSL $plat $arch: up to date"; continue; fi
    log "OpenSSL $plat $arch"
    rm -rf "$dir"; mkdir -p "$dir"
    ( cd "$dir" && perl "$SRC/Configure" "$(target_for "$plat" "$arch")" \
        no-shared no-apps no-tests no-docs no-engine no-dso no-async no-ui-console \
        no-ssl3 no-comp "$(min_flag "$plat")" >/dev/null \
      && make -j"$JOBS" build_generated >/dev/null && make -j"$JOBS" libcrypto.a >/dev/null )
done

log "Packaging OpenSSL.xcframework"
mkdir -p "$OUT/universal-sim" "$OUT/headers"
lipo -create "$OUT/iphonesimulator-arm64/libcrypto.a" "$OUT/iphonesimulator-x86_64/libcrypto.a" \
     -output "$OUT/universal-sim/libcrypto.a"
rm -rf "$OUT/headers/openssl"
mkdir -p "$OUT/headers/openssl"
cp "$SRC"/include/openssl/*.h "$OUT/headers/openssl/"
cp "$OUT"/iphoneos-arm64/include/openssl/*.h "$OUT/headers/openssl/"   # generated headers
rm -rf "$FRAMEWORKS/OpenSSL.xcframework"; mkdir -p "$FRAMEWORKS"
xcodebuild -create-xcframework \
    -library "$OUT/iphoneos-arm64/libcrypto.a" -headers "$OUT/headers" \
    -library "$OUT/universal-sim/libcrypto.a" -headers "$OUT/headers" \
    -output "$FRAMEWORKS/OpenSSL.xcframework" >/dev/null
log "done: $FRAMEWORKS/OpenSSL.xcframework"
