#!/usr/bin/env bash
# ABOUTME: Tests host-loop.sh against stub tart and gh commands on PATH, which record every call.
# ABOUTME: Nothing reaches a real VM or GitHub.

set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/bin"

cat > "$WORK/bin/tart" <<'EOF'
#!/usr/bin/env bash
echo "tart $*" >> "$STUB_LOG"
# `run` keeps the jitconfig the guest would read from the shared job directory.
if [[ "$1" == "run" ]]; then
    for arg in "$@"; do
        [[ "$arg" == --dir=job:* ]] && cp "${arg#--dir=job:}/jitconfig" "$STUB_SEEN_JIT"
    done
    [[ -n "${STUB_RUN_SECS:-}" ]] && sleep "$STUB_RUN_SECS"
    # A VM whose runner never gets a job stays up until it is stopped.
    [[ -n "${STUB_RUN_BLOCK:-}" ]] && sleep 60
    exit "${STUB_RUN_EXIT:-0}"
fi
[[ "$1" == "clone" ]] && exit "${STUB_CLONE_EXIT:-0}"
exit 0
EOF

cat > "$WORK/bin/gh" <<'EOF'
#!/usr/bin/env bash
echo "gh $*" >> "$STUB_LOG"
[[ "$*" == *generate-jitconfig* && -n "${STUB_JIT_FAIL:-}" ]] && { echo "gh: Must have admin rights (HTTP 403)" >&2; exit 1; }
[[ "$*" == *generate-jitconfig* ]] && echo '{"runner":{"id":4321},"encoded_jit_config":"JIT-TOKEN"}'
# Runs with a job waiting for the label: run 777 holds STUB_WAITING_JOBS of them.
[[ "$*" == *"actions/runs?status="* ]] && echo 777
if [[ "$*" == *"actions/runs/777/jobs"* ]]; then
    case "$*" in
        # GitHub lists a job under its runner some seconds after the runner turns busy.
        *runner_name*)
            echo x >> "$STUB_LOG.lookups"
            (( $(wc -l < "$STUB_LOG.lookups") > ${STUB_LOOKUP_MISSES:-0} )) && echo "555 Build / Unit tests" ;;
        *workflow_name*) echo "42 Build / Unit tests" ;;
        *) echo "${STUB_WAITING_JOBS:-1}" ;;
    esac
fi
if [[ "$*" == *"actions/jobs/555/logs"* ]]; then
    printf '%s\n' "2026-12-20T11:04:00Z compiling" "2026-12-20T11:05:00Z /x/A.swift:9: error: -[T.A testBad] : boom" "2026-12-20T11:05:00Z ##[error]Process completed with exit code 1."
    exit 0
fi
if [[ -n "${STUB_GH_DOWN:-}" && "$*" != *generate-jitconfig* ]]; then echo '{"message":"Server Error"}'; echo "gh: Server Error (HTTP 502)" >&2; exit 1; fi
[[ "$*" == *"actions/jobs/555"* ]] && echo "${STUB_JOB:-}"
# Whether the registered runner is running a job.
[[ "$*" == *"actions/runners/4321 "* || "$*" == *"actions/runners/4321" ]] && [[ "$*" != *DELETE* ]] \
    && echo "online ${STUB_RUNNER_BUSY:-true}"
# GitHub removes a one-job runner after its job, so deleting it again is a 404.
[[ "$*" == *"-X DELETE"* ]] && exit 1
exit 0
EOF
# Records the assertion flags, then runs the command it was given, as caffeinate does.
cat > "$WORK/bin/caffeinate" <<'EOF'
#!/usr/bin/env bash
echo "caffeinate $*" >> "$STUB_LOG"
while [[ "${1:-}" == -* ]]; do shift; done
exec "$@"
EOF
chmod 755 "$WORK/bin/tart" "$WORK/bin/gh" "$WORK/bin/caffeinate"

export PATH="$WORK/bin:$PATH"
export VM_RUNNER_REPO=owner/repo VM_RUNNER_IMAGE=base-image VM_RUNNER_LABEL=test-label
export STUB_LOG="$WORK/calls.log" STUB_SEEN_JIT="$WORK/seen-jit"
export VM_RUNNER_IDLE_POLL_SECS=1 VM_RUNNER_RECORDS="$WORK/jobs.jsonl"

# With no job waiting, the loop keeps polling GitHub and starts no VM.
: > "$STUB_LOG"
STUB_WAITING_JOBS=0 bash "$HERE/host-loop.sh" --once > "$WORK/out.log" 2>&1 &
idle_pid=$!
sleep 3
kill "$idle_pid" 2>/dev/null || true
wait "$idle_pid" 2>/dev/null || true
if ! grep -q '^tart clone' "$STUB_LOG" && grep -q 'actions/runs?status=' "$STUB_LOG"; then
    echo "ok   no VM boots while no job is waiting"
else
    echo "FAIL no VM boots while no job is waiting"; cat "$STUB_LOG" "$WORK/out.log"; exit 1
fi
if ! grep -q '^caffeinate' "$STUB_LOG"; then
    echo "ok   the idle loop holds no sleep assertion"
