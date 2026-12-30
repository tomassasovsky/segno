---
name: finish-task
description: Finish a piece of Segno work - prove it against the task card, review it for bugs and Very Good standards, merge it safely, and send one closing message. Use when a change is complete and before calling anything done, ready, fixed or merged.
---

# Finish a task

Do the steps in order. Say what you could not check; never call it checked.

## 1. Prove it

- **Each example on the task card** has a test, or a note of who checks it on
  the console.
- **A bug fix** has a test that fails without the fix. Take the fix out, see
  the test fail, and put it back.
- **Anything that waits, retries or saves** has a test in which something
  changes during the wait, one for "busy, ask again", and one that shows a
  counter or state is reset after success.
- **A changed screen** is rendered in every state it can show: empty, full,
  longest text, disabled, failed. Look at each picture beside the approved
  drawing, and fix what differs before the owner sees it.
- **Tests check the result.** No `any()` where the value is the behaviour, no
  check that only names a type. Coverage is not proof.

Then run the checks in `AGENTS.md`, "Verify loop".

## 2. Break it on purpose

For a change to the audio engine, saving, storage, recording or the pedals:

Start a separate agent in its own worktree. Give it the task card and the diff
without the tests. It picks 3 to 5 small edits that would cause a fault a user
could notice, applies them one at a time, and runs the tests for that code. It
puts everything back and changes nothing else.

For each edit the tests miss, add a test, or write in the PR why it cannot
matter.

## 3. Open the PR

Fill in the template. Name what the owner will notice, how it was proven, and
what is left to try on the console. A UI PR carries the screenshots.

## 4. Review

Run these once, when the work is complete:

- `/code-review`, for bugs.
- When Dart changed, the `vgv-wingspan:codebase-review:vgv-review-agent`, for
  architecture, state management, tests and simplicity. Point it at
  `.claude/rules/very-good-standards.md`.

Fix every bug, and every Critical or Important finding on lines this change
adds. The rest goes under "Follow-ups" in the PR. Then run what found something
a second time, on the new commits. Two rounds is the most; report what remains.

## 5. Merge

1. Merge a fresh `origin/master` into the branch, and wait for CI.
2. Read `git diff --stat origin/master...HEAD`. Every file must belong to this
   task. Look at each removed line you did not mean to remove, and find who
   added it with `git log -S'<line>' origin/master`. If another PR added it,
   put it back. A merge once undid three finished changes this way.
   `python3 tool/check_merge_undo.py` names the merges a branch undoes. CI runs
   it as `merge-undo`. If you mean to undo one, the PR body says `Undoes #N`.
3. Follow "Who merges" in `docs/TRACKING.md`. Merge one PR at a time.
4. Update the issue: Done, or Needs me with what to try on the console.
5. Leave the worktree in place. Archiving the session cleans it up.

## 6. Close

Send one message, in plain words:

- **Merged:** yes or no, and the PR.
- **On the console:** yes, or in the next build.
- **Left:** what is not done or not checked.
- **You:** the one thing the owner needs to do, or nothing.
