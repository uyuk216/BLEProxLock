#!/bin/bash
# Creates a self-signed code-signing certificate "BLEProxLock Release" (10 years) for stable release signing.
# Keeping one certificate means the designated requirement stays the same across releases, so macOS keeps the
# Bluetooth / Accessibility permissions and the in-app updater accepts the new build.
#
# Usage: bash scripts/make-signing-cert.sh <output-dir-outside-the-repo>
# Writes <dir>/bleproxlock-release.key, .crt, .p12 and prints the .p12 password once. Keep them secret.
set -euo pipefail
NAME="BLEProxLock Release"
OUT="${1:-}"
if [ -z "$OUT" ]; then echo "usage: $0 <output-dir outside the repository>" >&2; exit 2; fi
REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
case "$OUT" in /*) ;; *) OUT="$PWD/$OUT";; esac
case "$OUT/" in "$REPO/"*) echo "error: choose a directory outside the repository ($REPO)" >&2; exit 2;; esac
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd -P)"
case "$OUT/" in "$REPO/"*) echo "error: choose a directory outside the repository ($REPO)" >&2; exit 2;; esac
KEY="$OUT/bleproxlock-release.key"; CRT="$OUT/bleproxlock-release.crt"; P12="$OUT/bleproxlock-release.p12"
for f in "$KEY" "$CRT" "$P12"; do
  if [ -e "$f" ]; then echo "error: $f already exists; refusing to overwrite (reuse the existing certificate)" >&2; exit 1; fi
done
umask 077
CONF="$(mktemp)"; trap 'rm -f "$CONF"' EXIT
cat > "$CONF" <<C
[req]
distinguished_name = dn
prompt = no
x509_extensions = ext
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
subjectKeyIdentifier = hash
C
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$KEY" -out "$CRT" -days 3650 -sha256 -config "$CONF"
PASS="$(openssl rand -base64 24)"
# SHA1/3DES PBE + SHA1 MAC: the PKCS#12 flavour macOS `security import` accepts (OpenSSL 3/4 defaults to
# AES/SHA-256, which fails with "MAC verification failed"). Works with OpenSSL and LibreSSL.
openssl pkcs12 -export -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 \
  -inkey "$KEY" -in "$CRT" -name "$NAME" -out "$P12" -passout "pass:$PASS"
cat <<MSG

Created in $OUT:
  bleproxlock-release.key  private key (secret)
  bleproxlock-release.crt  certificate
  bleproxlock-release.p12  key + certificate for import
  .p12 password: $PASS     (store it in your password manager; it is not saved anywhere)

Use it locally (login keychain):
  security import "$P12" -k ~/Library/Keychains/login.keychain-db -P '<password>' -T /usr/bin/codesign
  SIGN_IDENTITY="$NAME" bash scripts/package-release.sh
  (codesign may warn that the certificate is not trusted; signing still works. To silence it, open the
   certificate in Keychain Access and set "Code Signing" to "Always Trust".)

Store it as GitHub Actions secrets (repository Settings -> Secrets and variables -> Actions):
  base64 -i "$P12" | pbcopy        # then paste as SIGNING_P12_BASE64
  SIGNING_P12_PASSWORD = the password above
  or with the gh CLI:
    base64 -i "$P12" | gh secret set SIGNING_P12_BASE64 -R uyuk216/BLEProxLock
    gh secret set SIGNING_P12_PASSWORD -R uyuk216/BLEProxLock

Never commit these files. Losing the key means the next release has a different signature: users then
have to download it manually and grant permissions again.
MSG
