#!/bin/bash
# 10,000 random orders of clicks, edits, Undo, commands, restarts and runs from the history (RunOnceTests), about a minute
# on 10 cores: 7,000 of anything, 3,000 that begin with a run from the history. CI runs the first 200 and 50 of them.
# Usage: Scripts/random_orders.sh [first seed]    SCRATCH=<folder> keeps the build elsewhere.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=${SCRATCH:-.build}
first=${1:-0}
swift build --build-tests --scratch-path "$scratch" > /dev/null
bundle=$(find "$scratch" -type d \( -name 'AgentRemindersScreenshotTests.xctest' -o -name '*PackageTests.xctest' \) -path '*ebug*' | head -1)
out=$(mktemp -d "${TMPDIR:-/tmp}/reminder-orders.XXXXXX")
part() {  # test, orders, first seed
    RUN_ONCE_SEEDS=$2 RUN_ONCE_FIRST=$3 xcrun xctest -XCTest "AgentRemindersScreenshotTests.RunOnceTests/$1" "$bundle" > "$out/$1-$3.txt" 2>&1
}
pids=()
for k in 0 1 2 3 4 5 6 7; do part testNoOrderOfActionsRunsAPlannedTimeTwice 875 $((first + k * 875)) & pids+=($!); done
for k in 0 1; do part testNoOrderOfAHistoryRunRunsATimeTwice 1500 $((first + k * 1500)) & pids+=($!); done
failed=0
for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
grep -h "error:" "$out"/*.txt || true
[ "$(cat "$out"/*.txt | grep -c "^Test Case.*passed")" = ${#pids[@]} ] || failed=1
[ $failed = 0 ] && echo "10,000 orders, no time ran twice" || echo "FAILED: $out"
exit $failed
