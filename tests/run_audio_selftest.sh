#!/bin/bash
# macOS tests for the audio path (AudioToolbox / AVAudioEngine are shared with iOS).
#   tests/run_audio_selftest.sh          decoder self-test (ALAC / AAC-LC / AAC-ELD)
#   tests/run_audio_selftest.sh jitter   jitter-buffer test (real time, ~13 s, muted)
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/build/tests"; mkdir -p "$OUT"
CFLAGS=(-fobjc-arc -fmodules -Wall -O1 -I"$ROOT/AirMirror/Audio" -I"$ROOT/AirMirror/Bridge")
FW=(-framework Foundation -framework AudioToolbox -framework AVFoundation)
if [ "${1:-}" = "jitter" ]; then
    clang "${CFLAGS[@]}" "$ROOT/tests/audio_jitter_test.m" "$ROOT/AirMirror/Audio/AMAudioRenderer.m" \
        "$ROOT/AirMirror/Audio/AMAudioDecoder.m" "${FW[@]}" -o "$OUT/audio_jitter_test"
    "$OUT/audio_jitter_test"
else
    clang "${CFLAGS[@]}" "$ROOT/tests/audio_decoder_selftest.m" "$ROOT/AirMirror/Audio/AMAudioDecoder.m" \
        "${FW[@]}" -o "$OUT/audio_decoder_selftest"
    "$OUT/audio_decoder_selftest"
fi
