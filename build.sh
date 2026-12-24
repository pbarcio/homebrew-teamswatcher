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
  main.swift Settings.swift Ask.swift Speakers.swift LiveCaptions.swift Library.swift Insights.swift Integrations.swift QuickSearch.swift Draft.swift Dictation.swift MeetingViews.swift Projects.swift Emails.swift Home.swift Inbox.swift Prep.swift CallNames.swift Welcome.swift Setup.swift Updater.swift MenuBar.swift MenuIcon.swift Backup.swift Report.swift Reference.swift Theme.swift

cp Info.plist "$APP/Contents/Info.plist"
# Plus Jakarta Sans (SIL OFL, Fonts/OFL.txt), registered by the app at launch.
mkdir -p "$APP/Contents/Resources/Fonts"
cp Fonts/PlusJakartaSans.ttf Fonts/OFL.txt "$APP/Contents/Resources/Fonts/"

# The app's accent color, for macOS's own selections and switches. Compiled from Assets.xcassets with:
#   xcrun actool Assets/Assets.xcassets --compile Assets --platform macosx --minimum-deployment-target 14.2 \
#     --accent-color AccentColor --output-partial-info-plist /dev/null
cp Assets/Assets.car "$APP/Contents/Resources/"

# App icon: scale AppIcon.png (1024x1024) into an iconset and compile it to .icns.
# The two smallest sizes come from AppIcon-small.png, which has less detail.
ICONSET="$BUILD/AppIcon.iconset"
rm -rf "$ICONSET"
mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  art=AppIcon.png; if [[ $size -le 32 ]]; then art=AppIcon-small.png; fi
  sips -z "$size" "$size" "$art" --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  sips -z $((size * 2)) $((size * 2)) "$art" --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# Fingerprint of the source, so setup can skip rebuilds (and keep macOS permissions).
cat main.swift Settings.swift Ask.swift Speakers.swift LiveCaptions.swift Library.swift Insights.swift Integrations.swift QuickSearch.swift Draft.swift Dictation.swift MeetingViews.swift Projects.swift Emails.swift Home.swift Inbox.swift Prep.swift CallNames.swift Welcome.swift Setup.swift Updater.swift MenuBar.swift MenuIcon.swift Backup.swift Report.swift Reference.swift Theme.swift Assets/Assets.car Fonts/PlusJakartaSans.ttf Info.plist AppIcon.png AppIcon-small.png | shasum -a 256 | cut -c1-16 > "$APP/Contents/Resources/source-hash"

# Signed with your Developer ID certificate if it's in the keychain, else the
# "TeamsWatcher Local Signing" one (tools/make-signing-cert.sh), else ad hoc. The same
# certificate every build keeps macOS permissions. Homebrew's sandbox may not reach the
# keychain; setup signs the installed copy again.
tools/sign-app.sh "$APP"

echo "Built $APP"
