#!/bin/bash
# Integration test for helper/keyhelper.swift against a THROWAWAY keychain service name.
# Builds a separate test binary (-D KEYHELPER_TEST: no caller check, service from env) into a temp dir;
# the committed Resources/Helpers/bleproxlock-keyhelper is never built or used here. Never prints the secret.
set -euo pipefail
cd "$(dirname "$0")/.."
TMP="$(mktemp -d)"
export BLEPROXLOCK_KEYHELPER_TEST=1
export BLEPROXLOCK_KEYHELPER_SERVICE="BLEProxLock-keyhelper-test-$$-$RANDOM"
H="$TMP/keyhelper-test"
cleanup() { "$H" delete >/dev/null 2>&1 || true; rm -rf "$TMP"; }
trap cleanup EXIT
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/private/tmp/bleproxlock-clang-cache}"
swiftc -D KEYHELPER_TEST -o "$H" helper/keyhelper.swift 2>/dev/null
codesign --force --sign - --identifier local.bleproxlock.keyhelper.test "$H"
fail=0
expect() { local want="$1"; shift; set +e; "$@"; local got=$?; set -e
  if [ "$got" = "$want" ]; then echo "ok   $*(exit $got)"; else echo "FAIL $* (want $want, got $got)"; fail=1; fi; }
SECRET="t3st-$RANDOM-päss word"
expect 1 "$H" exists </dev/null
expect 1 "$H" get </dev/null
expect 1 "$H" delete </dev/null
expect 64 "$H" bogus </dev/null
expect 64 "$H" set </dev/null                       # empty input refused
printf '%s' "$SECRET" > "$TMP/in"
expect 0 "$H" set <"$TMP/in"
expect 0 "$H" exists </dev/null
"$H" get </dev/null > "$TMP/out"
if cmp -s "$TMP/in" "$TMP/out"; then echo "ok   get returns the stored value (not printed)"; else echo "FAIL get mismatch"; fail=1; fi
printf '%s' "second-$RANDOM" > "$TMP/in2"
expect 0 "$H" set <"$TMP/in2"                       # overwrite (delete + add)
"$H" get </dev/null > "$TMP/out2"
if cmp -s "$TMP/in2" "$TMP/out2"; then echo "ok   overwrite"; else echo "FAIL overwrite"; fail=1; fi
expect 0 "$H" delete </dev/null
expect 1 "$H" exists </dev/null
# Without the env opt-in the test build refuses to run (never falls back to the real service).
BLEPROXLOCK_KEYHELPER_TEST=0 expect 64 "$H" exists </dev/null
# The committed (release) helper rejects a caller that is not the signed app (shell, no socket).
expect 77 Resources/Helpers/bleproxlock-keyhelper exists </dev/null
exit $fail
