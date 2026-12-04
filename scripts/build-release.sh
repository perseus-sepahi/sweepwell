#!/bin/bash
# Builds the Release app for Apple silicon into dist/Sweepwell.app and installs it as
# /Applications/Sweepwell.app, replacing (and quitting) the copy there, so the Mac only ever
# has the latest build. INSTALL=0 skips the install.
#
# Signed with the maintainer's Developer ID when that certificate is in the keychain, which
# keeps Full Disk Access across rebuilds; otherwise ad-hoc signed, which needs no Apple
# developer account. scripts/build-direct.sh makes the notarized public download.
#
# Intermediate builds go to build.noindex/: Spotlight skips folders ending in .noindex, so
# Spotlight and Launchpad list only the installed app, not every build Xcode leaves behind.
set -euo pipefail
cd "$(dirname "$0")/.."
DEVELOPER_ID="Developer ID Application: MOHAMMADREZA SEPAHI (ZY74XX7D42)"
DERIVED=build.noindex/release
BUILT="$DERIVED/Build/Products/Release/Sweepwell.app"
INSTALLED=/Applications/Sweepwell.app

if security find-identity -v -p codesigning | grep -q "$DEVELOPER_ID"; then
    SIGNING=(CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="$DEVELOPER_ID" DEVELOPMENT_TEAM=ZY74XX7D42
             CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO OTHER_CODE_SIGN_FLAGS=--timestamp)
    SIGNED_WITH="Developer ID"
else
    SIGNING=(CODE_SIGN_IDENTITY="-")
    SIGNED_WITH="ad-hoc"
fi

xcodegen generate
xcodebuild -project Sweepwell.xcodeproj -scheme Sweepwell -configuration Release \
    -derivedDataPath "$DERIVED" "${SIGNING[@]}" CURRENT_PROJECT_VERSION="$(date +%Y%m%d%H%M)" \
    build | grep -E "error:|warning: |BUILD" || true
codesign --verify --deep --strict "$BUILT"

rm -rf dist/Sweepwell.app
mkdir -p dist
ditto "$BUILT" dist/Sweepwell.app
VERSION="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' dist/Sweepwell.app/Contents/Info.plist)"
echo "Built dist/Sweepwell.app $VERSION ($SIGNED_WITH, $(lipo -archs dist/Sweepwell.app/Contents/MacOS/Sweepwell))"

if [ "${INSTALL:-1}" = 1 ]; then
    if pgrep -f "$INSTALLED/Contents/MacOS/Sweepwell" >/dev/null; then
        osascript -e 'tell application id "com.williamsepahi.Sweepwell" to quit' >/dev/null 2>&1 || true
        for _ in $(seq 1 20); do pgrep -f "$INSTALLED/Contents/MacOS/Sweepwell" >/dev/null || break; sleep 0.5; done
        WAS_RUNNING=1
    fi
    rm -rf "$INSTALLED"
    ditto dist/Sweepwell.app "$INSTALLED"
    echo "Installed $INSTALLED $VERSION"
    if [ "${WAS_RUNNING:-0}" = 1 ]; then open "$INSTALLED"; fi
fi
