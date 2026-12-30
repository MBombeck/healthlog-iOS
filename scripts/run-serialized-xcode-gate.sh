#!/usr/bin/env bash

set -euo pipefail

_gate_fail() {
    printf 'run-serialized-xcode-gate: %s\n' "$1" >&2
    exit 2
}

_gate_usage() {
    _gate_fail "usage: $0 <safe-suffix> [--physical-device <UDID>] [--result-label <label>] -- <build|test|...> [xcodebuild arguments]"
}

[[ $# -ge 3 ]] || _gate_usage

gate_suffix="$1"
shift
[[ "$gate_suffix" =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,79}$ ]] ||
    _gate_fail "suffix must be 1-80 alphanumeric/hyphen characters"

physical_udid=""
if [[ "${1:-}" == "--physical-device" ]]; then
    [[ $# -ge 3 ]] || _gate_usage
    physical_udid="$2"
    shift 2
    [[ -n "$physical_udid" ]] || _gate_fail "physical-device UDID must not be empty"
    [[ "$physical_udid" =~ ^[A-Za-z0-9][A-Za-z0-9-]{7,79}$ ]] ||
        _gate_fail "physical-device UDID must be one exact identifier, not a destination alias"
fi

# One suffix names one DerivedData, so `build-for-testing` and the test runs
# that follow it share a suffix. The label keeps their result bundles apart;
# without it the second test run would delete the first one's receipt.
gate_result_label=""
if [[ "${1:-}" == "--result-label" ]]; then
    [[ $# -ge 3 ]] || _gate_usage
    gate_result_label="$2"
    shift 2
    [[ "$gate_result_label" =~ ^[A-Za-z0-9][A-Za-z0-9-]{0,39}$ ]] ||
        _gate_fail "result label must be 1-40 alphanumeric/hyphen characters"
fi

[[ "${1:-}" == "--" ]] || _gate_usage
shift
[[ $# -ge 1 ]] || _gate_usage

for gate_arg in "$@"; do
    case "$gate_arg" in
        -destination | -derivedDataPath | -resultBundlePath | -project | -scheme)
            _gate_fail "caller may not override $gate_arg"
            ;;
    esac
done

gate_action="$1"
# `test-without-building` runs tests exactly like `test` does, so it gets the
# same result bundle and the same zero-test and selector census.
gate_runs_tests=0
case "$gate_action" in
    test | test-without-building) gate_runs_tests=1 ;;
esac
[[ -z "$gate_result_label" || "$gate_runs_tests" -eq 1 ]] ||
    _gate_fail "--result-label only applies to an action that runs tests, not to $gate_action"
gate_lock_dir="${HEALTHLOG_XCODE_GATE_LOCK_DIR:-/tmp/healthlog-xcode-gate.lock}"
gate_lock_owner="$gate_lock_dir/owner-pid"
gate_wait_seconds="${HEALTHLOG_XCODE_GATE_WAIT_SECONDS:-1800}"
[[ "$gate_wait_seconds" =~ ^[0-9]+$ ]] || _gate_fail "HEALTHLOG_XCODE_GATE_WAIT_SECONDS must be a non-negative integer"

gate_acquired=0
gate_started=$SECONDS
gate_ticket=""

_gate_test_census() {
    xcrun xcresulttool get test-results summary \
        --path "$1" --format json 2>/dev/null |
        /usr/bin/python3 -c 'import json,sys
try:
    print(json.load(sys.stdin).get("totalTestCount", "unreadable"))
except Exception:
    print("unreadable")' 2>/dev/null
}

# Every suite that actually contributed a case, by type name. A Swift Testing
# suite reports its *display* name at suite level, so the type is recovered
# from each case identifier instead.
_gate_executed_suites() {
    xcrun xcresulttool get test-results tests --path "$1" 2>/dev/null |
        /usr/bin/python3 -c 'import json,sys
seen = set()
def walk(n):
    if n.get("nodeType") == "Test Case" and n.get("nodeIdentifier"):
        seen.add(n["nodeIdentifier"].split("/")[0])
    for c in n.get("children", []):
        walk(c)
try:
    for n in json.load(sys.stdin).get("testNodes", []):
        walk(n)
except Exception:
    raise SystemExit
print("\n".join(sorted(seen)))' 2>/dev/null
}

_gate_release() {
    if [[ -n "$gate_ticket" ]]; then
        rm -f -- "$gate_ticket"
    fi
    if [[ "$gate_acquired" -eq 1 && -d "$gate_lock_dir" ]]; then
        local recorded_owner=""
        recorded_owner="$(cat "$gate_lock_owner" 2>/dev/null || true)"
        if [[ "$recorded_owner" == "$$" ]]; then
            rm -f -- "$gate_lock_owner"
            rmdir -- "$gate_lock_dir" 2>/dev/null || true
        fi
    fi
}
trap _gate_release EXIT
trap '_gate_release; exit 130' INT
trap '_gate_release; exit 143' TERM

# 1.5.0 wave 4 — first come, first served. With five or six units queued, the
# bare mkdir race let a unit with several runs win again and again while a
# single run waited over an hour. Every waiter takes a ticket named by its
# arrival time; only the oldest live ticket may try the lock. Tickets of dead
# waiters are pruned. A waiter without a ticket (an older copy of this script,
# a CI job on an older commit) still races as before, so the lock itself is
# unchanged. HEALTHLOG_XCODE_GATE_FIFO=0 turns the queue off.
gate_queue_dir="${gate_lock_dir}.queue"
if [[ "${HEALTHLOG_XCODE_GATE_FIFO:-1}" == 1 ]]; then
    mkdir -p -- "$gate_queue_dir" 2>/dev/null || true
    gate_ticket="$gate_queue_dir/$(perl -MTime::HiRes=time -e 'printf "%017.6f", time')-$$"
    if ! : >"$gate_ticket" 2>/dev/null; then
        gate_ticket=""
    fi
fi

_gate_my_turn() {
    [[ -n "$gate_ticket" ]] || return 0
    local ticket pid
    for ticket in "$gate_queue_dir"/*; do
        [[ -e "$ticket" ]] || continue
        pid="${ticket##*-}"
        if [[ "$pid" =~ ^[1-9][0-9]*$ ]] && kill -0 "$pid" 2>/dev/null; then
            [[ "$ticket" == "$gate_ticket" ]]
            return
        fi
        rm -f -- "$ticket"
    done
    return 0
}

gate_ownerless_since=""
while ! { _gate_my_turn && mkdir -- "$gate_lock_dir" 2>/dev/null; }; do
    if ! _gate_my_turn; then
        if ((SECONDS - gate_started >= gate_wait_seconds)); then
            _gate_fail "timed out waiting in the gate queue"
        fi
        sleep 0.2
        continue
    fi
    [[ -d "$gate_lock_dir" ]] || continue
    if [[ ! -f "$gate_lock_owner" ]]; then
        # 2026-09-09 — a second gate user (the CI runners share this lock with
        # the release producer) may have created the directory a moment ago and
        # not yet written its owner record. Give it a few seconds before
        # treating the lock as ambiguous; the refusal itself is unchanged.
        [[ -n "$gate_ownerless_since" ]] || gate_ownerless_since="$SECONDS"
        if ((SECONDS - gate_ownerless_since >= 5)); then
            _gate_fail "lock exists without an owner record; refusing ambiguous cleanup: $gate_lock_dir"
        fi
        sleep 0.1
        continue
    fi
    gate_owner="$(cat "$gate_lock_owner" 2>/dev/null || true)"
    if [[ ! "$gate_owner" =~ ^[1-9][0-9]*$ ]]; then
        # Same window as above, one step later: the record file exists but its
        # PID has not been written yet (a reader can see the empty file).
        [[ -n "$gate_ownerless_since" ]] || gate_ownerless_since="$SECONDS"
        if ((SECONDS - gate_ownerless_since >= 5)); then
            _gate_fail "lock has an invalid owner record; refusing ambiguous cleanup: $gate_lock_dir"
        fi
        sleep 0.1
        continue
    fi
    gate_ownerless_since=""

    if ! kill -0 "$gate_owner" 2>/dev/null; then
        gate_confirmed_owner="$(cat "$gate_lock_owner" 2>/dev/null || true)"
        [[ "$gate_confirmed_owner" == "$gate_owner" ]] || continue
        rm -f -- "$gate_lock_owner"
        rmdir -- "$gate_lock_dir" 2>/dev/null ||
            _gate_fail "stale lock contains unexpected files; refusing recursive cleanup: $gate_lock_dir"
        continue
    fi

    if ((SECONDS - gate_started >= gate_wait_seconds)); then
        _gate_fail "timed out waiting for live Xcode gate owner PID $gate_owner"
    fi
    sleep 0.1
done

gate_acquired=1
printf '%s\n' "$$" >"$gate_lock_owner"
# How long this call queued, stated apart from how long it worked: a caller
# timing its steps would otherwise book another checkout's build as its own.
gate_waited=$((SECONDS - gate_started))
if [[ -n "$gate_ticket" ]]; then
    rm -f -- "$gate_ticket"
    gate_ticket=""
fi

command -v xcodegen >/dev/null 2>&1 || _gate_fail "xcodegen is unavailable"
command -v xcodebuild >/dev/null 2>&1 || _gate_fail "xcodebuild is unavailable"
xcodegen generate

# The watch scheme runs only on a watch simulator the caller names; every other
# scheme keeps the iOS paths below unchanged.
if [[ "${SCHEME:-HealthLog}" == "HealthLogWatch" ]]; then
    [[ -z "$physical_udid" ]] ||
        _gate_fail "the HealthLogWatch scheme runs only on a watchOS simulator, not on a physical device"
    [[ "${GATE_DESTINATION:-}" == platform=watchOS\ Simulator,* ]] ||
        _gate_fail "the HealthLogWatch scheme needs GATE_DESTINATION=\"platform=watchOS Simulator,id=<UDID>\""
    # shellcheck source=resolve-gate-destination.sh
    source "$(cd "$(dirname "$0")" && pwd)/resolve-gate-destination.sh"
    [[ "$GATE_DESTINATION" == platform=watchOS\ Simulator,* ]] ||
        _gate_fail "watch mode resolved a non-watchOS-simulator destination"
elif [[ -n "$physical_udid" ]]; then
    GATE_DESTINATION="platform=iOS,id=$physical_udid"
    export GATE_DESTINATION
else
    # shellcheck source=resolve-gate-destination.sh
    source "$(cd "$(dirname "$0")" && pwd)/resolve-gate-destination.sh"
    [[ "$GATE_DESTINATION" == platform=iOS\ Simulator,* ]] ||
        _gate_fail "simulator mode resolved a non-simulator destination"
fi

gate_derived_data="/tmp/dd-hl-$gate_suffix"

# One build cache at a time when the disk runs short: under the lock, before
# this build starts, drop every other /tmp/dd-hl-* that nothing holds open and
# nobody touched for 30 minutes. Each cache is ~8 GB; three idle ones filled
# the disk twice on 26.11. The caller's own cache stays for incremental builds.
gate_free_gb="$(df -g / 2>/dev/null | awk 'NR==2 {print $4}')"
if [[ "${gate_free_gb:-999}" =~ ^[0-9]+$ ]] && ((gate_free_gb < ${HEALTHLOG_GATE_PRUNE_BELOW_GB:-35})); then
    while IFS= read -r gate_idle_cache; do
        [[ "$gate_idle_cache" == "$gate_derived_data" ]] && continue
        lsof +D "$gate_idle_cache" >/dev/null 2>&1 && continue
        [[ -n "$(find "$gate_idle_cache" -maxdepth 3 -mmin -30 -print -quit 2>/dev/null)" ]] && continue
        printf 'run-serialized-xcode-gate: pruning idle build cache %s (%s GB free)\n' \
            "$gate_idle_cache" "$gate_free_gb" >&2
        rm -rf -- "$gate_idle_cache"
    done < <(find /tmp/ -maxdepth 1 -type d -name 'dd-hl-*' 2>/dev/null)
fi

gate_result_bundle="/tmp/xcresult-hl-$gate_suffix${gate_result_label:+-$gate_result_label}.xcresult"

if [[ "$gate_runs_tests" -eq 1 ]]; then
    case "$gate_result_bundle" in
        /tmp/xcresult-hl-*.xcresult) ;;
        *) _gate_fail "refusing unsafe result-bundle path" ;;
    esac
    if [[ -e "$gate_result_bundle" ]]; then
        rm -rf -- "$gate_result_bundle"
    fi
fi

gate_command=(
    xcodebuild
    -project "${PROJECT:-HealthLog.xcodeproj}"
    -scheme "${SCHEME:-HealthLog}"
    -destination "$GATE_DESTINATION"
    -derivedDataPath "$gate_derived_data"
)
gate_command+=("$@")
if [[ "$gate_runs_tests" -eq 1 ]]; then
    gate_command+=(-resultBundlePath "$gate_result_bundle")
fi

printf 'run-serialized-xcode-gate: pid=%s suffix=%s destination=%s derivedData=%s\n' \
    "$$" "$gate_suffix" "$GATE_DESTINATION" "$gate_derived_data" >&2
printf 'run-serialized-xcode-gate: waited=%ss for the lock\n' "$gate_waited" >&2
if [[ "$gate_runs_tests" -eq 1 ]]; then
    printf 'run-serialized-xcode-gate: resultBundle=%s\n' "$gate_result_bundle" >&2
fi

# Pictures and logs a test leaves go to a folder of this call's own (see
# HealthLogUITests/Support/TestOutput.swift). `/tmp` is one folder for every
# simulator on the Mac, so without a name of its own a run could clear, or be
# answered by, what another one wrote. A caller's own value wins. A week is
# enough to look at them.
if [[ "$gate_runs_tests" -eq 1 ]]; then
    export TEST_RUNNER_HL_TEST_RUN="${TEST_RUNNER_HL_TEST_RUN:-$gate_suffix${gate_result_label:+-$gate_result_label}-$$}"
    printf 'run-serialized-xcode-gate: testOutput=/tmp/hl-test-out/%s\n' "$TEST_RUNNER_HL_TEST_RUN" >&2
    find /tmp/hl-test-out -mindepth 1 -maxdepth 1 -mtime +7 -exec rm -rf -- {} + 2>/dev/null || true
fi

"${gate_command[@]}"
gate_status=$?

# A test action that executed nothing is a false green, not a pass. Swift
# Testing does not address a case by bare function name, so a selector like
# `-only-testing:Target/SuiteName/caseName` silently matches nothing and
# xcodebuild still reports "Test run with 0 tests ... passed" and exits 0. The
# result bundle is the only honest witness, so a zero-test run fails here
# rather than in whatever reads the gate's exit code later.
if [[ "$gate_runs_tests" -eq 1 && $gate_status -eq 0 ]]; then
    # Injectable so the self-test can exercise the census itself; the default
    # is the only thing that ever runs against a real bundle.
    gate_test_total="$("${HEALTHLOG_GATE_TEST_CENSUS:-_gate_test_census}" "$gate_result_bundle")"
    case "$gate_test_total" in
        "" | unreadable)
            _gate_fail "test gate produced no readable result bundle: $gate_result_bundle"
            ;;
        0)
            _gate_fail "test gate executed 0 tests — check the -only-testing selectors (Swift Testing needs the suite, not a bare case name)"
            ;;
    esac

    # A nonzero total is not enough. In a mixed selector list one valid entry
    # carries the run while a broken one contributes nothing, so the gate would
    # pass on suites that never included the assertion it was meant to prove.
    # Each selector must therefore be traceable to a suite that actually ran.
    gate_executed_suites="$("${HEALTHLOG_GATE_SUITE_CENSUS:-_gate_executed_suites}" "$gate_result_bundle")"
    if [[ -n "$gate_executed_suites" ]]; then
        for gate_selector in "$@"; do
            case "$gate_selector" in
                -only-testing:*) ;;
                *) continue ;;
            esac
            gate_selector_path="${gate_selector#-only-testing:}"
            # A bare target selector names no suite and needs no tracing.
            [[ "$gate_selector_path" == */* ]] || continue
            gate_selector_suite="${gate_selector_path#*/}"
            gate_selector_suite="${gate_selector_suite%%/*}"
            [[ -n "$gate_selector_suite" ]] || continue
            # No pipe: `grep -q` leaves at the first hit, and under pipefail the
            # broken pipe of the writer read as a suite that never ran.
            if ! grep -Fxq -- "$gate_selector_suite" <<<"$gate_executed_suites"; then
                _gate_fail "selector $gate_selector contributed no tests — suite $gate_selector_suite never ran (a bare case name matches nothing in Swift Testing)"
            fi
        done
    fi
fi

exit $gate_status
