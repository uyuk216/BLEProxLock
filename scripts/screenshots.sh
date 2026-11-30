#!/usr/bin/env bash
# Captures each Settings tab of the installed app into <outdir> (developer tool; needs Screen Recording).
set -euo pipefail
out="${1:?usage: screenshots.sh <outdir> [app] [light|dark] [WxH]}"; app="${2:-/Applications/BLEProxLock.app}"
appearance="${3:-}"; size="${4:-}"
envs=()
if [ -n "$appearance" ]; then
  case "$appearance" in light|dark) envs=(--env BLEPROXLOCK_APPEARANCE="$appearance");; *) echo "appearance must be light or dark" >&2; exit 2;; esac
fi
if [ -n "$size" ]; then
  case "$size" in [0-9]*x[0-9]*) envs+=(--env BLEPROXLOCK_WINDOW_SIZE="$size");; *) echo "size must look like 1000x800" >&2; exit 2;; esac
fi
mkdir -p "$out"
for tab in devices places general manual; do
  osascript -e 'tell application id "local.bleproxlock.app" to quit' >/dev/null 2>&1 || true
  sleep 1.5
  open -n --env BLEPROXLOCK_SCREENSHOT_TAB="$tab" ${envs[@]+"${envs[@]}"} "$app"
  sleep "$([ -n "$size" ] && echo 6 || echo 4)"
  wid=$(python3 -c '
import Quartz
for w in Quartz.CGWindowListCopyWindowInfo(Quartz.kCGWindowListOptionOnScreenOnly, Quartz.kCGNullWindowID):
    if w.get("kCGWindowOwnerName") in ("ProxLockApp", "BLEProxLock") and w.get("kCGWindowLayer") == 0:
        print(w["kCGWindowNumber"]); break')
  [ -n "$wid" ] && screencapture -o -l "$wid" "$out/$tab.png" && echo "captured $tab"
done
osascript -e 'tell application id "local.bleproxlock.app" to quit' >/dev/null 2>&1 || true
sleep 1.5; open "$app"
