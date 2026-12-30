#!/usr/bin/env bash
# ABOUTME: Tests timed-tests.sh and test-times.py on canned XCTest output: exit status, failures, unfinished tests, slowest first.
# ABOUTME: Runs no real test suite.

set -uo pipefail
cd "$(dirname "$0")" || exit 1
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
unset GITHUB_STEP_SUMMARY
bad=0
expect() { # $1: what, $2: pattern the output must hold
    if grep -qE -- "$2" "$work/out"; then echo "ok   $1"; else echo "FAIL $1"; cat "$work/out"; bad=1; fi
}
line() { echo "echo \"Test Case '-[T.$1 $2]' $3\""; }

{ line A testFast "started."; line A testFast "passed (0.5 seconds)."; line B testSlow "started."; line B testSlow "passed (90.0 seconds)."; } > "$work/pass.sh"
GITHUB_STEP_SUMMARY="$work/summary" ./timed-tests.sh bash "$work/pass.sh" > "$work/out" 2>&1; status=$?
expect "a passing run exits 0 and counts its tests" '^Tests: 2 run, 0 failed, 0 never finished, 90 s in tests$'
(( status == 0 )) || { echo "FAIL exit $status, not 0"; bad=1; }
[[ "$(grep -A1 '^Slowest' "$work/out" | tail -1)" == *"90.0 s  T.B/testSlow" ]] && echo "ok   the slowest test comes first" || { echo "FAIL slowest first"; bad=1; }
grep -q 'T.B/testSlow' "$work/summary" && echo "ok   the job summary gets the report" || { echo "FAIL job summary"; bad=1; }

{ line A testBad "started."; echo 'echo "/x/A.swift:9: error: -[T.A testBad] : XCTAssertEqual failed: (\"1\") is not equal to (\"2\") - why"'
  line A testBad "failed (1.0 seconds)."; line A testCrash "started."; echo 'echo "Fatal error: index out of range"; exit 7'; } > "$work/fail.sh"
./timed-tests.sh bash "$work/fail.sh" > "$work/out" 2>&1; status=$?
(( status == 7 )) && echo "ok   the command's exit status is kept" || { echo "FAIL exit $status, not 7"; bad=1; }
expect "a failure comes with XCTest's own error" '^      /x/A.swift:9: error: .*\("1"\) is not equal to \("2"\) - why$'
expect "a test that crashed is named" '^  T.A/testCrash$'
expect "so is the crash" '^  Fatal error: index out of range$'

echo 'echo "/x/B.swift:3:1: error: cannot find foo in scope"; exit 1' > "$work/build.sh"
./timed-tests.sh bash "$work/build.sh" > "$work/out" 2>&1
expect "a build failure is reported, with no test started" '^  /x/B.swift:3:1: error: cannot find foo in scope$'

{ line A testHang "started."; echo 'exec sleep 30'; } > "$work/hang.sh"
./timed-tests.sh bash "$work/hang.sh" > "$work/out" 2>&1 &
pid=$!; sleep 2; kill -TERM "$pid"; wait "$pid"; status=$?
(( status == 143 )) && echo "ok   a time limit's signal ends it" || { echo "FAIL exit $status, not 143"; bad=1; }
expect "and the test that hung is named" '^  T.A/testHang$'
exit "$bad"
