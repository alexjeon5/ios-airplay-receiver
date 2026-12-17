#!/bin/bash
# Shared settings for the dependency build scripts.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
EXTERNAL="$ROOT/external"
BUILD="$ROOT/build"
FRAMEWORKS="$ROOT/Frameworks"
IOS_MIN="${IOS_MIN:-18.0}"
JOBS="${JOBS:-$(sysctl -n hw.ncpu)}"

# platform:arch pairs; the two simulator arches are lipo'd into one slice
SLICES=("iphoneos:arm64" "iphonesimulator:arm64" "iphonesimulator:x86_64")

min_flag() {
    case "$1" in
        iphoneos) echo "-mios-version-min=$IOS_MIN" ;;
        iphonesimulator) echo "-mios-simulator-version-min=$IOS_MIN" ;;
    esac
}

log() { printf '\033[1;34m==> %s\033[0m\n' "$*"; }
