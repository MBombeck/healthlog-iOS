#!/usr/bin/env bash

# Repo-side owner of CI's SPM step.
#
# `.github/workflows/ci.yml` ends with `swift build`, which exists to enforce
# ONE architectural claim: "HealthLogCore compiles iOS-free (no UIKit/HealthKit/
# Spezi/FHIR)". That claim is only enforced if the build actually compiles the
# module. From `a617af3f` (phase 3) until 09-15 it did not: the manifest failed
# with `manifest property 'defaultLocalization' not set` before a single file
# was handed to the compiler, so the step was red on every push while the Xcode
# build of the app stayed green — and once the manifest was fixed, six symbols
# turned out to have been missing from the `sources:` allowlist all along.
#
# A gate that reads only an exit code cannot tell those states apart, and it
# cannot see the OTHER way the allowlist rots: `Invalid Source '<path>': File
# not found.` is a WARNING, so an allowlist entry pointing at a deleted file
# (`DesignSystem/Tokens+Tint.swift`, removed by `6eae69dc`) survived unnoticed.
#
# This gate therefore asserts six things and fails closed on any of them:
#
#   1. `swift build` exited 0.
#   2. It emitted no `Invalid Source … File not found.` warning — every path in
#      the `sources:` allowlist resolves.
#   3. It emitted no `error:` line.
#   4. It emitted at least `--min-compiled` `Compiling <target> …` lines — the
#      POSITIVE assertion, the one that distinguishes a real green from a build
#      that succeeded without doing the work.
#   5. `swift test` over the suites listed in `Package.swift` exited 0.
#   6. It ran at least `--min-tests` tests, the same positive assertion for the
#      tests: a target that lost its suites passes with zero.
#
# 5 and 6 came with #354. The Android port runs this package to compute the
# expected values of its own tests, so "compiles" is not enough: the numbers
# have to hold on the Mac too. The suites are arithmetic and decoding only and
# take about two seconds once built.
#
# The build runs into a scratch directory under `TMPDIR` that is removed
# afterwards, so the verdict never depends on (and never pollutes) a warm
# `.build`, and two consecutive runs give the same answer.
#
# `--self-test` proves each rejection against hermetic fixture packages rather
# than against this repository; the fixtures declare no dependencies, so nothing
# reaches the network and nothing is written outside a `mktemp -d`.
#
# Usage:
#   scripts/verify-spm-core-build.sh
#   scripts/verify-spm-core-build.sh --self-test
#   scripts/verify-spm-core-build.sh --package-path DIR --target NAME --min-compiled N --min-tests N

set -euo pipefail

SPM_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SPM_REPO_ROOT="$(cd "$SPM_SCRIPT_DIR/.." && pwd)"

# The repository's own expectations. `HealthLogCore` compiles 335 files at
# 09-15; 100 is a deliberately loose FLOOR whose only job is to reject a build
# that compiled nothing or nearly nothing. It is never raised to track the real
# number — that would turn a fail-closed gate into a churn generator.
SPM_DEFAULT_TARGET="HealthLogCore"
SPM_DEFAULT_MIN_COMPILED=100
# 643 tests at #354. A floor like the one above, never raised to track it.
SPM_DEFAULT_MIN_TESTS=300

_spm_fail() {
    printf 'verify-spm-core-build: FAIL: %s\n' "$1" >&2
    exit 1
}

_spm_usage() {
    printf 'usage: %s [--self-test] [--package-path DIR] [--target NAME] [--min-compiled N] [--min-tests N]\n' \
        "$0" >&2
    exit 2
}

