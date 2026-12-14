#!/bin/bash
# The public download: Developer ID signed, notarized and stapled, as macOS/Direct/Sweepwell.dmg,
# plus macOS/Direct/appcast.xml, the signed update feed that installed copies read through Sparkle.
# Maintainer only: needs the certificate below, a "notary" keychain profile and Sweepwell's
# Sparkle key in the login keychain (account "sweepwell", see scripts/make-appcast.sh).
#
#   scripts/build-direct.sh        build, notarize, package, write the appcast
#
# Archive and export (not a plain build): the Developer ID export re-signs Sparkle's helper tools
# (Autoupdate, Updater.app, the XPC services) with this team's certificate and the hardened
# runtime, which notarization requires.
set -euo pipefail
cd "$(dirname "$0")/.."
IDENTITY="Developer ID Application: MOHAMMADREZA SEPAHI (ZY74XX7D42)"
OUT=macOS/Direct
DERIVED=build.noindex/direct
PACKAGES=build.noindex/SourcePackages
ARCHIVE="$DERIVED/Sweepwell.xcarchive"
EXPORT="$DERIVED/export"
APP="$EXPORT/Sweepwell.app"
BUILD="${BUILD:-$(date +%Y%m%d%H%M)}"

xcodegen generate
rm -rf "$DERIVED"
xcodebuild -project Sweepwell.xcodeproj -scheme Sweepwell -configuration Release -derivedDataPath "$DERIVED" \
    -clonedSourcePackagesDirPath "$PACKAGES" -archivePath "$ARCHIVE" -destination "generic/platform=macOS" \
    CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Developer ID Application" DEVELOPMENT_TEAM=ZY74XX7D42 \
    CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO OTHER_CODE_SIGN_FLAGS=--timestamp \
    CURRENT_PROJECT_VERSION="$BUILD" archive | grep -E "error:|ARCHIVE" || true
[ -d "$ARCHIVE" ] || { echo "Archive failed" >&2; exit 1; }
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$OUT/export.plist" -exportPath "$EXPORT" \
    | grep -E "error:|EXPORT" || true

codesign --verify --deep --strict "$APP"
if codesign -d --entitlements - "$APP" 2>/dev/null | grep -q get-task-allow; then echo "REFUSED: get-task-allow" >&2; exit 1; fi
[ -d "$APP/Contents/Frameworks/Sparkle.framework" ] || { echo "REFUSED: the download has no updater" >&2; exit 1; }
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$APP/Contents/Info.plist")" = "$BUILD" ] || { echo "REFUSED: build number mismatch" >&2; exit 1; }

# Notarize and staple the app itself, so a copy that Sparkle installs (outside the disk image)
# passes Gatekeeper even offline; then the disk image around it.
ZIP="$DERIVED/Sweepwell.zip"
ditto -c -k --keepParent "$APP" "$ZIP"
xcrun notarytool submit "$ZIP" --keychain-profile notary --wait
xcrun stapler staple "$APP"

mkdir -p "$OUT"
STAGE=$(mktemp -d)
ditto "$APP" "$STAGE/Sweepwell.app"
ln -s /Applications "$STAGE/Applications"
rm -f "$OUT/Sweepwell.dmg"
hdiutil create -volname Sweepwell -srcfolder "$STAGE" -format UDZO -ov "$OUT/Sweepwell.dmg" >/dev/null
rm -rf "$STAGE"
codesign --sign "$IDENTITY" --timestamp "$OUT/Sweepwell.dmg"
xcrun notarytool submit "$OUT/Sweepwell.dmg" --keychain-profile notary --wait
xcrun stapler staple "$OUT/Sweepwell.dmg"
spctl -a -vvv -t open --context context:primary-signature "$OUT/Sweepwell.dmg"

scripts/make-appcast.sh "$OUT/Sweepwell.dmg" "$VERSION" "$BUILD"
shasum -a 256 "$OUT/Sweepwell.dmg"
echo "Sweepwell $VERSION (build $BUILD): $OUT/Sweepwell.dmg and $OUT/appcast.xml"
