#!/bin/bash
# Builds the self-contained TeamsWatcher.app: the app with its own runtime inside, all signed with
# your Developer ID certificate. Doesn't install, upload or publish anything.
#
#   tools/bundle-app.sh            result: build.noindex/bundle/TeamsWatcher.app
#   tools/bundle-app.sh --reuse    keep Python and its libraries from last time (ownscribe itself is always fresh)
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="build.noindex/bundle"; APP="$OUT/TeamsWatcher.app"; RUNTIME="build.noindex/runtime"
id="$(security find-identity -p codesigning -v | awk '/"Developer ID Application: /{print $2; exit}')"
[[ -n "$id" ]] || { echo "No Developer ID certificate in the keychain." >&2; exit 1; }

./build.sh & app_job=$!
if [[ "${1:-}" != "--reuse" || ! -x "$RUNTIME/bin/ownscribe" ]]; then
  tools/bundle-runtime.sh "$RUNTIME"
else
  tools/bundle-runtime.sh --ownscribe-only "$RUNTIME"
fi
wait "$app_job"
rm -rf "$OUT"; mkdir -p "$OUT"
cp -R build.noindex/TeamsWatcher.app "$APP"
cp -cR "$RUNTIME" "$APP/Contents/Resources/runtime"

# The transcription settings, by teamswatcher-setup's own rules (its "Writing ownscribe config" part).
cp ownscribe-config.toml "$APP/Contents/Resources/"
{
  cat <<'H'
#!/bin/bash
# Made from teamswatcher-setup by tools/bundle-app.sh.
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
step() { :; }
warn() { echo "Warning: $*"; }
OWN_CONFIG="$HOME/.config/ownscribe/config.toml"
CONFIG_TEMPLATE="$(cd "$(dirname "$0")" && pwd)/ownscribe-config.toml"
H
  awk '/^step "Writing ownscribe config"/{p=1} /^# -----/{if(p)exit} p' teamswatcher-setup
} > "$APP/Contents/Resources/write-config.sh"
bash -n "$APP/Contents/Resources/write-config.sh"
diff -rq -x __pycache__ ownscribe/src/ownscribe "$APP/Contents/Resources/runtime/lib/python3.12/site-packages/ownscribe" \
  || { echo "The app would ship an old ownscribe." >&2; exit 1; }
grep -q 'cp "$CONFIG_TEMPLATE" "$OWN_CONFIG"' "$APP/Contents/Resources/write-config.sh"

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
