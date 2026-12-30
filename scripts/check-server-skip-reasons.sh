#!/usr/bin/env bash
# Pins the measurement batch skip reasons against the server source.
#
# Reads every `skipped` reason `POST /api/measurements/batch` can answer with
# from a HealthLog server checkout and compares it with
# `MeasurementBatchAcceptanceTests.serverSkipReasonsV151`. A reason the server
# added and the app does not list would hold its whole page (M1, 1.7).
#
# Usage: scripts/check-server-skip-reasons.sh [server-repo] [ref]
#   defaults: ~/Projects/HealthLog origin/release/v1.51.0, the tag v1.51.0
#   once that branch is gone
set -euo pipefail

server_repo="${1:-$HOME/Projects/HealthLog}"
ref="${2:-origin/release/v1.51.0}"
if [[ $# -lt 2 ]] && ! git -C "$server_repo" rev-parse -q --verify "$ref^{commit}" >/dev/null 2>&1; then
    ref="v1.51.0"
fi
here="$(cd "$(dirname "$0")/.." && pwd)"
test_file="$here/HealthLogTests/Core/MeasurementBatchAcceptanceTests.swift"

[[ -d "$server_repo/.git" ]] || { echo "check-server-skip-reasons: no server checkout at $server_repo" >&2; exit 2; }

/usr/bin/python3 - "$server_repo" "$ref" "$test_file" <<'PY'
import re, subprocess, sys

repo, ref, test_file = sys.argv[1:4]

def show(path):
    return subprocess.run(["git", "-C", repo, "show", f"{ref}:{path}"], check=True,
                          capture_output=True, text=True).stdout

files = subprocess.run(["git", "-C", repo, "ls-tree", "-r", "--name-only", ref,
                        "src/lib/measurements/batch-ingest/"], check=True,
                       capture_output=True, text=True).stdout.split()
server = set()
constants = {}
for path in files + ["src/lib/measurements/intraday-hour-buckets.ts", "src/lib/sync/tombstone-repost.ts",
                     "src/lib/validations/external-id.ts"]:
    if "__tests__" in path or not path.endswith(".ts"):
        continue
    text = show(path)
    for name, value in re.findall(r'([A-Z_]+_REASONS?)\s*=\s*"([a-z_]+)"', text):
        constants[name] = value
    # `{ ... status: "skipped", reason: X }` and `skip(X)`
    for block in re.findall(r'status:\s*"skipped",\s*reason:\s*([A-Za-z_."]+)', text):
        server.add(block)
    for arg in re.findall(r'\bskip\(\s*("[a-z_]+")\s*\)', text):
        server.add(arg)
    if path.endswith("intraday-hour-buckets.ts"):
        server.update(f'"{v}"' for v in re.findall(r':\s*"(hour_bucket_[a-z_]+)"', text))
    if path.endswith("tombstone-repost.ts"):
        server.update(f'"{v}"' for v in re.findall(r'_REASON\s*=\s*"([a-z_]+)"', text))

resolved = set()
for item in server:
    if item.startswith('"'):
        resolved.add(item.strip('"'))
    elif item in constants:
        resolved.add(constants[item])
    # Anything else (a verdict variable) is covered by the hour-bucket table.

text = open(test_file).read()
block = re.search(r'serverSkipReasonsV151: Set<String> = \[(.*?)\]', text, re.S)
pinned = set(re.findall(r'"([a-z_]+)"', block.group(1))) if block else set()

missing = sorted(resolved - pinned)
extra = sorted(pinned - resolved)
print(f"server {ref}: {sorted(resolved)}")
if missing:
    print(f"check-server-skip-reasons: the server answers with reasons the app does not pin: {missing}", file=sys.stderr)
    sys.exit(1)
if extra:
    print(f"check-server-skip-reasons: pinned but not found in the server source (verify by hand): {extra}")
print("check-server-skip-reasons: ok")
PY
