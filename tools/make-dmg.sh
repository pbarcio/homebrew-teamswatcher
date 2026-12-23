#!/bin/bash
# Makes the disk image people download: TeamsWatcher.app and a shortcut to Applications.
#
#   tools/make-dmg.sh                 builds dist/TeamsWatcher-<version>.dmg from build.noindex/bundle
#   tools/make-dmg.sh --notarize      also uploads it to Apple's notary service and staples the ticket
#
# Run tools/bundle-app.sh first. Publishes nothing.
set -euo pipefail
cd "$(dirname "$0")/.."
APP="build.noindex/bundle/TeamsWatcher.app"
[[ -d "$APP" ]] || { echo "Run tools/bundle-app.sh first." >&2; exit 1; }
codesign --verify --deep --strict "$APP"
version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Contents/Info.plist")"
id="$(security find-identity -p codesigning -v | awk '/"Developer ID Application: /{print $2; exit}')"
stage="$(mktemp -d)"; trap 'rm -rf "$stage"' EXIT
cp -cR "$APP" "$stage/" 2>/dev/null || cp -R "$APP" "$stage/"
ln -s /Applications "$stage/Applications"
mkdir -p dist; dmg="dist/TeamsWatcher-$version.dmg"
hdiutil create -quiet -ov -volname "TeamsWatcher" -srcfolder "$stage" -format ULMO "$dmg"
codesign --force --timestamp --sign "$id" "$dmg"
if [[ "${1:-}" == "--notarize" ]]; then
  profile="${TEAMSWATCHER_NOTARY_PROFILE:-teamswatcher-notary}"
  xcrun notarytool submit "$dmg" --keychain-profile "$profile" --wait | tee "$stage/notary.txt"
  grep -q 'status: Accepted' "$stage/notary.txt" || {
    xcrun notarytool log "$(awk '/ id:/{print $2; exit}' "$stage/notary.txt")" --keychain-profile "$profile" >&2; exit 1; }
  xcrun stapler staple "$dmg"
fi
echo "$dmg ($(du -h "$dmg" | cut -f1 | tr -d ' '))"
