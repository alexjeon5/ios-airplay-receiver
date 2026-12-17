#!/bin/bash
# Builds an UNSIGNED AirMirror.ipa for sideloading (AltStore, LiveContainer, Sideloadly
# re-sign it on install). Works locally and on GitHub Actions (macOS runner).
#
#   scripts/build_ipa.sh            -> dist/AirMirror-<version>.ipa
#   MARKETING_VERSION=0.2.0 BUILD_NUMBER=42 scripts/build_ipa.sh   (CI overrides)
#
# Steps: submodules -> OpenSSL/libplist xcframeworks (cached in Frameworks/) ->
# patched UxPlay lib/ -> xcodegen -> xcodebuild archive (no signing) -> Payload/ zip.
source "$(dirname "$0")/common.sh"
cd "$ROOT"

command -v xcodegen >/dev/null || { echo "xcodegen not found (brew install xcodegen)"; exit 1; }

if [ ! -f external/UxPlay/lib/raop.c ] || [ ! -f external/openssl/Configure ] || [ ! -f external/libplist/src/plist.c ]; then
    log "Fetching submodules"
    git submodule update --init --depth 1
fi

[ -d Frameworks/OpenSSL.xcframework ] || "$ROOT/scripts/build_openssl.sh"
[ -d Frameworks/libplist.xcframework ] || "$ROOT/scripts/build_libplist.sh"
"$ROOT/scripts/prepare_uxplay.sh"

log "Generating Xcode project"
xcodegen generate --quiet

ARCHIVE="$BUILD/AirMirror.xcarchive"
rm -rf "$ARCHIVE"
log "Archiving (Release, unsigned)"
xcodebuild -project AirMirror.xcodeproj -scheme AirMirror -configuration Release \
    -sdk iphoneos -destination 'generic/platform=iOS' \
    -archivePath "$ARCHIVE" -derivedDataPath "$BUILD/DerivedData-archive" \
    CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" \
    ${MARKETING_VERSION:+MARKETING_VERSION=$MARKETING_VERSION} \
    ${BUILD_NUMBER:+CURRENT_PROJECT_VERSION=$BUILD_NUMBER} \
    archive > "$BUILD/archive.log" 2>&1 || { tail -40 "$BUILD/archive.log"; echo "archive failed (full log: $BUILD/archive.log)"; exit 1; }

APP="$ARCHIVE/Products/Applications/AirMirror.app"
[ -d "$APP" ] || { echo "AirMirror.app not found in archive"; exit 1; }
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Info.plist")"
BUILDNO="$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$APP/Info.plist")"

log "Packaging IPA"
STAGE="$BUILD/ipa"
rm -rf "$STAGE"; mkdir -p "$STAGE/Payload" "$ROOT/dist"
cp -R "$APP" "$STAGE/Payload/"
IPA="$ROOT/dist/AirMirror-$VERSION.ipa"
rm -f "$IPA"
( cd "$STAGE" && /usr/bin/zip -qry "$IPA" Payload )
log "done: $IPA ($VERSION build $BUILDNO, $(du -h "$IPA" | cut -f1))"
