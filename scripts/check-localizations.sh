#!/bin/bash
# Verifies every key in ja.lproj exists in every other language, with matching format specifiers.
# Also checks that L("...")/Lf("...") keys used in Sources/ProxLockApp exist in ja. Exit 1 on any problem.
set -euo pipefail
cd "$(dirname "$0")/.."
/usr/bin/python3 - <<'PY'
import glob, json, os, re, subprocess, sys
root = "Resources/Localizations"
def load(path):
    out = subprocess.run(["plutil", "-convert", "json", "-o", "-", path], check=True, capture_output=True).stdout
    return json.loads(out)
spec = re.compile(r"%(?:\d+\$)?(@|l?ld|d)")
def specs(s): return sorted(m.group(1) for m in spec.finditer(s))
bad = 0
for name in ("Localizable.strings", "InfoPlist.strings"):
    ja = load(f"{root}/ja.lproj/{name}")
    for d in sorted(glob.glob(f"{root}/*.lproj")):
        lang = os.path.basename(d)[:-6]
        if lang == "ja": continue
        other = load(f"{d}/{name}")
        for k in ja:
            if k not in other:
                print(f"{lang}/{name}: missing key: {k}"); bad += 1
            elif name == "Localizable.strings" and specs(k) != specs(other[k]):
                print(f"{lang}/{name}: format mismatch: {k} -> {other[k]}"); bad += 1
        for k in other:
            if k not in ja: print(f"{lang}/{name}: extra key not in ja: {k}"); bad += 1
ja = load(f"{root}/ja.lproj/Localizable.strings")
for f in glob.glob("Sources/ProxLockApp/*.swift"):
    for m in re.finditer(r'\bLf?\("((?:[^"\\]|\\.)*)"', open(f, encoding="utf-8").read()):
        if m.group(1) not in ja: print(f"{f}: key not in ja: {m.group(1)}"); bad += 1
print("check-localizations:", "FAILED" if bad else "OK", f"({len(ja)} keys)")
sys.exit(1 if bad else 0)
PY