# Build and test one package and assert the six properties above.
# Prints the measured numbers on success so a green run leaves a receipt
# rather than a bare word. Returns 1 (never aborts) so the self-test can assert
# a rejection.
_spm_check_package() {
    local package_path="$1"
    local target="$2"
    local min_compiled="$3"
    local min_tests="$4"
    local label="$5"

    [[ -f "$package_path/Package.swift" ]] ||
        { printf 'verify-spm-core-build: no Package.swift at %s\n' "$package_path" >&2; return 1; }

    local scratch log test_log status test_status
    scratch="$(mktemp -d "${TMPDIR:-/tmp}/spm-core-build.XXXXXX")"
    log="$scratch/build.log"
    test_log="$scratch/test.log"

    # Never pipe the build into a filter: the exit code is one of the
    # things being asserted, and a pipe under `pipefail` reports the filter's.
    # `--build-system native`: since Swift 6.4 (Xcode 27) the default engine is
    # swiftbuild, whose log has no `Compiling <Target> <File>.swift` lines, so
    # assertion 4 would read 0 and reject every healthy package. Native keeps
    # the per-target line. It is deprecated; once SwiftPM drops it, the unknown
    # option makes `swift build` exit non-zero and this gate fails closed, never
    # green.
    set +e
    swift build --build-tests --build-system native --package-path "$package_path" \
        --scratch-path "$scratch/.build" >"$log" 2>&1
    status=$?
    # The home redirect keeps what a suite writes through `UserDefaults` in the
    # scratch directory, away from the preferences of whoever runs the gate and
    # from a second gate running beside this one.
    test_status=1
    if [[ $status -eq 0 ]]; then
        mkdir -p "$scratch/home"
        CFFIXED_USER_HOME="$scratch/home" swift test --skip-build --build-system native \
            --package-path "$package_path" --scratch-path "$scratch/.build" >"$test_log" 2>&1
        test_status=$?
    fi
    set -e

    # `grep -c`, never `grep -q`: under `set -o pipefail` a `-q` exits on its
    # first match and SIGPIPEs the producer, which has silently dropped long
    # files from a derivation three separate times in this phase's tooling.
    local invalid_source error_lines compiled tests_run
    invalid_source="$(grep -c 'Invalid Source' "$log" || true)"
    error_lines="$(grep -c 'error:' "$log" || true)"
    compiled="$(grep -c "Compiling ${target} " "$log" || true)"
    tests_run=0
    if [[ -f "$test_log" ]]; then
        # Bytes, not characters: a log cut inside a character stops sed.
        tests_run="$(LC_ALL=C sed -n 's/.*Test run with \([0-9][0-9]*\) tests\{0,1\} .*/\1/p' "$test_log" | tail -n 1)"
        tests_run="${tests_run:-0}"
    fi

    local verdict=0
    local reasons=()
    [[ $status -eq 0 ]] || { verdict=1; reasons+=("swift build exited $status"); }
    [[ "$invalid_source" -eq 0 ]] || {
        verdict=1
        reasons+=("$invalid_source unresolved sources: entry/entries (Invalid Source)")
    }
    [[ "$error_lines" -eq 0 ]] || { verdict=1; reasons+=("$error_lines error: line(s)"); }
    [[ "$compiled" -ge "$min_compiled" ]] || {
        verdict=1
        reasons+=("compiled $compiled ${target} file(s), require >= $min_compiled")
    }
    if [[ $status -eq 0 ]]; then
        [[ $test_status -eq 0 ]] || { verdict=1; reasons+=("swift test exited $test_status"); }
        [[ "$tests_run" -ge "$min_tests" ]] || {
            verdict=1
            reasons+=("ran $tests_run test(s), require >= $min_tests")
        }
    fi

    if [[ $verdict -ne 0 ]]; then
        printf 'verify-spm-core-build: %s REJECTED\n' "$label" >&2
        local reason
        for reason in "${reasons[@]}"; do
            printf '  - %s\n' "$reason" >&2
        done
        # Surface the first few build lines so a CI log is actionable without
        # a re-run; the whole log is not echoed because a compile failure in
        # this package runs to four figures of lines.
        sed -n '1,40p' "$log" >&2
        if [[ -f "$test_log" && $test_status -ne 0 ]]; then
            grep -E 'recorded an issue|failed after|error:' "$test_log" | sed -n '1,40p' >&2 || true
        fi
    else
        printf 'verify-spm-core-build: %s PASS — exit-code 0, invalid-source 0, error-lines 0, compiled %s %s file(s), %s test(s) passed\n' \
            "$label" "$compiled" "$target" "$tests_run"
    fi

    rm -rf "$scratch"
    return $verdict
}

# ---------------------------------------------------------------------------
# Self-test
# ---------------------------------------------------------------------------

