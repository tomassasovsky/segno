#!/usr/bin/env python3
"""Fails when a change puts a file back to what it was before a merged change.

PR #2349 took master into its branch and lost three merged pull requests on
the way (#2373 brought them back). Nothing in it said so, and CI was green,
because the tests of those changes went with them.

For every file the change touches, this looks through the last merges on
master for one that moved the file away from the exact content the change now
gives it. Each merge since then is undone in that file. A file edited on top
of the older content is not seen. A deleted file is only named beside files
that went back, since removing a recent file is ordinary work.

A change that means to do this says so in the pull request's description, on a
line of its own: `Undoes #2344, #2345`. GitHub's own `Reverts owner/repo#2344`
counts too. A commit that has no pull request is named by its hash.

    python3 tool/check_merge_undo.py              # this branch against master
    python3 tool/check_merge_undo.py --base HEAD^1  # CI, on the merge commit

The description comes from the environment variable PR_BODY.
"""

import argparse
import collections
import os
import re
import subprocess
import sys

GONE = "0" * 40
WINDOW = 400


def git(*args):
    return subprocess.run(
        ["git", *args], check=True, stdout=subprocess.PIPE, text=True,
        errors="replace",
    ).stdout


def raw_changes(text):
    """Yields (commit line, old blob, new blob, path) from `--raw -z` output."""
    commit = None
    fields = iter(text.split("\0"))
    for field in fields:
        field = field.lstrip("\n")
        if field.startswith("@"):
            commit, _, field = field[1:].partition("\n")
            field = field.lstrip("\n")
        if field.startswith(":"):
            _, _, old, new, _ = field.split()
            path = next(fields)
            if old != new:  # equal when only the file's mode changed
                yield commit, old, new, path


def find_undone(base, head, window=WINDOW):
    """Maps each undone merge ("<sha> <subject>") to the files it loses."""
    options = ["--raw", "-z", "--no-abbrev", "--no-renames"]
    history = collections.defaultdict(list)  # path: newest first
    log = git("log", "--first-parent", "-m", f"-n{window}", *options,
              "--format=@%h %s", base)
    for commit, old, new, path in raw_changes(log):
        history[path].append((commit, old))

    back = collections.defaultdict(list)
    deleted = collections.defaultdict(list)
    for _, _, now, path in raw_changes(git("diff", *options, base, head)):
        for index, (_, old) in enumerate(history[path]):
            if old == now:
                target = deleted if now == GONE else back
                for commit, _ in history[path][: index + 1]:
                    target[commit].append(path)
                break
    return {
        commit: sorted(paths + deleted[commit]) for commit, paths in back.items()
    }


def stated(body):
    """The pull request numbers and hashes the description says it undoes."""
    lines = re.findall(r"^\W*(?:undoes|reverts)\b(.*)$", body or "", re.I | re.M)
    numbers = {n for line in lines for n in re.findall(r"#(\d+)", line)}
    hashes = {h for line in lines for h in re.findall(r"\b[0-9a-f]{7,40}\b", line)}
    return numbers, hashes


def main():
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--base", help="default: where HEAD left origin/master")
    parser.add_argument("--head", default="HEAD")
    args = parser.parse_args()
    base = args.base or git("merge-base", "origin/master", args.head).strip()

    numbers, hashes = stated(os.environ.get("PR_BODY"))
    undone = {}
    for commit, paths in find_undone(base, args.head).items():
        number = re.search(r"\(#(\d+)\)$", commit)
        if number and number.group(1) in numbers:
            continue
        if not commit.startswith(tuple(hashes)):
            undone[commit] = paths
    if not undone:
        print("No merged change is undone.")
        return 0

    print("This change puts files back to what they were before:\n")
    for commit, paths in undone.items():
        sha, _, subject = commit.partition(" ")
        print(f"  {sha[:9]} {subject}")
        for path in paths[:5]:
            print(f"      {path}")
        if len(paths) > 5:
            print(f"      and {len(paths) - 5} more")
    print(
        "\nIf that is a mistake, bring those changes back. If it is meant, say so"
        "\nin the pull request's description: Undoes #<number>, #<number>"
        "\nA commit without a number is named by its hash."
    )
    return 1


if __name__ == "__main__":
    sys.exit(main())
