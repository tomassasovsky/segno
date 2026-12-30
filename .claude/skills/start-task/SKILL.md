---
name: start-task
description: Start a piece of Segno work - find or open its Jira issue, write the task card with examples the owner approves, decide every situation, and set up the branch. Use before planning, designing or editing anything larger than a one-line fix, and whenever the owner describes something they want built, changed or fixed.
---

# Start a task

The result is one Jira issue that a new session could build from without
asking anything. Jira calls and labels are in `docs/TRACKING.md`.

## 1. Find the issue

```
JQL: project = SEG AND statusCategory != Done ORDER BY Rank
JQL: project = SEG AND text ~ "<keywords>"
gh pr list --state all --search "<keywords>"
gh issue list --state open
```

- An open issue covers it: work under it. If an open PR already names the
  issue, continue that PR or ask the owner; do not start a second one.
- An open issue covers part of it: open an issue for the rest and link them.
- A Done issue covers it and it broke again or was never finished: reopen it,
  or open one that links it.
- Nothing covers it: open one.

Check what is already in progress and waiting for the owner. Above the limits
in `AGENTS.md`, say so and suggest what to finish first. The owner decides.

## 2. Check the code

Confirm what exists before asking about it. For a bug, reproduce it first. If
you cannot, say what you tried and ask for the one missing detail: the mode,
the last presses, or what they expected.

## 3. Write the task card

Put it at the top of the issue's description. Jira replaces the whole
description on an edit, so read what is there first and send it back below the
card:

```
**Purpose:** one sentence, in the owner's words.
**Examples:** 3 to 7 lines, "When I ..., ... happens."
**Must not change:** what stays as it is.
**Checked by:** what the agent proves, and what the owner tries on the console.
```

Write the examples as something the owner can see, hear or do. A bug's card
needs one example: the broken case, with what should happen.

## 4. Decide every situation

Go through the ones the change can meet, and write each decision on the issue:

- **Loop:** empty, recording, overdubbing, playing, stopped, each loop mode.
- **Presses:** two together, very fast, held, during a count-in, from a pedal,
  the screen and MIDI.
- **History:** Undo, Redo and Clear before, during and after it.
- **Waits:** the session changes, closes or is replaced during a wait; the
  answer is "busy, ask again"; a retry succeeds after failures.
- **Outside:** a drive or device is pulled, the disk is full, the power goes,
  the console restarts.
- **Session:** saved and opened again, or opened from an older version.
- **Limits:** the longest, the most, none at all.

Prefer a design in which a bad case cannot happen over a message about it.

Ask the owner only about a decision they would notice while playing. One
question at a time, in plain words, with your recommendation first.

## 5. Get the yes

- Read the examples to the owner and wait for their yes. Skip this when their
  own message already states the behaviour completely, or when nothing they
  would notice changes.
- A new or changed screen: draw it in an artifact and get a yes on that before
  building.
- More than one PR of work: write the plan with `vgv-wingspan:plan` into
  `docs/plan/`, in agent mode, using the approved examples as its success
  criteria. Split it so that each part is one behaviour or one screen and
  leaves `master` working. What it leaves for a human goes to the owner only if
  step 4 says so.

## 6. Set up

Move the issue to In Progress, set its labels, create the worktree and branch
from a fresh `origin/master`, and comment the branch name on the issue.
