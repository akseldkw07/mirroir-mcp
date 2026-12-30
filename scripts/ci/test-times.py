#!/usr/bin/env python3
# ABOUTME: Reads XCTest output and reports what failed, with each error as XCTest gave it, and which tests took longest.
# ABOUTME: Usage: test-times.py [--top N] [--by-class] LOG...; also writes to GITHUB_STEP_SUMMARY when it is set.

import argparse
import os
import re
from collections import defaultdict

CASE = re.compile(
    r"Test Case '-\[(\S+) (\S+)\]' (started|passed|failed|skipped)(?: \(([\d.]+) seconds\))?"
)
ERROR = re.compile(r"^(?:\S+Z )?(.*?: error: -\[(\S+) (\S+)\] : .*)$")
# Errors that belong to no test: the compiler's, SwiftPM's and a crash.
LOOSE = re.compile(
    r"(?:^|\s)(?:fatal )?error: |Fatal error|crashed with signal|exited with unexpected signal",
    re.IGNORECASE,
)


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--top", type=int, default=15)
    parser.add_argument("--by-class", action="store_true")
    parser.add_argument("logs", nargs="+")
    args = parser.parse_args()

    seconds: dict[tuple[str, str], float] = {}
    outcome: dict[tuple[str, str], str] = {}
    errors: dict[tuple[str, str], list[str]] = defaultdict(list)
    loose: list[str] = []
    for path in args.logs:
        with open(path, errors="replace") as log:
            for line in log:
                line = line.rstrip()
                if case := CASE.search(line):
                    test = (case[1], case[2])
                    outcome[test] = case[3]
                    if case[4]:
                        seconds[test] = float(case[4])
                elif error := ERROR.match(line):
                    errors[(error[2], error[3])].append(error[1])
                elif LOOSE.search(line) and line not in loose:
                    loose.append(line)

    failed = [t for t, o in outcome.items() if o == "failed"]
    unfinished = [t for t, o in outcome.items() if o == "started"]
    out = [
        f"Tests: {len(outcome)} run, {len(failed)} failed, {len(unfinished)} never finished, {sum(seconds.values()):.0f} s in tests"
    ]
    for title, tests in (
        ("Failed", failed),
        ("Never finished (crashed, or stopped at a time limit)", unfinished),
    ):
        if tests:
            out.append(f"{title}:")
        for test in tests:
            out.append(
                f"  {test[0]}/{test[1]}"
                + (f" after {seconds[test]:.1f} s" if test in seconds else "")
            )
            out += [f"      {e}" for e in errors[test]]
    # A test can print "error:" on purpose, so these matter only when something went wrong.
    if loose and (failed or unfinished or not outcome):
        out.append("Other errors in the output:")
        out += [f"  {e}" for e in loose[:20]]
        if len(loose) > 20:
            out.append(f"  ... and {len(loose) - 20} more")

    times: dict[str, float] = defaultdict(float)
    for test, taken in seconds.items():
        times[test[0] if args.by_class else "/".join(test)] += taken
    if times:
        out.append(f"Slowest {'classes' if args.by_class else 'tests'}:")
        out += [
            f"  {taken:7.1f} s  {name}"
            for name, taken in sorted(times.items(), key=lambda t: -t[1])[: args.top]
        ]

    print("\n".join(out), flush=True)
    if summary := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(summary, "a") as f:
            f.write("```\n" + "\n".join(out) + "\n```\n")


if __name__ == "__main__":
    main()