else
    echo "FAIL the idle loop holds no sleep assertion"; cat "$STUB_LOG" "$WORK/out.log"; exit 1
fi

: > "$STUB_LOG"
if bash "$HERE/host-loop.sh" --once > "$WORK/out.log" 2>&1; then status=0; else status=$?; fi
if (( status == 0 )); then
    echo "ok   a clean job exits 0, though its runner is already gone"
else
    echo "FAIL a clean job exits 0, though its runner is already gone (exit $status)"
    cat "$STUB_LOG" "$WORK/out.log"; exit 1
fi
if grep -q '^tart clone base-image mirroir-vm-' "$STUB_LOG"; then
    echo "ok   the VM is cloned from the image"
else
    echo "FAIL the VM is cloned from the image"; cat "$STUB_LOG" "$WORK/out.log"; exit 1
fi
# Idle sleep is held off on any power source, system sleep on AC power (caffeinate
# drops -s on battery by itself), for as long as `tart run` lives.
if grep -q '^caffeinate -is tart run .*mirroir-vm-' "$STUB_LOG" && grep -q '^tart run ' "$STUB_LOG"; then
    echo "ok   the job VM runs under a sleep assertion"
else
    echo "FAIL the job VM runs under a sleep assertion"; cat "$STUB_LOG" "$WORK/out.log"; exit 1
fi
if [[ "$(cat "$STUB_SEEN_JIT" 2>/dev/null)" == JIT-TOKEN ]]; then
    echo "ok   the VM gets its JIT config through the shared job directory"
else
    echo "FAIL the VM gets its JIT config through the shared job directory"; cat "$STUB_LOG"; exit 1
fi
if grep -q '^tart delete mirroir-vm-' "$STUB_LOG" \
    && grep -q 'gh api -X DELETE repos/owner/repo/actions/runners/4321' "$STUB_LOG"; then
    echo "ok   the VM and its runner registration are deleted after the job"
else
    echo "FAIL the VM and its runner registration are deleted after the job"; cat "$STUB_LOG"; exit 1
fi

: > "$STUB_LOG"
if STUB_RUN_EXIT=3 bash "$HERE/host-loop.sh" --once > "$WORK/out.log" 2>&1; then status=0; else status=$?; fi
if (( status != 0 )) && grep -q '^tart delete mirroir-vm-' "$STUB_LOG" \
    && grep -q 'actions/runners/4321' "$STUB_LOG"; then
    echo "ok   a failed VM fails --once and is still deleted with its runner"
else
    echo "FAIL a failed VM fails --once and is still deleted with its runner (exit $status)"
    cat "$STUB_LOG" "$WORK/out.log"; exit 1
fi

# A VM whose runner gets no job (the job was cancelled, or another runner took
# it) is stopped after the grace period instead of holding its cores.
: > "$STUB_LOG"
STUB_RUN_BLOCK=1 STUB_RUNNER_BUSY=false VM_RUNNER_IDLE_GRACE_SECS=2 \
    bash "$HERE/host-loop.sh" --once > "$WORK/out.log" 2>&1 &
grace_pid=$!
for _ in $(seq 1 30); do kill -0 "$grace_pid" 2>/dev/null || break; sleep 1; done
if ! kill -0 "$grace_pid" 2>/dev/null && grep -q '^tart delete mirroir-vm-' "$STUB_LOG"; then
    echo "ok   a VM whose runner gets no job is stopped and deleted"
    if grep -q 'got no job within 2s.*runner: online false' "$WORK/out.log" && grep -q '    42 Build / Unit tests' "$WORK/out.log" \
        && [[ "$(tail -1 "$VM_RUNNER_RECORDS" | jq -r '"\(.outcome) \(.job)"')" == "no-job null" ]]; then
        echo "ok   it says what was still waiting and whether the runner was connected"
    else
        echo "FAIL it says what was still waiting and whether the runner was connected"; cat "$WORK/out.log" "$VM_RUNNER_RECORDS"; exit 1
    fi
else
    kill "$grace_pid" 2>/dev/null || true
    echo "FAIL a VM whose runner gets no job is stopped and deleted"; cat "$STUB_LOG" "$WORK/out.log"; exit 1
fi

# Each job leaves its wait, its run and its long steps in the log, and one JSON line.
: > "$STUB_LOG"
STUB_JOB='{"id":555,"workflow_name":"Build","name":"Unit tests","head_branch":"fix","status":"completed","conclusion":"success","html_url":"https://example.test/555","created_at":"2026-12-20T10:00:00Z","started_at":"2026-12-20T11:00:00Z","completed_at":"2026-12-20T11:05:00Z","steps":[{"name":"Checkout","started_at":"2026-12-20T11:00:00Z","completed_at":"2026-12-20T11:00:02Z"},{"name":"Tests","started_at":"2026-12-20T11:00:02Z","completed_at":"2026-12-20T11:05:00Z"},{"name":"Never ran","started_at":null,"completed_at":null}]}' \
    STUB_RUN_SECS=2 bash "$HERE/host-loop.sh" --once > "$WORK/out.log" 2>&1 || true
