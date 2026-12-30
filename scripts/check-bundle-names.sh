#!/usr/bin/env bash

# Every file of a test folder lands flat in its bundle, and two Swift files of
# one target may not share a name either. Xcode says so only minutes into the
# build ("Multiple commands produce", "Filename used twice"); this says it at once.
#
# Exit: 0 every name is unique, 1 a name is used twice.

set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

failed=0
for folder in HealthLogTests HealthLogUITests HealthLogWatchTests; do
    # Notes (*.md) stay out of the bundles, asset catalogs and recorded
    # pictures keep their own folders.
    doubles="$(git ls-files -co --exclude-standard -- "$folder" \
        | grep -v -E '\.md$|\.xcassets/|/__Snapshots__/' \
        | awk -F/ '{ n = tolower($NF); seen[n]++; paths[n] = paths[n] "\n    " $0 } END { for (n in seen) if (seen[n] > 1) print "  " n paths[n] }' || true)"
    if [ -n "$doubles" ]; then
        printf 'check-bundle-names: used twice in %s:\n%s\n' "$folder" "$doubles" >&2
        failed=1
    fi
done
[ "$failed" = 0 ] && echo "check-bundle-names: PASS"
exit "$failed"
