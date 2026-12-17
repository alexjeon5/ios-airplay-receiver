#!/bin/bash
# Builds and runs the AMAudioDecoder self-test on macOS (AudioToolbox is shared with iOS).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/tests"; mkdir -p "$OUT"
clang -fobjc-arc -fmodules -Wall -O1 -I"$ROOT/AirMirror/Audio" \
    "$ROOT/tests/audio_decoder_selftest.m" "$ROOT/AirMirror/Audio/AMAudioDecoder.m" \
    -framework Foundation -framework AudioToolbox -framework AVFoundation \
    -o "$OUT/audio_decoder_selftest"
"$OUT/audio_decoder_selftest"
