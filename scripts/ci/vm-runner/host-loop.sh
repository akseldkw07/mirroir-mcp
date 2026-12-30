#!/usr/bin/env bash
# ABOUTME: Host side of the self-hosted CI runner: clones a fresh macOS VM per job, registers a one-job
# ABOUTME: (JIT) GitHub runner in it, waits for the VM to finish the job, then deletes the VM and the runner.

set -euo pipefail

usage() {
    cat <<'EOF'
Usage: host-loop.sh [--once] [--slot N]

Waits until GitHub has a job queued for the runner's label, then serves it in a
fresh VM, forever (or once with --once). No VM runs while nothing is queued.
Run one loop per slot; Apple's license allows two macOS VMs per Mac.

Environment:
  VM_RUNNER_REPO      owner/repo the runner serves (required)
  VM_RUNNER_IMAGE     local Tart VM to clone per job (default: mirroir-ci)
  VM_RUNNER_LABEL     runner label the workflows target through MACOS_VM_RUNNER (default: mirroir-vm)
  VM_RUNNER_MAX_SECS  stop a VM that has run this long (default: 10800, three hours)
  VM_RUNNER_GROUP_ID  runner group id (default: 1, the repository's default group)
  VM_RUNNER_RECORDS   a JSON line per VM is appended here (default: ~/Library/Logs/mirroir-vm-runner.jobs.jsonl)
  VM_RUNNER_IDLE_POLL_SECS  how often to ask GitHub for a queued job (default: 20)
EOF
}

once=0
slot=1
while (( $# > 0 )); do
    case "$1" in
        --once) once=1 ;;
        --slot) slot="$2"; shift ;;
        -h|--help) usage; exit 0 ;;
        *) usage >&2; exit 2 ;;
    esac
    shift
done

: "${VM_RUNNER_REPO:?set VM_RUNNER_REPO to owner/repo}"
IMAGE="${VM_RUNNER_IMAGE:-mirroir-ci}"
LABEL="${VM_RUNNER_LABEL:-mirroir-vm}"
MAX_SECS="${VM_RUNNER_MAX_SECS:-10800}"
GROUP_ID="${VM_RUNNER_GROUP_ID:-1}"
POLL_SECS="${VM_RUNNER_POLL_SECS:-5}"
MAX_JOB_LOOKUPS=20
IDLE_POLL_SECS="${VM_RUNNER_IDLE_POLL_SECS:-20}"
# A VM boots for a queued job, but the job can be cancelled (a push run's
# duplicate, once its pull request run starts) or taken by another runner
# before this one is up. A runner that has run no job by then is stopped.
IDLE_GRACE_SECS="${VM_RUNNER_IDLE_GRACE_SECS:-300}"

RECORDS="${VM_RUNNER_RECORDS:-$HOME/Library/Logs/mirroir-vm-runner.jobs.jsonl}"
# A gap this long between two polls means the Mac slept.
SLEEP_GAP_SECS=60

log() { echo "[vm-runner $slot $(date '+%Y-%m-%d %H:%M:%S')] $*"; }

# --- Timing. Everything below only reports: a failed call to GitHub loses a line of
# the log and never affects the job.

# The jobs waiting for LABEL as "<minutes waited> <workflow> / <job>", longest first.
waiting_jobs() {
    local status run
    for status in queued in_progress; do
        for run in $(gh api "repos/$VM_RUNNER_REPO/actions/runs?status=$status&per_page=50" \
                --jq '.workflow_runs[].id' 2>/dev/null); do
            gh api "repos/$VM_RUNNER_REPO/actions/runs/$run/jobs?per_page=100" \
                --jq ".jobs[] | select(.status == \"queued\" and (.labels | index(\"$LABEL\")))
                      | \"\(((now - (.created_at | fromdate)) / 60) | floor) \(.workflow_name) / \(.name)\"" 2>/dev/null
        done
    done | grep -E '^[0-9]+ .* / ' | sort -rn
}

