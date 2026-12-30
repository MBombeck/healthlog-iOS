#!/usr/bin/env bash

# The formatting rule of the release run, seconds after a merge instead of in
# the run itself. Exit: 0 formatted, 1 not, with the files named.

set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
command -v swiftformat >/dev/null || { echo "check-format: swiftformat is missing" >&2; exit 1; }
out="$(swiftformat --lint . 2>&1)" && { echo "check-format: PASS"; exit 0; }
printf '%s\n' "$out" | grep -E ' error: ' >&2 || printf '%s\n' "$out" >&2
exit 1
