#!/bin/bash
# Create a stable self-signed code-signing identity for local Slipstream builds.
# Reuse the same identity between local builds. macOS controls the grants.
set -euo pipefail
umask 077
NAME="Slipstream Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
if security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -Fq "\"$NAME\""; then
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
    -days 3650 -config "$TMP/openssl.cnf"
  openssl rand -hex 32 > "$TMP/password"
  # Use a Keychain-compatible PKCS#12 format on both LibreSSL and OpenSSL.
  openssl pkcs12 -export -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 \
    -out "$TMP/identity.p12" -inkey "$TMP/key.pem" -in "$TMP/cert.pem" \
    -passout "file:$TMP/password" -name "$NAME"
  security import "$TMP/identity.p12" -k "$KEYCHAIN" -P "$(cat "$TMP/password")" \
    -T /usr/bin/codesign >/dev/null
  echo "Created local signing identity: $NAME"
fi
cat <<EOF

Build a locally signed app:
  SLIPSTREAM_SIGN_IDENTITY="$NAME" bash scripts/package.sh

Use this identity only for local testing. It does not provide Apple verification.
Use a Developer ID Application identity and notarization for distribution.
EOF
