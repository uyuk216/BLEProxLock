#!/bin/bash
# Builds build/BLEProxLock.app (does not launch it). SIGN_IDENTITY defaults to ad-hoc.
set -euo pipefail
cd "$(dirname "$0")/.."
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/private/tmp/bleproxlock-clang-cache}"
swift build -c release --product ProxLockApp --disable-sandbox -Xswiftc -Osize
BIN="$(swift build -c release --product ProxLockApp --disable-sandbox -Xswiftc -Osize --show-bin-path)/ProxLockApp"
source scripts/lib-bundle.sh
APP=build/BLEProxLock.app
assemble_app "$BIN" "$APP" "$(tr -d '[:space:]' < VERSION)"
codesign --force --timestamp=none --sign "${SIGN_IDENTITY:--}" "$APP"  # no --deep: keeps the helper signature
check_keyhelper "$APP"
echo "Built $APP"
echo "Note: ad-hoc signing changes the code identity each build, so Bluetooth/Accessibility permissions reset."
echo "      Set SIGN_IDENTITY to a stable signing identity to keep permissions across builds."
