#!/bin/bash
# Signs TeamsWatcher.app with the best certificate in your keychain:
#   1. $TEAMSWATCHER_SIGN_ID, if set (a certificate name or its SHA-1)
#   2. a "Developer ID Application" certificate: hardened runtime and a secure timestamp,
#      ready for tools/notarize.sh
#   3. "TeamsWatcher Local Signing" (tools/make-signing-cert.sh)
#   4. ad hoc, and macOS treats each build as a new app
# The same certificate every time keeps macOS permissions across updates. An app already signed
# by the chosen certificate is left alone, so a notarization ticket stays valid.
#
#   tools/sign-app.sh path/to/TeamsWatcher.app
#   tools/sign-app.sh --check path/to/TeamsWatcher.app   exits 0 if it's already signed that way
set -uo pipefail

check=0
if [[ "${1:-}" == "--check" ]]; then check=1; shift; fi
app="${1:?usage: sign-app.sh [--check] path/to/TeamsWatcher.app}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
entitlements=""
for f in "$here/TeamsWatcher.entitlements" "$here/../TeamsWatcher.entitlements"; do
  if [[ -f "$f" ]]; then entitlements="$f"; break; fi
done

# Choose: id (what codesign gets), name (what Authority= shows), kind.
id="-"; name=""; kind="adhoc"
if [[ -n "${TEAMSWATCHER_SIGN_ID:-}" ]]; then
  id="$TEAMSWATCHER_SIGN_ID"
  line="$(security find-identity -p codesigning 2>/dev/null | grep -F -- "$id" | head -1)"
  name="$(printf '%s' "$line" | sed -n 's/.*"\(.*\)".*/\1/p')"
  [[ -n "$name" ]] || name="$id"
  if [[ "$name" == "Developer ID Application:"* ]]; then kind="devid"; else kind="other"; fi
else
  line="$(security find-identity -p codesigning -v 2>/dev/null | grep '"Developer ID Application: ' | head -1)"
  if [[ -n "$line" ]]; then
    # By SHA-1, so a renewed certificate with the same name isn't ambiguous.
    id="$(printf '%s' "$line" | awk '{print $2}')"
    name="$(printf '%s' "$line" | sed -n 's/.*"\(.*\)".*/\1/p')"
    kind="devid"
  elif security find-identity -p codesigning 2>/dev/null | grep -q '"TeamsWatcher Local Signing"'; then
    id="TeamsWatcher Local Signing"; name="$id"; kind="other"
  fi
fi

# Why this isn't a Developer ID signature, to go after "Signed with …".
why=""
if [[ "$kind" != "devid" && -z "${TEAMSWATCHER_SIGN_ID:-}" ]]; then
  line="$(security find-identity -p codesigning 2>/dev/null | grep '"Developer ID Application: ' | head -1)"
  if [[ -n "$line" ]]; then
    problem="$(printf '%s' "$line" | sed -n 's/.*(\(CSSMERR_[A-Z_]*\)).*/\1/p')"
    why="this Mac has a Developer ID certificate, but macOS doesn't accept it${problem:+ ($problem)}"
  elif security find-certificate -c "Developer ID Application: " >/dev/null 2>&1; then
    why="this Mac has the Developer ID certificate but not its private key"
  else
    why="no Developer ID certificate in this Mac's keychain"
  fi
fi

details="$(codesign -dvv "$app" 2>&1 || true)"
current="$(printf '%s\n' "$details" | sed -n 's/^Authority=//p' | head -1)"
signed_right() {
  [[ "$kind" != "adhoc" && "$current" == "$name" ]] || return 1
  codesign --verify --strict "$app" >/dev/null 2>&1 || return 1
  if [[ "$kind" == "devid" ]]; then printf '%s\n' "$details" | grep -q 'flags=.*runtime' || return 1; fi
}
if (( check )); then signed_right; exit $?; fi
if signed_right; then echo "Already signed with $name${why:+ ($why)}"; exit 0; fi

keychain_hint() {
  if [[ -n "${SSH_CONNECTION:-}" ]]; then
    echo "Over SSH the login keychain is locked. Run this first, or run setup in Terminal on the Mac:" >&2
    echo "  security unlock-keychain ~/Library/Keychains/login.keychain-db" >&2
  fi
}

if [[ "$kind" == "devid" ]]; then
  args=(--force --options runtime --timestamp)
  [[ -n "$entitlements" ]] && args+=(--entitlements "$entitlements")
  if codesign "${args[@]}" --sign "$id" "$app" 2>/dev/null; then echo "Signed with $name"; exit 0; fi
  echo "Couldn't sign with $name (keychain locked, or no network for Apple's timestamp)." >&2
  keychain_hint
  # Fall back to the local certificate, then ad hoc.
  if security find-identity -p codesigning 2>/dev/null | grep -q '"TeamsWatcher Local Signing"' \
     && codesign --force --sign "TeamsWatcher Local Signing" "$app" 2>/dev/null; then
    echo "Signed with TeamsWatcher Local Signing instead"; exit 0
  fi
elif [[ "$kind" == "other" ]]; then
  if codesign --force --sign "$id" "$app" 2>/dev/null; then echo "Signed with $name${why:+ ($why)}"; exit 0; fi
  echo "Couldn't sign with $name." >&2
  keychain_hint
fi
codesign --force --sign - "$app" || exit 1
echo "Signed ad hoc: macOS will ask for permissions again after this update."