# Writes a minimal, dependency-free package into $1 and echoes nothing.
_spm_fixture_healthy() {
    local dir="$1"
    mkdir -p "$dir/Sources/FixtureCore"
    cat >"$dir/Package.swift" <<'MANIFEST'
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FixtureCore",
    targets: [
        .target(name: "FixtureCore", path: "Sources/FixtureCore"),
        .testTarget(name: "FixtureCoreTests", dependencies: ["FixtureCore"], path: "Tests/FixtureCoreTests")
    ]
)
MANIFEST
    printf 'public enum FixtureAlpha { public static let value = 1 }\n' \
        >"$dir/Sources/FixtureCore/Alpha.swift"
    printf 'public enum FixtureBeta { public static let value = 2 }\n' \
        >"$dir/Sources/FixtureCore/Beta.swift"
    mkdir -p "$dir/Tests/FixtureCoreTests"
    printf 'import FixtureCore\nimport Testing\n\n@Test func alpha() { #expect(FixtureAlpha.value == 1) }\n' \
        >"$dir/Tests/FixtureCoreTests/AlphaTests.swift"
}

# #354: builds clean, answers wrong. Only assertion 5 rejects it.
_spm_fixture_wrong_answer() {
    local dir="$1"
    _spm_fixture_healthy "$dir"
    printf 'public enum FixtureAlpha { public static let value = 3 }\n' \
        >"$dir/Sources/FixtureCore/Alpha.swift"
}

# The real 09-15 defect: a localized resource inside the target path with no
# `defaultLocalization`. SwiftPM hard-errors before compiling anything.
_spm_fixture_localized() {
    local dir="$1"
    _spm_fixture_healthy "$dir"
    mkdir -p "$dir/Sources/FixtureCore/en.lproj"
    printf '"KEY" = "value";\n' >"$dir/Sources/FixtureCore/en.lproj/InfoPlist.strings"
}

# The OTHER half of the 09-15 defect: an allowlist entry pointing at a file that
# does not exist. `swift build` warns and still exits 0, so only assertion 2
# catches it.
_spm_fixture_stale_source() {
    local dir="$1"
    _spm_fixture_healthy "$dir"
    cat >"$dir/Package.swift" <<'MANIFEST'
// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FixtureCore",
    targets: [
        .target(
            name: "FixtureCore",
            path: "Sources/FixtureCore",
            sources: ["Alpha.swift", "Beta.swift", "Deleted.swift"]
        ),
        .testTarget(name: "FixtureCoreTests", dependencies: ["FixtureCore"], path: "Tests/FixtureCoreTests")
    ]
)
MANIFEST
}

_spm_fixture_broken_code() {
    local dir="$1"
    _spm_fixture_healthy "$dir"
    printf 'public enum FixtureGamma { public static let value: Int = "not an Int" }\n' \
        >"$dir/Sources/FixtureCore/Gamma.swift"
}

