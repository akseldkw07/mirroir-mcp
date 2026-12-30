#!/usr/bin/env bash
# ABOUTME: Runs a test command unchanged, then reports its build time, failures and slowest tests.
# ABOUTME: Usage: scripts/ci/timed-tests.sh swift test --filter X; exits with the command's own status.

set -uo pipefail
(( $# > 0 )) || { echo "Usage: timed-tests.sh COMMAND [ARGUMENT...]" >&2; exit 2; }

here="$(cd "$(dirname "$0")" && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkfifo "$work/pipe"

report() {
    local first
    first="$(cat "$work/first" 2>/dev/null)"
    echo
    echo "=== Where the time went: $SECONDS s in all, first test after ${first:-(no test started)}${first:+ s} ==="
    python3 "$here/test-times.py" "$work/log" || echo "test-times.py failed; the tests' own result is not affected" >&2
}

# In the background, so a time limit's signal is handled while the tests still run.
awk -v log_file="$work/log" -v first="$work/first" '
    BEGIN { srand(); began = srand() }
    { print; fflush(); print > log_file; fflush(log_file) }
    !seen && /Test Case .* started/ { seen = 1; srand(); print srand() - began > first; close(first) }
' < "$work/pipe" &
copy=$!
: > "$work/log"
# Into a pipe, XCTest holds its output back until it ends: every test would seem to start at
# once, and a run stopped at a time limit would not show which test hung.
export NSUnbufferedIO=YES
"$@" > "$work/pipe" 2>&1 &
command_pid=$!
stopped() {
    kill "-$1" "$command_pid" 2>/dev/null
    echo "=== Stopped by SIG$1 after $SECONDS s, before the tests finished ==="
    report
    exit "$2"
}
trap 'stopped INT 130' INT
trap 'stopped TERM 143' TERM
wait "$command_pid"
status=$?
wait "$copy"
report
(( status == 0 )) || echo "=== FAILED: exit $status from: $* ==="
exit "$status"
