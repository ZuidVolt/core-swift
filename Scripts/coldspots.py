#!/usr/bin/env python3
"""coldspots.py — find the stalest source files by git history.

Ranks tracked files by a combination of age (birth commit date) and
neglect (time since last touch + recent line churn), so the next
"go deep" target picks itself: old code nobody has re-read or
stress-tested lately.

Read-only: only runs `git log` plumbing. No files are modified.

Usage:
    python3 Scripts/coldspots.py [--since 6mo] [--top 20] [--path Sources]
"""

import argparse
import subprocess
import sys
from datetime import date


def git(*args: str) -> str:
    r = subprocess.run(
        ["git", "log", "--no-renames", *args],
        capture_output=True,
        text=True,
        check=False,
    )
    return r.stdout


def tracked_files(path: str) -> list[str]:
    r = subprocess.run(
        ["git", "ls-files", "-z", "--", path],
        capture_output=True,
        text=True,
        check=True,
    )
    return [f for f in r.stdout.split("\0") if f]


def birth_and_touches(f: str) -> tuple[str, str, int]:
    """(birth_date, last_date, total_commits) via one log pass."""
    out = (
        subprocess.run(
            ["git", "log", "--follow", "--format=%ci", "--", f],
            capture_output=True,
            text=True,
            check=False,
        )
        .stdout.strip()
        .split("\n")
    )
    out = [line for line in out if line]
    if not out:
        return ("?", "?", 0)
    return (out[-1][:10], out[0][:10], len(out))


def churn_since(f: str, since: str) -> tuple[int, int]:
    """(added, deleted) line counts since <since> (default branch history)."""
    out = subprocess.run(
        ["git", "log", f"--since={since}", "--numstat", "--format=", "--", f],
        capture_output=True,
        text=True,
        check=False,
    ).stdout
    added = deleted = 0
    for line in out.split("\n"):
        parts = line.split()
        if len(parts) >= 2 and parts[0].isdigit() and parts[1].isdigit():
            added += int(parts[0])
            deleted += int(parts[1])
    return (added, deleted)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--since", default="6 months ago")
    ap.add_argument("--top", type=int, default=20)
    ap.add_argument("--path", default="Sources")
    args = ap.parse_args()

    today = date.today()
    rows = []
    files = tracked_files(args.path)
    for i, f in enumerate(files):
        if i % 40 == 0:
            print(f"scanning {i}/{len(files)}...", file=sys.stderr)
        birth, last, commits = birth_and_touches(f)
        try:
            age = (today - date.fromisoformat(birth)).days
            stale = (today - date.fromisoformat(last)).days
        except ValueError:
            continue
        added, deleted = churn_since(f, args.since)
        rows.append(
            {
                "file": f,
                "birth": birth,
                "last": last,
                "age": age,
                "stale": stale,
                "churn": added + deleted,
                "commits": commits,
            }
        )

    # Oldest birth first, then longest untouched, then lowest churn.
    rows.sort(key=lambda r: (r["birth"], r["last"], r["churn"]))

    print(
        f"\n{'file':58} {'born':10} {'touched':10} {'commits':>7}  churn({args.since})"
    )
    for r in rows[: args.top]:
        print(
            f"{r['file'][:58]:58} {r['birth']} {r['last']} {r['commits']:>7}  {r['churn']:>6}"
        )
    print(f"\n{len(rows)} files scanned under {args.path}/")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
