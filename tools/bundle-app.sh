#!/bin/bash
# Builds the self-contained TeamsWatcher.app: the app with its own runtime inside, all signed with
# your Developer ID certificate. Doesn't install, upload or publish anything.
#
#   tools/bundle-app.sh            result: build.noindex/bundle/TeamsWatcher.app
#   tools/bundle-app.sh --reuse    keep the runtime from last time (only the app changed)
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="build.noindex/bundle"; APP="$OUT/TeamsWatcher.app"; RUNTIME="build.noindex/runtime"
id="$(security find-identity -p codesigning -v | awk '/"Developer ID Application: /{print $2; exit}')"
[[ -n "$id" ]] || { echo "No Developer ID certificate in the keychain." >&2; exit 1; }

./build.sh & app_job=$!
if [[ "${1:-}" != "--reuse" || ! -x "$RUNTIME/bin/ownscribe" ]]; then tools/bundle-runtime.sh "$RUNTIME"; fi
wait "$app_job"
rm -rf "$OUT"; mkdir -p "$OUT"
cp -R build.noindex/TeamsWatcher.app "$APP"
cp -cR "$RUNTIME" "$APP/Contents/Resources/runtime"

# From the inside out: every library and program, then the app around them.
sign() { codesign --force --options runtime --timestamp --sign "$id" "$@"; }
libs=()
while IFS= read -r -d '' f; do
  if file -b "$f" | grep -q '^Mach-O'; then libs+=("$f"); fi
done < <(find "$APP/Contents/Resources/runtime" -type f \( -name '*.so' -o -name '*.dylib' -o -perm -100 \) -print0)
echo "Signing ${#libs[@]} files..."
printf '%s\0' "${libs[@]}" | xargs -0 -n 12 -P 4 codesign --force --options runtime --timestamp --sign "$id" 2>/dev/null
for program in python3.12 ownscribe-audio; do
  sign --entitlements tools/runtime.entitlements "$APP/Contents/Resources/runtime/bin/$program" 2>/dev/null
done
sign --entitlements TeamsWatcher.entitlements "$APP" 2>/dev/null
codesign --verify --deep --strict "$APP"
echo "Built $APP ($(du -sh "$APP" | cut -f1 | tr -d ' ')), signed and verified"
