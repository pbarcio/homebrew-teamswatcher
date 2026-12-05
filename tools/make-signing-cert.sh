#!/bin/bash
# Run once: makes a code signing certificate for TeamsWatcher in your login keychain, so every
# build is signed the same way and macOS keeps its permissions (Accessibility, Microphone,
# Calendar) across updates. Without it, each build is signed ad hoc and macOS treats every
# update as a new app.
#
# The certificate is self-signed and stays on this Mac. It only signs TeamsWatcher builds;
# it isn't trusted for anything else. Remove it any time in Keychain Access (search
# "TeamsWatcher Local Signing"), and builds go back to ad hoc signing.
set -euo pipefail

NAME="TeamsWatcher Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -q "\"$NAME\""; then
  echo "The \"$NAME\" certificate is already in your login keychain. Nothing to do."
  exit 0
fi

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
pass="$(/usr/bin/openssl rand -hex 16)"

cat > "$work/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF

/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 -config "$work/cert.cnf" \
  -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -name "$NAME" -inkey "$work/key.pem" -in "$work/cert.pem" \
  -out "$work/id.p12" -passout "pass:$pass" 2>/dev/null
# -T lets codesign use the key without asking each time.
security import "$work/id.p12" -k "$KEYCHAIN" -P "$pass" -T /usr/bin/codesign >/dev/null \
  || { echo "Couldn't add the certificate to your login keychain (is it locked?)." >&2; exit 1; }
if ! security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -q "\"$NAME\""; then
  echo "The certificate was added but codesign can't see it. Open Keychain Access and look for \"$NAME\"." >&2
  exit 1
fi

echo "Made the \"$NAME\" certificate in your login keychain."
echo "Now reinstall so TeamsWatcher is signed with it:"
echo "  ~/src/homebrew-teamswatcher/install.sh --rebuild"
echo "Then allow Accessibility (and the microphone, if asked) one last time."
