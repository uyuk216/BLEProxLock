#!/bin/bash
# Builds and signs Resources/Helpers/bleproxlock-keyhelper (universal). Run ONLY when helper/keyhelper.swift
# must change: the committed binary's cdhash is what the keychain item trusts, so a rebuild makes every
# user re-register the password once. CI never runs this; it checks the cdhash instead.
set -euo pipefail
cd "$(dirname "$0")/.."
IDENTITY="${KEYHELPER_SIGN_IDENTITY:-BLEProxLock Release}"
OUT=Resources/Helpers/bleproxlock-keyhelper
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/private/tmp/bleproxlock-clang-cache}"
for A in arm64 x86_64; do
  swiftc -O -target "$A-apple-macos13.0" -o "$TMP/keyhelper-$A" helper/keyhelper.swift
done
lipo -create -output "$TMP/bleproxlock-keyhelper" "$TMP/keyhelper-arm64" "$TMP/keyhelper-x86_64"
strip -x "$TMP/bleproxlock-keyhelper"
# Hardened runtime blocks DYLD_* injection and debugger attach, so nobody can borrow its keychain access.
codesign --force --timestamp=none --options runtime --identifier local.bleproxlock.keyhelper \
  --sign "$IDENTITY" "$TMP/bleproxlock-keyhelper"
mkdir -p "$(dirname "$OUT")"
cp "$TMP/bleproxlock-keyhelper" "$OUT"
codesign --verify --strict "$OUT"
codesign -dvvv "$OUT" 2>&1 | grep -E '^(Identifier|CDHash|Authority|Runtime)'
echo "Wrote $OUT (commit it)."
