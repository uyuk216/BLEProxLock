#!/bin/bash
# Prints the CDHash of a Mach-O (default: the committed key helper).
set -euo pipefail
cd "$(dirname "$0")/.."
codesign -dvvv "${1:-Resources/Helpers/bleproxlock-keyhelper}" 2>&1 | sed -n 's/^CDHash=//p'
