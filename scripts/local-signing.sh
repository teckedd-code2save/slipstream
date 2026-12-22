#!/bin/bash
# Create a stable self-signed code-signing identity for local Slipstream builds.
# This keeps macOS privacy grants attached to the same app identity across
# rebuilds. Public distribution still requires Developer ID + notarization.
set -euo pipefail
NAME="${1:-Slipstream Local Signing}"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
if security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -q "\"$NAME\""; then
  echo "Signing identity already exists: $NAME"
else
  TMP="$(mktemp -d)"
  trap 'rm -rf "$TMP"' EXIT
  cat > "$TMP/openssl.cnf" <<EOF
[ req ]
distinguished_name = dn
x509_extensions = ext
prompt = no
[ dn ]
CN = $NAME
O = Slipstream Local
[ ext ]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
EOF
  openssl req -x509 -newkey rsa:2048 -nodes -keyout "$TMP/key.pem" -out "$TMP/cert.pem" \
    -days 3650 -config "$TMP/openssl.cnf" 2>/dev/null
  openssl pkcs12 -export -legacy -out "$TMP/identity.p12" -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
    -passout pass:slipstream -name "$NAME" 2>/dev/null
  security import "$TMP/identity.p12" -k "$KEYCHAIN" -P slipstream \
    -T /usr/bin/codesign -T /usr/bin/security -A >/dev/null
  echo "Created local signing identity: $NAME"
fi
cat <<EOF

Build a locally signed app:
  SLIPSTREAM_SIGN_IDENTITY="$NAME" bash scripts/package.sh

Gatekeeper still treats self-signed certificates as untrusted until you mark
this certificate as trusted in Keychain Access (login keychain -> certificate
"$NAME" -> Get Info -> Trust -> Always Trust). Locally built apps are not
quarantined and open without that step; trusting the certificate also covers
downloaded or copied local builds. Never use this identity for public releases.
EOF
