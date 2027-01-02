#!/bin/bash
# 8,000 random orders of clicks, edits, Undo, commands, restarts, repeats and runs from the history (RunOnceTests), about a
# minute on 10 cores: 10 parts side by side. RUN_ONCE_ORDERS_PER_PART: more or fewer per part.
# Usage: Scripts/random_orders.sh [first seed]    SCRATCH=<folder> keeps the build elsewhere.
set -euo pipefail
cd "$(dirname "$0")/.."
scratch=${SCRATCH:-.build}
first=${1:-0}
orders=${RUN_ONCE_ORDERS_PER_PART:-800}
swift build --build-tests --scratch-path "$scratch" > /dev/null
bundle=$(find "$scratch" -type d \( -name 'AgentRemindersScreenshotTests.xctest' -o -name '*PackageTests.xctest' \) -path '*ebug*' | head -1)
out=$(mktemp -d "$scratch/reminder-orders.XXXXXX")
out=$(cd "$out" && pwd)
part() {  # test, first seed
    TMPDIR="$out/" RUN_ONCE_SEEDS=$orders RUN_ONCE_FIRST=$2 xcrun xctest -XCTest "AgentRemindersScreenshotTests.RunOnceTests/$1" "$bundle" > "$out/$1-$2.txt" 2>&1
}
pids=()
for k in 0 1 2 3 4 5; do part testNoOrderOfActionsRunsAPlannedTimeTwice $((first + k * orders)) & pids+=($!); done
for k in 0 1; do part testNoOrderOfAHistoryRunRunsATimeTwice $((first + k * orders)) & pids+=($!); done
for k in 0 1; do part testNoOrderOfARepeatRunsASlotTwiceOrUsesExtraTimes $((first + k * orders)) & pids+=($!); done
failed=0
for pid in "${pids[@]}"; do wait "$pid" || failed=1; done
grep -h "error:" "$out"/*.txt || true
[ "$(cat "$out"/*.txt | grep -c "^Test Case.*passed")" = ${#pids[@]} ] || failed=1
[ $failed = 0 ] && echo "$((orders * ${#pids[@]})) random orders passed" || echo "FAILED: $out"
exit $failed
