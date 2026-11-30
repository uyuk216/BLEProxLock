#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
cd "$repo_root"

if [[ -z "${CLANG_MODULE_CACHE_PATH:-}" ]]; then
  export CLANG_MODULE_CACHE_PATH=/private/tmp/bleproxlock-clang-cache
fi

swift build -c release --product ProxScannerCheck --disable-sandbox

app="$repo_root/build/ProxScannerCheck.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS"
cp "$repo_root/.build/release/ProxScannerCheck" "$contents/MacOS/ProxScannerCheck"
cat > "$contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>local.bleproxlock.scan</string>
    <key>CFBundleExecutable</key>
    <string>ProxScannerCheck</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>NSBluetoothAlwaysUsageDescription</key>
    <string>ProxScannerCheck uses Bluetooth to check the configured proximity device.</string>
</dict>
</plist>
PLIST

codesign --force --sign "${SIGN_IDENTITY:--}" "$app"

out_file="$repo_root/build/ProxScannerCheck.stdout.log"
err_file="$repo_root/build/ProxScannerCheck.stderr.log"
printf 'Scanner output: %s\n' "$out_file"
printf 'Scanner errors: %s\n' "$err_file"
open -n --stdout "$out_file" --stderr "$err_file" "$app" --args "$@"