if grep -q 'job: Build / Unit tests \[fix\]: success, waited 3600s, ran 300s' "$WORK/out.log" && grep -q '^    298s  Tests$' "$WORK/out.log" \
    && ! grep -q 'Checkout\|Never ran' "$WORK/out.log" \
    && [[ "$(tail -1 "$VM_RUNNER_RECORDS" | jq -r '"\(.outcome) \(.job.name)"')" == "finished Unit tests" ]]; then
    echo "ok   a finished job's wait, run and long steps are logged and recorded"
else
    echo "FAIL a finished job's wait, run and long steps are logged and recorded"; cat "$WORK/out.log" "$VM_RUNNER_RECORDS"; exit 1
fi

STUB_JOB='{"id":555,"workflow_name":"Build","name":"Unit tests","conclusion":"failure","steps":[{"name":"Tests","conclusion":"failure","started_at":null,"completed_at":null}]}' \
    STUB_RUN_SECS=2 bash "$HERE/host-loop.sh" --once > "$WORK/out.log" 2>&1 || true
if grep -q '^    FAILED STEP: Tests$' "$WORK/out.log" && grep -q '^    /x/A.swift:9: error: -\[T.A testBad\] : boom$' "$WORK/out.log" && ! grep -q compiling "$WORK/out.log"; then
    echo "ok   a failed job's step and its own errors are logged"
else
    echo "FAIL a failed job's step and its own errors are logged"; cat "$WORK/out.log"; exit 1
fi

# The first two lookups find nothing: each asks for running and for queued runs.
rm -f "$STUB_LOG.lookups"
STUB_LOOKUP_MISSES=4 STUB_JOB='{"id":555,"workflow_name":"Build","name":"Unit tests","conclusion":"success","steps":[]}' \
    VM_RUNNER_POLL_SECS=1 STUB_RUN_SECS=8 bash "$HERE/host-loop.sh" --once > "$WORK/out.log" 2>&1 || true
if (( $(grep -c 'got a job' "$WORK/out.log") == 1 )) && grep -q 'runs Build / Unit tests (job 555)' "$WORK/out.log" \
    && grep -q 'job: Build / Unit tests' "$WORK/out.log"; then
    echo "ok   a job GitHub lists late is still found, named and reported"
else
    echo "FAIL a job GitHub lists late is still found, named and reported"; cat "$WORK/out.log"; exit 1
fi

if STUB_JIT_FAIL=1 bash "$HERE/host-loop.sh" --once > "$WORK/out.log" 2>&1; then status=0; else status=$?; fi
if (( status != 0 )) && grep -q 'GitHub request failed (gh exit 1): gh: Must have admin rights (HTTP 403)' "$WORK/out.log" && grep -q 'FAILED: GitHub registered no runner' "$WORK/out.log"; then
    echo "ok   a refused registration is logged with GitHub's answer"
else
    echo "FAIL a refused registration is logged with GitHub's answer (exit $status)"; cat "$WORK/out.log"; exit 1
fi

STUB_GH_DOWN=1 bash "$HERE/host-loop.sh" --once > "$WORK/out.log" 2>&1 &
down_pid=$!
sleep 4; kill "$down_pid" 2>/dev/null || true; wait "$down_pid" 2>/dev/null || true
if (( $(grep -c 'GitHub request failed.*HTTP 502' "$WORK/out.log") == 1 )) && ! grep -q 'syntax error' "$WORK/out.log"; then
    echo "ok   an outage is logged once, not on every poll"
else
    echo "FAIL an outage is logged once, not on every poll"; cat "$WORK/out.log"; exit 1
fi

: > "$STUB_LOG"
if STUB_CLONE_EXIT=1 bash "$HERE/host-loop.sh" --once > "$WORK/out.log" 2>&1; then status=0; else status=$?; fi
if (( status != 0 )) && ! grep -q generate-jitconfig "$STUB_LOG"; then
    echo "ok   a failed clone fails --once and registers no runner"
else
    echo "FAIL a failed clone fails --once and registers no runner (exit $status)"
    cat "$STUB_LOG" "$WORK/out.log"; exit 1
fi

# The guest turns Notification Center's banners off for good: a banner no one
# dismisses (macOS 15's "See what's new") holds a display-sized window over
# FakeMirroring, and input refuses to click through it.
cat > "$WORK/bin/launchctl" <<'EOF'
#!/usr/bin/env bash
echo "launchctl $*" >> "$STUB_LOG"
EOF
chmod 755 "$WORK/bin/launchctl"
: > "$STUB_LOG"
if bash "$HERE/quiet-notifications.sh" > "$WORK/out.log" 2>&1; then status=0; else status=$?; fi
agent="gui/$(id -u)/com.apple.notificationcenterui.agent"
if (( status == 0 )) && grep -qx "launchctl disable $agent" "$STUB_LOG" \
    && grep -qx "launchctl bootout $agent" "$STUB_LOG"; then
    echo "ok   the guest disables and stops Notification Center's banners"
else
    echo "FAIL the guest disables and stops Notification Center's banners (exit $status)"
    cat "$STUB_LOG" "$WORK/out.log"; exit 1
fi