log_queue() {
    local jobs
    jobs="$(waiting_jobs)"
    [[ -n "$jobs" ]] || { log "queue: no job waiting"; return 0; }
    log "queue: $(wc -l <<<"$jobs" | tr -d ' ') waiting for this label (minutes waited, job):"
    sed 's/^/    /' <<<"$jobs"
}

# The id of the job runner $1 is running.
job_of_runner() {
    local status run
    # A run whose first job just started can still be listed as queued.
    for status in in_progress queued; do
        for run in $(ask "repos/$VM_RUNNER_REPO/actions/runs?status=$status&per_page=50" \
                --jq '.workflow_runs[].id'); do
            ask "repos/$VM_RUNNER_REPO/actions/runs/$run/jobs?per_page=100" \
                --jq ".jobs[] | select(.runner_name == \"$1\") | \"\(.id) \(.workflow_name) / \(.name)\"" || true
        done
    done | grep -E '^[0-9]+ ' | head -1
}

# Where a finished job's time went: its wait, its run and each step of 5 s or more.
log_job() {
    jq -r 'def secs(a; b): if a and b then ((b | fromdate) - (a | fromdate)) else 0 end;
        "job: \(.workflow_name) / \(.name) [\(.head_branch)]: \(.conclusion // .status), waited \(secs(.created_at; .started_at))s, ran \(secs(.started_at; .completed_at))s  \(.html_url)",
        (.steps | map({name, s: secs(.started_at; .completed_at)}) | map(select(.s >= 5)) | sort_by(-.s)[] | "    \(.s)s  \(.name)")' \
        <<<"$1" 2>/dev/null | { IFS= read -r first && log "$first"; cat; }
    [[ "$(jq -r .conclusion <<<"$1")" == failure ]] || return 0
    jq -r '.steps[] | select(.conclusion == "failure") | "    FAILED STEP: \(.name)"' <<<"$1"
    # The errors themselves, as the job printed them.
    ask --allow-escape-sequences "repos/$VM_RUNNER_REPO/actions/jobs/$(jq -r .id <<<"$1")/logs" \
        | grep -E '##\[error\]|: error: |^[^ ]+ error: |Fatal error|=== FAILED' | cut -d' ' -f2- | cut -c1-400 | awk '!seen[$0]++' | head -20 | sed 's/^/    /'
    return 0
}

# One JSON line per VM, for scripts/ci/ci-times.py. $1: outcome, $2: the job's JSON or nothing.
record() {
    jq -cn --arg vm "$name" --arg outcome "$1" --arg image "$IMAGE" --argjson job "${2:-null}" \
        --argjson clone "$clone_secs" --argjson online "$online_secs" --argjson busy "$busy_secs" \
        --argjson total "$((SECONDS - started))" --argjson slept "$slept_secs" \
        '{at: (now | todate), vm: $vm, image: $image, outcome: $outcome, clone_s: $clone, boot_to_online_s: $online,
          boot_to_job_s: $busy, vm_total_s: $total, mac_slept_s: $slept,
          job: ($job | if . then {id, workflow: .workflow_name, name, branch: .head_branch, conclusion, created_at, started_at, completed_at, html_url} else null end)}' \
        >> "$RECORDS" 2>/dev/null || log "could not write $RECORDS"
}

# `gh api`, but a failure is logged with GitHub's own answer instead of printing it as
# if it were the reply. The same failure is logged once per ERROR_REPEAT_SECS: the loop
# asks every few seconds, and an outage would fill the log.
ERROR_REPEAT_SECS=600
error_file="$(mktemp)"
trap 'rm -f "$error_file" "$error_file".*' EXIT
ask() {
    local reply status key seen
    reply="$(gh api "$@" 2>"$error_file")" && { printf '%s\n' "$reply"; return 0; }
    status=$?
    reply="$(printf '%s %s' "$(cat "$error_file")" "$reply" | tr -s '\n ' ' ' | cut -c1-600)"
    key="$(printf '%s' "$reply" | cksum | cut -d' ' -f1)"
    seen="$(cat "$error_file.seen.$key" 2>/dev/null || echo 0)"
    if (( $(date +%s) - seen >= ERROR_REPEAT_SECS )); then
        date +%s > "$error_file.seen.$key"
        log "GitHub request failed (gh exit $status): $reply [${*:1:3}]" >&2
    fi
    return "$status"
}

