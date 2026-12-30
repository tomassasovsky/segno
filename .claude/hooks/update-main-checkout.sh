#!/bin/bash
# SessionStart hook: fast-forward the main checkout to origin/master.
#
# Every worktree session takes its hooks and settings from the main checkout,
# not from its own worktree. In December 2026 the main checkout sat 643 commits
# behind on an old branch, and every session was given a branch rule that
# master had already replaced.
#
# It only ever fast-forwards `master`. Git refuses when that would overwrite an
# uncommitted file, and nothing is stashed, reset or switched. When it cannot
# update, it says so, and the session sees that line.
set -uo pipefail

MAIN=$(git worktree list --porcelain 2>/dev/null | sed -n '1s/^worktree //p')
[ -n "$MAIN" ] || exit 0

stuck() {
  echo "[main checkout] $MAIN was not updated to master: $1 Sessions take their hooks and settings from it, so tell the owner. Do not stash, reset or switch it yourself."
  exit 0
}

BRANCH=$(git -C "$MAIN" symbolic-ref --quiet --short HEAD)
[ "$BRANCH" = master ] || stuck "it is on ${BRANCH:-no branch}."

# Offline is not worth a message: the next session tries again. The gh helper
# keeps the fetch off the macOS keychain helper, which can hang here, and the
# low-speed limit ends a stalled transfer.
GIT_TERMINAL_PROMPT=0 git -C "$MAIN" \
  -c credential.helper= -c credential.helper='!gh auth git-credential' \
  -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=10 \
  fetch --quiet origin master 2>/dev/null || exit 0

git -C "$MAIN" merge-base --is-ancestor origin/master HEAD && exit 0
git -C "$MAIN" merge --quiet --ff-only origin/master >/dev/null 2>&1 && exit 0

# Two sessions can start together: the other one may have just updated it, or
# be updating it now. A lock older than a minute was left by a git that died.
git -C "$MAIN" merge-base --is-ancestor origin/master HEAD && exit 0
LOCK=$(git -C "$MAIN" rev-parse --path-format=absolute --git-path index.lock)
if [ -e "$LOCK" ]; then
  [ -n "$(find "$LOCK" -mmin +1 2>/dev/null)" ] || exit 0
  stuck "a git process left $LOCK behind."
fi
stuck "git refused the fast-forward (uncommitted files in the way, or commits that are not on master)."