_spm_self_test() {
    local root
    root="$(mktemp -d "${TMPDIR:-/tmp}/spm-core-build-selftest.XXXXXX")"
    # shellcheck disable=SC2064
    trap "rm -rf '$root'" EXIT

    local failures=0
    local passed=0

    # 1 — a healthy package MUST be accepted, or the gate proves nothing by
    #     rejecting the broken ones.
    _spm_fixture_healthy "$root/healthy"
    if _spm_check_package "$root/healthy" "FixtureCore" 2 1 "self-test/healthy" >/dev/null 2>&1; then
        passed=$((passed + 1))
    else
        failures=$((failures + 1))
        printf 'verify-spm-core-build: SELF-TEST FAIL: healthy fixture was rejected\n' >&2
    fi

    # 2 — manifest error (the `defaultLocalization` shape).
    _spm_fixture_localized "$root/localized"
    if _spm_check_package "$root/localized" "FixtureCore" 2 1 "self-test/localized" >/dev/null 2>&1; then
        failures=$((failures + 1))
        printf 'verify-spm-core-build: SELF-TEST FAIL: accepted a manifest error\n' >&2
    else
        passed=$((passed + 1))
    fi

    # 3 — stale `sources:` entry. This one exits 0; only the Invalid Source
    #     assertion rejects it.
    _spm_fixture_stale_source "$root/stale"
    if _spm_check_package "$root/stale" "FixtureCore" 2 1 "self-test/stale-source" >/dev/null 2>&1; then
        failures=$((failures + 1))
        printf 'verify-spm-core-build: SELF-TEST FAIL: accepted an unresolved sources: entry\n' >&2
    else
        passed=$((passed + 1))
    fi

    # 4 — a compile error.
    _spm_fixture_broken_code "$root/broken"
    if _spm_check_package "$root/broken" "FixtureCore" 2 1 "self-test/broken-code" >/dev/null 2>&1; then
        failures=$((failures + 1))
        printf 'verify-spm-core-build: SELF-TEST FAIL: accepted a compile error\n' >&2
    else
        passed=$((passed + 1))
    fi

    # 5 — the zero-work green: a build that exits 0 with no warning and no
    #     error, but never compiled the module the gate is about. This is the
    #     assertion the 2026-08 defect needed and nobody had.
    if _spm_check_package "$root/healthy" "GhostCore" 1 1 "self-test/zero-work" >/dev/null 2>&1; then
        failures=$((failures + 1))
        printf 'verify-spm-core-build: SELF-TEST FAIL: accepted a build that compiled zero target files\n' >&2
    else
        passed=$((passed + 1))
    fi

    # 6 — the module builds and gives a wrong answer.
    _spm_fixture_wrong_answer "$root/wrong"
    if _spm_check_package "$root/wrong" "FixtureCore" 2 1 "self-test/wrong-answer" >/dev/null 2>&1; then
        failures=$((failures + 1))
        printf 'verify-spm-core-build: SELF-TEST FAIL: accepted a failing test\n' >&2
    else
        passed=$((passed + 1))
    fi

    # 7 — the suites are gone: fewer tests than the floor.
    if _spm_check_package "$root/healthy" "FixtureCore" 2 2 "self-test/too-few-tests" >/dev/null 2>&1; then
        failures=$((failures + 1))
        printf 'verify-spm-core-build: SELF-TEST FAIL: accepted a run below the test floor\n' >&2
    else
        passed=$((passed + 1))
    fi

    if [[ $failures -ne 0 ]]; then
        _spm_fail "self-test: $passed passed, $failures failed"
    fi
    printf 'verify-spm-core-build: SELF-TEST PASS (%s fixtures)\n' "$passed"
}

# ---------------------------------------------------------------------------
# Argument handling
# ---------------------------------------------------------------------------

spm_self_test=0
spm_package_path="$SPM_REPO_ROOT"
spm_target="$SPM_DEFAULT_TARGET"
spm_min_compiled="$SPM_DEFAULT_MIN_COMPILED"
spm_min_tests="$SPM_DEFAULT_MIN_TESTS"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --self-test)
            spm_self_test=1
            shift
            ;;
        --package-path)
            [[ $# -ge 2 ]] || _spm_usage
            spm_package_path="$2"
            shift 2
            ;;
        --target)
            [[ $# -ge 2 ]] || _spm_usage
            spm_target="$2"
            shift 2
            ;;
        --min-compiled)
            [[ $# -ge 2 ]] || _spm_usage
            spm_min_compiled="$2"
            [[ "$spm_min_compiled" =~ ^[0-9]+$ ]] || _spm_fail "--min-compiled must be an integer"
            shift 2
            ;;
        --min-tests)
            [[ $# -ge 2 ]] || _spm_usage
            spm_min_tests="$2"
            [[ "$spm_min_tests" =~ ^[0-9]+$ ]] || _spm_fail "--min-tests must be an integer"
            shift 2
            ;;
        *)
            _spm_usage
            ;;
    esac
done

command -v swift >/dev/null 2>&1 || _spm_fail "swift is not on PATH"

if [[ $spm_self_test -eq 1 ]]; then
    _spm_self_test
    exit 0
fi

_spm_check_package "$spm_package_path" "$spm_target" "$spm_min_compiled" "$spm_min_tests" \
    "$(basename "$spm_package_path")" ||
    _spm_fail "SPM core build gate rejected $spm_package_path"
