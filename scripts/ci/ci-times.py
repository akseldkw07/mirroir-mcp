#!/usr/bin/env python3
# ABOUTME: Shows where CI time goes: how long each job waited and ran, its longest steps, and totals per machine.
# ABOUTME: Usage: ci-times.py [--repo OWNER/REPO] [--pr N | --commit SHA | RUN_ID...] (default: main's latest commit)

import argparse
import json
import subprocess
import sys
from collections import defaultdict
from datetime import datetime, timezone


def gh(path: str) -> dict:
    done = subprocess.run(["gh", "api", path], capture_output=True, text=True)
    if done.returncode != 0:
        sys.exit(
            f"gh api {path} failed (exit {done.returncode}):\n{done.stderr}{done.stdout}"
        )
    return json.loads(done.stdout)


def minutes(start: str | None, end: str | None) -> float:
    if not start:
        return 0
    at = [
        (
            datetime.fromisoformat(t.replace("Z", "+00:00"))
            if t
            else datetime.now(timezone.utc)
        )
        for t in (start, end)
    ]
    return max(0, (at[1] - at[0]).total_seconds() / 60)


def is_copy(job: dict) -> bool:
    """Whether a rerun listed this finished job again: a copy is created after its start."""
    return job["status"] == "completed" and job["started_at"] < job["created_at"]


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--repo", default="akseldkw07/mirroir-mcp")
    parser.add_argument("--pr", type=int)
    parser.add_argument("--commit")
    parser.add_argument(
        "--steps", type=int, default=4, help="longest steps to show per job"
    )
    parser.add_argument("runs", nargs="*")
    args = parser.parse_args()
    base = f"repos/{args.repo}"

    runs = args.runs
    if not runs:
        sha = args.commit or (
            gh(f"{base}/pulls/{args.pr}")["head"]["sha"]
            if args.pr
            else gh(f"{base}/commits/main")["sha"]
        )
        runs = [
            r["id"]
            for r in gh(f"{base}/actions/runs?head_sha={sha}&per_page=100")[
                "workflow_runs"
            ]
        ]
        print(f"Commit {sha[:8]}: {len(runs)} runs")

    totals: dict[str, list[float]] = defaultdict(lambda: [0, 0, 0])
    jobs = [
        j
        for run in runs
        for j in gh(f"{base}/actions/runs/{run}/jobs?per_page=100&filter=all")["jobs"]
        if j["conclusion"] != "skipped" and not is_copy(j)
    ]
    for job in sorted(jobs, key=lambda j: j["started_at"] or ""):
        machine = ",".join(job["labels"]) or "?"
        # GitHub gives a job no runner name until it has a machine, also when it gives up on one.
        queued = job["status"] == "queued" or not job["runner_name"]
        wait = minutes(
            job["created_at"], job["completed_at"] if queued else job["started_at"]
        )
        ran = 0 if queued else minutes(job["started_at"], job["completed_at"])
        for i, n in enumerate((1, wait, ran)):
            totals[machine][i] += n
        print(
            f"{job['conclusion'] or job['status']:<11} waited {wait:6.1f} min, ran {ran:5.1f} min  [{machine}] {job['workflow_name']} / {job['name']}"
        )
        steps = sorted(
            (
                (minutes(s["started_at"], s["completed_at"]), s["name"])
                for s in job["steps"]
                if s["completed_at"]
            ),
            reverse=True,
        )
        for taken, name in steps[: args.steps]:
            if taken >= 0.25:
                print(f"{'':>14}{taken:5.1f} min  {name}")
        for step in job["steps"]:
            if step["conclusion"] == "failure":
                print(f"{'':>14}FAILED: {step['name']}  {job['html_url']}")
    print("\nBy machine (jobs, minutes waited, minutes run):")
    for machine, (count, wait, ran) in sorted(totals.items(), key=lambda t: -t[1][2]):
        print(f"  {machine:<16} {count:3.0f} {wait:8.0f} {ran:7.0f}")


if __name__ == "__main__":
    main()
