#!/bin/zsh
# One-time setup: makes a local code-signing certificate for Mic Drop, in its own keychain.
# With a stable certificate, macOS keeps the "System Audio Recording" permission after each rebuild.
# Without it, build.sh uses an ad-hoc signature and macOS asks again after every build.
# The key and its password stay on this Mac, outside the repository.
set -euo pipefail
DIR="$HOME/.micdrop-signing"
KC="$DIR/signing.keychain-db"
NAME="Mic Drop Local Signing"
[[ -f "$KC" ]] && { echo "Already set up: $KC"; exit 0; }

mkdir -p "$DIR" && chmod 700 "$DIR"
umask 077
PW=$(/usr/bin/openssl rand -hex 16)
print -n "$PW" > "$DIR/password"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/cfg" <<CFG
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
basicConstraints = critical, CA:false
CFG
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$TMP/cfg" \
  -keyout "$TMP/key.pem" -out "$TMP/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -name "$NAME" \
  -out "$TMP/id.p12" -passout "pass:$PW"

security create-keychain -p "$PW" "$KC"
security set-keychain-settings "$KC"
security unlock-keychain -p "$PW" "$KC"
security import "$TMP/id.p12" -k "$KC" -P "$PW" -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple: -s -k "$PW" "$KC" >/dev/null
echo "Created: $KC"
