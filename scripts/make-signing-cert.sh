#!/bin/bash
# One-time: creates a self-signed "ClaudeHub Local Signing" code-signing identity in the login keychain.
# Signing with it keeps macOS permissions across rebuilds. Remove with:
#   security delete-identity -c "ClaudeHub Local Signing"
set -euo pipefail
if security find-identity -p codesigning | grep -q '"ClaudeHub Local Signing"'; then
  echo "Identity already exists."; exit 0
fi
OPENSSL=$(command -v /opt/homebrew/bin/openssl || command -v openssl)
TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
cat > "$TMP/c.cnf" <<'CNF'
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=ClaudeHub Local Signing
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
CNF
"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -keyout "$TMP/k.pem" -out "$TMP/c.pem" -days 3650 -config "$TMP/c.cnf" 2>/dev/null
PW=$("$OPENSSL" rand -hex 12)
LEGACY=""; "$OPENSSL" version | grep -q "^OpenSSL [3-9]" && LEGACY="-legacy"
"$OPENSSL" pkcs12 -export $LEGACY -inkey "$TMP/k.pem" -in "$TMP/c.pem" -out "$TMP/id.p12" -passout pass:"$PW" -name "ClaudeHub Local Signing"
security import "$TMP/id.p12" -k ~/Library/Keychains/login.keychain-db -P "$PW" -T /usr/bin/codesign
echo "Created ClaudeHub Local Signing identity."