# Whether GitHub has a job queued for LABEL. A job of an in-progress run can
# still be queued (it waits for a runner while its siblings run), so both kinds
# of run are checked.
job_waiting() {
    local status run waiting
    for status in queued in_progress; do
        for run in $(ask "repos/$VM_RUNNER_REPO/actions/runs?status=$status&per_page=50" \
                --jq '.workflow_runs[].id'); do
            waiting="$(ask "repos/$VM_RUNNER_REPO/actions/runs/$run/jobs?per_page=100" \
                --jq "[.jobs[] | select(.status == \"queued\" and (.labels | index(\"$LABEL\")))] | length")" || continue
            (( ${waiting:-0} > 0 )) && return 0
        done
    done
    return 1
}

# One job: a fresh VM, a runner registered for exactly one job, and cleanup
# of both whatever happens to the job. A subshell, so its EXIT trap cleans up
# on every path; each step checks its own failure, since `run_one || ...`
# turns errexit off inside it.
run_one() (
    name="mirroir-vm-$(hostname -s)-$slot-$(date +%s)"
    job_dir="$(mktemp -d)" || exit 1
    runner_id=""
    vm_pid=""

    # Best effort, every step: errexit still applies inside an EXIT trap, so
    # one failing command here would replace the job's exit status.
    cleanup() {
        if [[ -n "$vm_pid" ]]; then kill "$vm_pid" 2>/dev/null || true; fi
        tart stop "$name" >/dev/null 2>&1 || true
        tart delete "$name" >/dev/null 2>&1 || true
        # An ephemeral runner unregisters itself after its job (so this is
        # usually a 404); one whose VM was stopped first would linger offline.
        if [[ -n "$runner_id" ]]; then
            gh api -X DELETE "repos/$VM_RUNNER_REPO/actions/runners/$runner_id" >/dev/null 2>&1 || true
        fi
        rm -rf "$job_dir" || true
    }
    trap cleanup EXIT

    clone_secs=0
    online_secs=null
    busy_secs=null
    slept_secs=0
    fail() { log "$name FAILED: $*"; exit 1; }
    log "cloning $IMAGE into $name"
    started=$SECONDS
    tart clone "$IMAGE" "$name" || fail "tart clone $IMAGE failed (exit $?); its message is above. Images here: $(tart list --quiet 2>/dev/null | tr '\n' ' ')"
    clone_secs=$((SECONDS - started))

    reply="$(ask -X POST "repos/$VM_RUNNER_REPO/actions/runners/generate-jitconfig" \
        -f name="$name" -F runner_group_id="$GROUP_ID" -f "labels[]=$LABEL" -f work_folder=_work)" \
        || fail "GitHub registered no runner for $VM_RUNNER_REPO; its answer is above, or was logged less than $((ERROR_REPEAT_SECS / 60)) minutes ago"
    runner_id="$(jq -r '.runner.id' <<<"$reply")" || fail "GitHub's runner registration could not be read: $(cut -c1-300 <<<"$reply")"
    # The guest agent reads this file from the shared directory and starts the runner with it.
    (umask 077 && jq -r '.encoded_jit_config' <<<"$reply" > "$job_dir/jitconfig") || fail "could not write the runner's config to $job_dir"

    log "starting $name (runner $runner_id, label $LABEL)"
    # The Mac must not sleep under a job: GitHub loses the runner and fails the
    # job. caffeinate holds its assertions only while `tart run` lives, so an idle
    # loop still lets the Mac sleep. -i holds off idle sleep on any power source;
    # -s holds off system sleep and counts on AC power only. caffeinate passes on
    # tart's exit status; if it is killed first, `tart stop` in cleanup ends the VM.
    caffeinate -is tart run --no-graphics --dir="job:$job_dir" "$name" &
    vm_pid=$!
    started=$SECONDS
    ran_a_job=0
    job_id=""
    log_queue
    polled=$SECONDS
    job_lookups=0
    while kill -0 "$vm_pid" 2>/dev/null; do
        if (( SECONDS - polled >= SLEEP_GAP_SECS )); then
            slept_secs=$((slept_secs + SECONDS - polled))
            log "$name: no poll for $((SECONDS - polled))s: the Mac slept, or GitHub did not answer"
        fi
        polled=$SECONDS
        if (( SECONDS - started >= MAX_SECS )); then
            log "$name ran past ${MAX_SECS}s; stopping it"
            record timed-out
            exit 1
        fi
        if (( ! ran_a_job )); then
            # "online true": its connection to GitHub, and whether it runs a job.
            state="$(ask "repos/$VM_RUNNER_REPO/actions/runners/$runner_id" --jq '"\(.status) \(.busy)"')"
            if [[ "$online_secs" == null && "$state" == online\ * ]]; then
                online_secs=$((SECONDS - started))
                log "$name connected to GitHub ${online_secs}s after it started"
            fi
            if [[ "$state" == *\ true ]]; then
                ran_a_job=1
                busy_secs=$((SECONDS - started))
                log "$name got a job ${busy_secs}s after it started"
            elif (( SECONDS - started >= IDLE_GRACE_SECS )); then
                log "$name got no job within ${IDLE_GRACE_SECS}s; stopping it (runner: ${state:-no answer from GitHub}, Mac slept ${slept_secs}s)"
                log_queue
                record no-job
                exit 0
            fi
        fi
        # GitHub lists a job under its runner some seconds after the runner turns busy, so
        # keep asking, but not for a whole job: each lookup is a request per active run.
        if (( ran_a_job && job_lookups < MAX_JOB_LOOKUPS )) && [[ -z "$job_id" ]]; then
            job_lookups=$((job_lookups + 1))
            found="$(job_of_runner "$name")" || found=""
            job_id="${found%% *}"
            if [[ -n "$job_id" ]]; then
                log "$name runs ${found#* } (job $job_id)"
            elif (( job_lookups == MAX_JOB_LOOKUPS )); then
                log "$name: GitHub listed no job for it in $job_lookups lookups, so its timings will be missing"
            fi
        fi
        sleep "$POLL_SECS"
    done
    wait "$vm_pid"
    status=$?
    vm_pid=""
    log "$name finished after $((SECONDS - started))s (tart run exit $status): clone ${clone_secs}s, $( [[ "$busy_secs" == null ]] && echo 'no job seen' || echo "start to job ${busy_secs}s")"
    job=""
    if [[ -n "$job_id" ]]; then
        job="$(gh api "repos/$VM_RUNNER_REPO/actions/jobs/$job_id" 2>/dev/null)" || job=""
        jq -e '.id' <<<"$job" >/dev/null 2>&1 || job=""
        [[ -n "$job" ]] && log_job "$job"
    fi
    if (( status == 0 )); then record finished "$job"; else record "tart-exit-$status" "$job"; fi
    exit "$status"
)

FAILURE_BACKOFF_SECS=30

while true; do
    # On demand: no VM, and none of its cores or memory, until a job waits for one.
    until job_waiting; do sleep "$IDLE_POLL_SECS"; done
    if run_one; then
        (( once )) && break
    else
        log "job VM failed: exit $? (the reason is above); trying again in ${FAILURE_BACKOFF_SECS}s"
        (( once )) && exit 1
        # A missing image or an expired gh login fails every time; don't spin on it.
        sleep "$FAILURE_BACKOFF_SECS"
    fi
done
