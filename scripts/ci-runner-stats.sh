#!/usr/bin/env bash

# One line about the state of a macOS CI runner every few minutes.
#
# The hosted runner has gone away in the middle of a job more than once, and
# a log that just stops does not say why. Run this in the background next to a
# build or a test run; what it wrote last shows whether memory, swap, disk or
# a busy machine was the problem.
#
# Usage: scripts/ci-runner-stats.sh [seconds] &   # default 300

set -u

interval="${1:-300}"
[[ "$interval" =~ ^[1-9][0-9]*$ ]] || { echo "usage: ci-runner-stats.sh [seconds]" >&2; exit 2; }

while true; do
    load="$(sysctl -n vm.loadavg | tr -d '{}' | xargs)"
    memory="$(memory_pressure -Q | tail -1 | sed 's/^.*: *//')"
    swap="$(sysctl -n vm.swapusage | sed -n 's/.*used = \([^ ]*\).*/\1/p')"
    disk="$(df -h / | awk 'NR == 2 { print $4 }')"
    busiest="$(ps -Aceo pcpu=,comm= -r | head -4 | awk '{ cpu = $1; $1 = ""; sub(/^ /, ""); printf "%s%s %s%%", (NR > 1 ? ", " : ""), $0, cpu }')"
    echo "runner $(date +%H:%M:%S): load $load, memory free $memory, swap used $swap, disk free $disk; busiest: $busiest"
    sleep "$interval"
done
