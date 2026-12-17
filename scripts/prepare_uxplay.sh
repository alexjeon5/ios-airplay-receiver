#!/bin/bash
# Copies external/UxPlay/lib to build/uxplay/lib and applies patches/UxPlay/*.patch,
# so the UxPlay submodule itself is never modified (same idea as the Android port).
# Only lib/ is used: renderers/ and uxplay.cpp are not copied.
source "$(dirname "$0")/common.sh"

SRC="$EXTERNAL/UxPlay"
OUT="$BUILD/uxplay"
[ -f "$SRC/lib/raop.c" ] || { echo "missing $SRC (run: git submodule update --init)"; exit 1; }

rm -rf "$OUT"; mkdir -p "$OUT"
cp -R "$SRC/lib" "$OUT/lib"
cp "$SRC/LICENSE" "$OUT/LICENSE"
( cd "$OUT" && git init -q . )
shopt -s nullglob
for p in "$ROOT"/patches/UxPlay/*.patch; do
    log "applying $(basename "$p")"
    git -C "$OUT" apply --whitespace=nowarn "$p"
done
rm -rf "$OUT/.git"
log "UxPlay lib ready: $OUT/lib ($(git -C "$SRC" rev-parse --short HEAD))"
