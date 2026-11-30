#!/usr/bin/env bash
set -euo pipefail

TRUST_CERT=false
CERT_NAME="TriSwarm Local CodeSign"
for arg in "$@"; do
  case "$arg" in
    --trust) TRUST_CERT=true ;;
    *) CERT_NAME="$arg" ;;
  esac
done
KEYCHAIN_PATH="${HOME}/Library/Keychains/login.keychain-db"

if security find-identity -p codesigning "$KEYCHAIN_PATH" 2>/dev/null | grep -Fq "\"$CERT_NAME\""; then
  echo "[setup-local-codesign] Certificate '$CERT_NAME' already exists in $KEYCHAIN_PATH"
  exit 0
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

EXT_CFG="$TMP_DIR/ext.cnf"
cat > "$EXT_CFG" <<EOF
[req]
distinguished_name = dn
x509_extensions = v3_codesign
prompt = no

[dn]
CN = $CERT_NAME

[v3_codesign]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

OPENSSL_BIN="/usr/bin/openssl"
if [ ! -x "$OPENSSL_BIN" ]; then
  OPENSSL_BIN="openssl"
fi

echo "[setup-local-codesign] Generating self-signed Code Signing certificate '$CERT_NAME'..."
"$OPENSSL_BIN" req -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 \
  -config "$EXT_CFG" \
  -keyout "$TMP_DIR/key.pem" \
  -out "$TMP_DIR/cert.pem" >/dev/null 2>&1

P12_PASS="triswarm-local-$(uuidgen)"
if "$OPENSSL_BIN" pkcs12 -help 2>&1 | grep -q -- "-legacy"; then
  "$OPENSSL_BIN" pkcs12 -export -legacy \
    -inkey "$TMP_DIR/key.pem" \
    -in "$TMP_DIR/cert.pem" \
    -out "$TMP_DIR/cert.p12" \
    -name "$CERT_NAME" \
    -passout "pass:$P12_PASS" >/dev/null 2>&1
else
  "$OPENSSL_BIN" pkcs12 -export \
    -inkey "$TMP_DIR/key.pem" \
    -in "$TMP_DIR/cert.pem" \
    -out "$TMP_DIR/cert.p12" \
    -name "$CERT_NAME" \
    -passout "pass:$P12_PASS" >/dev/null 2>&1
fi

echo "[setup-local-codesign] Importing identity into $KEYCHAIN_PATH..."
security import "$TMP_DIR/cert.p12" \
  -k "$KEYCHAIN_PATH" \
  -P "$P12_PASS" \
  -T /usr/bin/codesign \
  -T /usr/bin/security >/dev/null

if [ "$TRUST_CERT" = true ]; then
  echo "[setup-local-codesign] Trusting '$CERT_NAME' for Code Signing (macOS will prompt for Touch ID / password)..."
  if ! security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN_PATH" "$TMP_DIR/cert.pem"; then
    echo "[setup-local-codesign] Warning: trust setting was not added automatically." >&2
    echo "  You can open Keychain Access, double-click '$CERT_NAME' -> Trust -> Code Signing -> Always Trust." >&2
  fi
fi

if security find-identity -p codesigning "$KEYCHAIN_PATH" 2>/dev/null | grep -Fq "\"$CERT_NAME\""; then
  echo "[setup-local-codesign] Ready: '$CERT_NAME' is available for codesigning."
  echo "  (Optional: in Keychain Access, double-click '$CERT_NAME' -> Trust -> Code Signing -> Always Trust)"
else
  echo "[setup-local-codesign] Failed: '$CERT_NAME' not found after import." >&2
  exit 1
fi
