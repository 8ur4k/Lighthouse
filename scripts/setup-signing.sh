#!/bin/bash
# Creates (once) a stable local code-signing identity for Lighthouse.
#
# Why: macOS privacy permissions (Full Disk Access, Bluetooth, Location...) are bound to the
# app's code-signing identity. Ad-hoc signatures change on every build, which would force the
# user to re-grant every permission after each update. A stable self-signed identity keeps
# permissions across updates, and lets the privileged helper verify that it is talking to a
# genuine Lighthouse build (same signing certificate).
#
# The identity lives in a dedicated keychain outside the repository:
#   ~/.lighthouse-signing/lighthouse-signing.keychain-db
set -euo pipefail

DIR="$HOME/.lighthouse-signing"
KC="$DIR/lighthouse-signing.keychain-db"
PASSFILE="$DIR/keychain.pass"
NAME="Lighthouse Local Code Signing"

mkdir -p "$DIR"
chmod 700 "$DIR"

if [[ -f "$KC" && -f "$PASSFILE" ]]; then
  PASS="$(cat "$PASSFILE")"
  security unlock-keychain -p "$PASS" "$KC" >/dev/null 2>&1 || true
  if security find-identity -p codesigning "$KC" 2>/dev/null | grep -q "$NAME"; then
    echo "Signing identity already present: $NAME"
    exit 0
  fi
  echo "Keychain exists but identity missing; recreating."
  security delete-keychain "$KC" >/dev/null 2>&1 || rm -f "$KC"
fi

PASS="$(openssl rand -hex 24)"
P12PASS="$(openssl rand -hex 16)"
printf '%s' "$PASS" > "$PASSFILE"
chmod 600 "$PASSFILE"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/cert.cnf" <<EOF
[ req ]
distinguished_name = dn
x509_extensions = ext
prompt = no
[ dn ]
CN = $NAME
O = Lighthouse Local
[ ext ]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
EOF

openssl req -x509 -newkey rsa:3072 -nodes -keyout "$TMP/key.pem" -out "$TMP/cert.pem" \
  -days 7300 -config "$TMP/cert.cnf" >/dev/null 2>&1
openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -out "$TMP/id.p12" \
  -passout "pass:$P12PASS" -name "$NAME" >/dev/null 2>&1

security create-keychain -p "$PASS" "$KC"
security set-keychain-settings "$KC"            # never auto-lock
security unlock-keychain -p "$PASS" "$KC"
security import "$TMP/id.p12" -k "$KC" -P "$P12PASS" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$PASS" "$KC" >/dev/null 2>&1

cp "$TMP/cert.pem" "$DIR/certificate.pem"
echo "Created signing identity: $NAME"
security find-identity -p codesigning "$KC" | grep "$NAME" || true
