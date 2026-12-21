#!/bin/bash
# Sends TeamsWatcher.app to Apple's notary service and staples the ticket to it, so it opens on
# any Mac without a warning, and makes a zip to share. Only needed for a copy you hand to someone:
# an app built on a Mac opens there without it.
#
# Needs the app signed with a Developer ID certificate (setup does that when one is in your
# keychain) and a notarytool keychain profile, made once with xcrun notarytool store-credentials.
#
#   tools/notarize.sh [path/to/TeamsWatcher.app]   default: the installed copy
#   TEAMSWATCHER_NOTARY_PROFILE=name tools/notarize.sh   default profile: teamswatcher-notary
set -euo pipefail
die()  { printf '\033[1;31mError:\033[0m %s\n' "$*" >&2; exit 1; }
warn() { printf '\033[1;33mWarning:\033[0m %s\n' "$*"; }
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
profile="${TEAMSWATCHER_NOTARY_PROFILE:-teamswatcher-notary}"

app="${1:-}"
if [[ -z "$app" ]]; then
  for c in "/Applications/TeamsWatcher.app" "$HOME/Applications/TeamsWatcher.app" "$here/../build.noindex/TeamsWatcher.app"; do
    if [[ -d "$c" ]]; then app="$c"; break; fi
  done
fi
[[ -d "$app" ]] || die "No TeamsWatcher.app found. Pass its path."

details="$(codesign -dvv "$app" 2>&1 || true)"
grep -q '^Authority=Developer ID Application:' <<<"$details" \
  || die "$app isn't signed with a Developer ID certificate. Run: $here/sign-app.sh \"$app\""
grep -q 'flags=.*runtime' <<<"$details" || die "$app is signed without the hardened runtime. Run: $here/sign-app.sh \"$app\""
codesign --verify --strict --deep "$app" || die "The signature doesn't verify. Run: $here/sign-app.sh \"$app\""

if [[ -n "${SSH_CONNECTION:-}" ]]; then
  echo "Over SSH: if notarytool can't read the profile, run security unlock-keychain ~/Library/Keychains/login.keychain-db first."
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
ditto -c -k --keepParent "$app" "$work/upload.zip"
echo "Sending $app to Apple's notary service (usually a few minutes)..."
out="$(xcrun notarytool submit "$work/upload.zip" --keychain-profile "$profile" --wait --output-format json 2>&1)" \
  || { printf '%s\n' "$out" >&2; die "notarytool couldn't submit it (profile \"$profile\")."; }
if ! grep -q '"status" *: *"Accepted"' <<<"$out"; then
  printf '%s\n' "$out" >&2
  sub="$(sed -n 's/.*"id" *: *"\([^"]*\)".*/\1/p' <<<"$out" | head -1)"
  [[ -n "$sub" ]] && xcrun notarytool log "$sub" --keychain-profile "$profile" >&2 || true
  die "Apple didn't accept it; the log above says why."
fi

xcrun stapler staple "$app"
spctl --assess --type execute -vv "$app" || warn "Gatekeeper's check didn't pass; see above."

version="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist" 2>/dev/null || echo build)"
mkdir -p "$here/../dist"
zip="$(cd "$here/.." && pwd)/dist/TeamsWatcher-$version.zip"
rm -f "$zip"
ditto -c -k --keepParent "$app" "$zip"
echo "Notarized and stapled. To share: $zip"
