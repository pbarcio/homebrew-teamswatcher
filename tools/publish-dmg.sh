#!/bin/bash
# Publishes dist/TeamsWatcher-<version>.dmg as a GitHub release. Everyone with the self-contained app is
# then offered it, so it has to be notarized and signed first.
#
#   tools/publish-dmg.sh 0.10.0 ["What's new"]
#
# Order: set the version in Info.plist and commit, tools/bundle-app.sh, tools/make-dmg.sh --notarize,
# try the disk image, then this.
set -euo pipefail
cd "$(dirname "$0")/.."
die() { echo "$*" >&2; exit 1; }
version="${1:-}"; [[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "Usage: tools/publish-dmg.sh <version> [\"What's new\"]"
dmg="dist/TeamsWatcher-$version.dmg"
[[ -f "$dmg" ]] || die "There's no $dmg: run tools/make-dmg.sh --notarize first."
xcrun stapler validate -q "$dmg" || die "$dmg isn't notarized: run tools/make-dmg.sh --notarize."
[[ -z "$(git status --porcelain)" ]] || die "Commit your changes first."
[[ "$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Info.plist)" == "$version" ]] || die "Info.plist has another version."
[[ -z "$(git log -1 --format=%H HEAD --not --remotes)" ]] || die "Push this commit first."
command -v gh >/dev/null || die "Needs GitHub's command line tool (gh), signed in."
gh release create "v$version" "$dmg" --target "$(git rev-parse HEAD)" --title "TeamsWatcher $version" \
  --notes "${2:-Download the disk image, open it and drag TeamsWatcher to Applications.}"
