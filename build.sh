#!/bin/bash
# Builds TeamsWatcher.app (Apple Silicon, macOS 14.2+). Needs Xcode Command Line Tools.
# Normally run by install.sh / teamswatcher-setup, which also installs the app.
set -euo pipefail
cd "$(dirname "$0")"

# ".noindex" keeps Spotlight from listing this build as a second TeamsWatcher.
BUILD="build.noindex"
APP="$BUILD/TeamsWatcher.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -swift-version 5 \
  -target arm64-apple-macos14.2 \
  -framework AppKit -framework Carbon -framework CoreAudio -framework UserNotifications -framework SwiftUI -framework EventKit -framework WebKit \
  -o "$APP/Contents/MacOS/TeamsWatcher" \
  main.swift Settings.swift Ask.swift Speakers.swift LiveCaptions.swift Library.swift Insights.swift Integrations.swift QuickSearch.swift Draft.swift Dictation.swift MeetingViews.swift Projects.swift Emails.swift Welcome.swift

cp Info.plist "$APP/Contents/Info.plist"

# App icon: scale AppIcon.png (1024x1024) into an iconset and compile it to .icns.
ICONSET="$BUILD/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z "$size" "$size" AppIcon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) AppIcon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# Fingerprint of the source, so setup can skip rebuilds (and keep macOS permissions).
cat main.swift Settings.swift Ask.swift Speakers.swift LiveCaptions.swift Library.swift Insights.swift Integrations.swift QuickSearch.swift Draft.swift Dictation.swift MeetingViews.swift Projects.swift Emails.swift Welcome.swift Info.plist AppIcon.png | shasum -a 256 | cut -c1-16 > "$APP/Contents/Resources/source-hash"

# Signed with the "TeamsWatcher Local Signing" certificate when it's in the keychain
# (tools/make-signing-cert.sh), so macOS keeps the app's permissions across builds.
# Otherwise ad hoc, and each build is a new app to macOS.
SIGN_ID="TeamsWatcher Local Signing"
if security find-identity -p codesigning 2>/dev/null | grep -q "\"$SIGN_ID\""; then
  # Homebrew's sandbox may not reach the keychain: fall back to ad hoc (setup re-signs it).
  codesign --force --sign "$SIGN_ID" "$APP" 2>/dev/null || codesign --force --sign - "$APP"
else
  codesign --force --sign - "$APP"
  echo "Signed ad hoc: macOS will ask for permissions again after this update."
  echo "Run tools/make-signing-cert.sh once so it remembers them."
fi

echo "Built $APP"
