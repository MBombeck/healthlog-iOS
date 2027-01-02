#!/usr/bin/env bash

# Does a change touch documentation only?
#
# ci.yml asks this before it books a macOS runner: a pull request that edits
# the README does not need two builds and 15,000 tests. The answer is "true"
# only when every changed path is on the list below. Anything else, an empty
# change, an unknown commit or a failing git call answers "false", so a doubt
# always ends in the full build.
#
# Not on the list, although it looks like documentation: everything under
# HealthLog*/ (fixture READMEs are pinned by checksum), .github/ and scripts/.
#
# Usage:
#   scripts/ci-docs-only.sh BASE HEAD     # prints true or false
#   scripts/ci-docs-only.sh --self-test

set -euo pipefail

SCRIPT_PATH="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"

is_doc() {
    case "$1" in
        */../* | ../*) return 1 ;;
        docs/*.md | docs/*.png | docs/*.jpg | docs/*.jpeg | docs/*.gif | docs/*.svg | docs/*.webp | docs/*.mp4) return 0 ;;
        */*) return 1 ;;
        *.md) return 0 ;;
    esac
    return 1
}

docs_only() {
    local base="$1" head="$2" list path verdict=false
    [[ "$base" =~ ^[0-9a-f]{40}$ && ! "$base" =~ ^0+$ && "$head" =~ ^[0-9a-f]{40}$ ]] || { echo false; return; }
    list="$(mktemp "${TMPDIR:-/tmp}/ci-docs-only.XXXXXX")"
    # Three dots: what the branch changed since it left the base, not what the
    # base gained meanwhile. --no-renames: a source file moved into docs/ shows
    # up as removed too.
    if git diff --name-only --no-renames -z "$base...$head" >"$list" 2>/dev/null; then
        while IFS= read -r -d '' path; do
            if ! is_doc "$path"; then
                verdict=false
                break
            fi
            verdict=true
        done <"$list"
    fi
    rm -f "$list"
    echo "$verdict"
}

self_test() {
    local work failures=0
    work="$(mktemp -d "${TMPDIR:-/tmp}/ci-docs-only-test.XXXXXX")"
    # shellcheck disable=SC2064 # expand now, the variable is local
    trap "rm -rf '$work'" EXIT
    cd "$work"
    git init -q .
    git config user.name test
    git config user.email test@example.com
    git config commit.gpgsign false
    git config core.hooksPath /dev/null
    mkdir -p docs/media HealthLog HealthLogTests/Fixtures scripts .github/workflows
    echo a >README.md
    echo a >docs/guide.md
    echo a >HealthLog/App.swift
    echo a >HealthLogTests/Fixtures/README.md
    echo a >.github/workflows/ci.yml
    git add -A
    git commit -qm base
    local base
    base="$(git rev-parse HEAD)"

    expect() {
        local label="$1" want="$2" got
        git add -A
        git commit -qm "$label" --allow-empty
        got="$(bash "$SCRIPT_PATH" "$base" "$(git rev-parse HEAD)")"
        if [[ "$got" == "$want" ]]; then
            echo "  ok   $label: $got"
        else
            echo "  FAIL $label: expected $want, got $got" >&2
            failures=$((failures + 1))
        fi
        git reset -q --hard "$base"
    }

    echo b >README.md; echo b >docs/media/intro.mp4; echo b >"docs/a page.md"
    expect "README, a page and media" true
    git rm -q docs/guide.md
    expect "a removed page" true
    echo b >README.md; echo b >HealthLog/App.swift
    expect "README plus app source" false
    mkdir -p docs; git mv HealthLog/App.swift docs/App.md
    expect "app source moved into docs" false
    echo b >HealthLogTests/Fixtures/README.md
    expect "a fixture README" false
    echo b >.github/workflows/ci.yml
    expect "a workflow" false
    echo b >docs/tool.sh
    expect "a script in docs" false
    expect "an empty change" false

    local zero
    zero="$(printf '0%.0s' {1..40})"
    [[ "$(bash "$SCRIPT_PATH" "$zero" "$base")" == false ]] || { echo "  FAIL accepted an empty base" >&2; failures=$((failures + 1)); }
    [[ "$(bash "$SCRIPT_PATH" "${zero%0}1" "$base")" == false ]] || { echo "  FAIL accepted an unknown base" >&2; failures=$((failures + 1)); }

    if [[ "$failures" -ne 0 ]]; then
        echo "ci-docs-only self-test: FAIL ($failures)" >&2
        exit 1
    fi
    echo "ci-docs-only self-test: PASS"
}

case "${1:-}" in
    --self-test) [[ $# -eq 1 ]] || exit 2; self_test ;;
    *) [[ $# -eq 2 ]] || { echo "usage: ci-docs-only.sh BASE HEAD | --self-test" >&2; exit 2; }; docs_only "$1" "$2" ;;
esac
