#!/bin/bash
# Builds dist/BLEProxLock-<version>.zip (+ .sha256). Does not launch the app.
# Universal (arm64+x86_64) if possible, otherwise arm64 only. SIGN_IDENTITY defaults to ad-hoc.
set -euo pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/private/tmp/bleproxlock-clang-cache}"
VERSION="$(tr -d '[:space:]' < VERSION)"
if swift build -c release --product ProxLockApp --disable-sandbox -Xswiftc -Osize --arch arm64 --arch x86_64; then
  ARCHS=(--arch arm64 --arch x86_64); KIND=universal
else
  echo "warning: universal build failed; falling back to arm64 only" >&2
  swift build -c release --product ProxLockApp --disable-sandbox -Xswiftc -Osize --arch arm64
  ARCHS=(--arch arm64); KIND=arm64
fi
BIN="$(swift build -c release --product ProxLockApp --disable-sandbox -Xswiftc -Osize "${ARCHS[@]}" --show-bin-path)/ProxLockApp"
source scripts/lib-bundle.sh
APP=dist/BLEProxLock.app
mkdir -p dist
assemble_app "$BIN" "$APP" "$VERSION"
# No hardened runtime (--options runtime): it is only needed for notarization, and this app is not notarized.
# --timestamp=none: no Apple timestamp server is involved for self-signed / ad-hoc identities.
codesign --force --timestamp=none --sign "${SIGN_IDENTITY:--}" "$APP"  # no --deep: keeps the helper signature
check_keyhelper "$APP"
codesign --verify --strict --deep "$APP"
echo "Signed with: ${SIGN_IDENTITY:-ad-hoc}"
codesign -d -r- "$APP" 2>&1 | sed -n 's/^designated => /designated requirement: /p'
ZIP="BLEProxLock-$VERSION.zip"
rm -f "dist/$ZIP" "dist/$ZIP.sha256"
ditto -c -k --keepParent "$APP" "dist/$ZIP"
(cd dist && shasum -a 256 "$ZIP" > "$ZIP.sha256")
echo "Packaged dist/$ZIP ($KIND): $(lipo -archs "$APP/Contents/MacOS/ProxLockApp")"
cat "dist/$ZIP.sha256"
