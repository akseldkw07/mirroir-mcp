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

echo 'echo "unbuffered: ${NSUnbufferedIO:-no}"' > "$work/env.sh"
./timed-tests.sh bash "$work/env.sh" > "$work/out" 2>&1
expect "XCTest is told not to hold its output back" '^unbuffered: YES$'

# A rerun lists copies of the finished jobs, created after they started; a job GitHub had no
# machine for has no runner, so all its time was waiting.
mkdir "$work/bin"
cat > "$work/bin/gh" <<'EOF'
#!/usr/bin/env bash
[[ "$*" == *filter=all* ]] || { echo "asked for the last attempt only: $*" >&2; exit 1; }
job() { echo "{\"name\":\"$1\",\"workflow_name\":\"Build\",\"status\":\"completed\",\"conclusion\":\"$2\",\"runner_name\":\"$3\",\"labels\":[\"vm\"],\"steps\":[],\"html_url\":\"u\",\"created_at\":\"2026-12-20T$4:00Z\",\"started_at\":\"2026-12-20T$5:00Z\",\"completed_at\":\"2026-12-20T$6:00Z\"}"; }
echo "{\"jobs\":[$(job Slow success r1 10:00 11:00 11:20),$(job Lost cancelled "" 10:00 10:00 10:15),$(job Slow success r1 12:00 11:00 11:20),$(job Lost success r2 12:00 12:05 12:10)]}"
EOF
chmod 755 "$work/bin/gh"
PATH="$work/bin:$PATH" python3 ./ci-times.py 1 > "$work/out" 2>&1
expect "after a rerun, a finished job keeps its real wait" '^success +waited +60.0 min, ran +20.0 min .*/ Slow$'
expect "a job that never got a machine only waited" '^cancelled +waited +15.0 min, ran +0.0 min .*/ Lost$'
expect "a rerun job shows its own wait" '^success +waited +5.0 min, ran +5.0 min .*/ Lost$'
expect "a rerun's copies are not counted twice" '^  vm +3 +80 +25$'
exit "$bad"
