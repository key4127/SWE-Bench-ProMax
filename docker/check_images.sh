#!/bin/bash
# Check task images:
#   1. /testbed HEAD must be the instance's base commit, no commit outside HEAD's history may be
#      reachable or present in the object store, and git status must be clean.
#   2. Neither /tmp/patch.diff nor /tmp/evaluate-online.sh (nor stray *.patch / *.diff in /tmp or
#      /var/tmp) may exist.
#   3. No leaked evaluation build/test outputs may exist (/testbed/dist/bin, Bazel bazel-out /
#      command.log / action_cache, Rust /testbed/target, surefire-reports, test-results,
#      .pytest_cache, or /testbed __pycache__).
#   4. Image layer history must not contain leaked build commands (test_patch, /tmp/test.patch,
#      /eval.sh, or tail -f /dev/null).
#
#   bash docker/check_images.sh <repo>         (V1: data/swe-bench-promax.json, <repo>:<id>)
#   bash docker/check_images.sh <repo> --v2    (V2: data/v2/swe-bench-promax.json, <repo>:v2-<id>)
set -euo pipefail
REPO=${1:?usage: check_images.sh <repo> [--v2]}
MODE=${2:-}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
if [ "$MODE" = "--v2" ]; then
  DATA="$ROOT/data/v2/swe-bench-promax.json"
  TAG_PREFIX="v2-"
else
  DATA="$ROOT/data/swe-bench-promax.json"
  TAG_PREFIX=""
fi
[ -f "$DATA" ] || { echo "ERROR: dataset JSON not found: $DATA" >&2; exit 1; }

mapfile -t ROWS < <(python3 -c "import json,sys; data=json.load(open(sys.argv[1])); assert data; [print(r['instance_id'], r['base_commit']) for r in data]" "$DATA")
[ "${#ROWS[@]}" -gt 0 ] || { echo "ERROR: no instances loaded from $DATA" >&2; exit 1; }

fail=0
for row in "${ROWS[@]}"; do
  read -r iid base <<<"$row"
  img="$REPO:${TAG_PREFIX}${iid}"
  hist_leak=$(docker history --no-trunc --format '{{.CreatedBy}}' "$img" 2>/dev/null | grep -cE 'tail -f /dev/null|test_patch|/tmp/test\.patch|/eval\.sh' || true)
  out=$(docker run --rm --network none --entrypoint "" "$img" bash -c '
    cd /testbed
    head=$(git rev-parse HEAD)
    future=$(git rev-list --all --not HEAD | wc -l)
    objs=$(git cat-file --batch-all-objects --batch-check="%(objecttype)" | grep -c "^commit" || true)
    reach=$(git rev-list --all HEAD | wc -l)
    dirty=$(git status --porcelain | wc -l)
    tmp_leak=$(find /tmp /var/tmp -maxdepth 3 \( -name "patch.diff" -o -name "evaluate-online.sh" -o -name "evaluate.sh" -o -name "*.patch" -o -name "*.diff" \) 2>/dev/null | wc -l)
    [ -e /eval.sh ] && tmp_leak=$((tmp_leak + 1))
    build_leak=0
    [ -e /testbed/dist/bin ] && build_leak=$((build_leak + 1))
    [ -f /testbed/Cargo.toml ] && [ -d /testbed/target ] && build_leak=$((build_leak + 1))
    [ -f /testbed/go.mod ] && [ -d /root/.cache/go-build ] && build_leak=$((build_leak + 1))
    b_out=$(find /root/.cache/bazel /tmp/omnigril_*_bazel_root -maxdepth 5 \( -name "bazel-out" -o -name "command.log" -o -name "action_cache" \) 2>/dev/null | wc -l)
    rep=$(find /testbed \( -name "surefire-reports" -o -name "test-results" -o -name ".pytest_cache" -o -name "__pycache__" -o -name "*.pyc" \) -not -path "*/.git/*" -not -path "*/node_modules/*" 2>/dev/null | wc -l)
    build_leak=$((build_leak + b_out + rep))
    echo "$head $future $objs $reach $dirty $tmp_leak $build_leak"
  ') || { echo "$iid FAIL (docker run failed)"; fail=1; continue; }
  read -r head future objs reach dirty tmp_leak build_leak <<<"$out"
  if [ "$head" = "$base" ] && [ "$future" = 0 ] && [ "$objs" = "$reach" ] && [ "$dirty" = 0 ] && [ "$tmp_leak" = 0 ] && [ "$build_leak" = 0 ] && [ "$hist_leak" = 0 ]; then
    s=OK
  else
    s=FAIL
    fail=1
  fi
  echo "$iid $s head=${head:0:10} future=$future commit_objects=$objs reachable=$reach dirty=$dirty tmp_leak=$tmp_leak build_leak=$build_leak hist_leak=$hist_leak"
done
exit $fail
