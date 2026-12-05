> **Done 2026-12-03** (PR fix/vm-runner-sleep-assertion): `host-loop.sh` runs `tart run` under
> `caffeinate -is`, so the assertions last exactly as long as the job VM and the idle loop
> holds none. Deviation from step 2: no AC-power check, because caffeinate itself honors `-s`
> only on AC power. `test.sh` stubs `caffeinate` for both cases; `docs/vm-runner.md` has the
> battery note. Not yet seen on the real runner: a job surviving a period where the Mac would
> have slept.

# CI jobs die when the Mac sleeps under the VM runner

Seen on PR #26 (2026-11-11), PR #28 (2026-11-14, all four macOS workflows) and again on
PR #28's Source install job (2026-11-15): "The self-hosted runner lost communication with
the server", with no failed test step. On 2026-11-14 the power log shows the Mac going to
sleep again and again while jobs ran, and it was on battery.

`scripts/ci/vm-runner/host-loop.sh` holds no sleep assertion, so nothing keeps the Mac awake
while a job VM runs.

## To do

1. Failing test first in `scripts/ci/vm-runner/test.sh` (stub `caffeinate`): a job VM runs
   under a sleep assertion, and the idle loop holds none.
2. Wrap `tart run` in `caffeinate -i` (and `-s` on AC power) for the life of the VM only, so
   an idle runner still lets the Mac sleep.
3. Note in `docs/vm-runner.md` that a job on battery can still be cut short by low power.
