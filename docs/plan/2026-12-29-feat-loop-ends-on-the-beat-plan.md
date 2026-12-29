---
title: "feat: with a tempo set, a loop ends on the nearest beat"
type: feat
date: 2026-12-29
issue: SEG-321
status: approved 2026-12-29
---

# With a tempo set, a loop ends on the nearest beat

## Context

With a tempo set, a loop keeps the exact length it was pressed at. The click
divides that length into whole beats (SEG-318), so when the closing press is
early or late, the click and the notes drift apart during the loop and come
back together at its start.

Measured at 120 BPM in Multi, the largest distance between a click and a note
played on the beat:

| Closing press | 4 beats | 8 beats | 12 beats |
|---|---|---|---|
| on the beat | 1 ms | 1 ms | 1 ms |
| 20 ms off | 15 ms | 18 ms | 18 ms |
| 50 ms off | 38 ms | 44 ms | 46 ms |
| 100 ms off | 75 ms | 88 ms | 92 ms |

Only the length causes this. A loop that lasts a whole number of beats stays on
the click wherever the recording began. The owner chose on 2026-12-29: the loop
ends on the nearest beat.

SEG-226 already trims a first take to the beat, but only when no tempo is set,
because it finds the beat by listening. Here the tempo gives the beat.

## What the player gets

- **Late press.** The loop ends on the beat just passed and plays on in time.
  The start of the loop is heard where it would have been, not from its top.
- **Early press.** Recording goes on to the next beat, then the loop closes. A
  Stop meanwhile ends it there stopped; another Record does nothing.
- **Which beat.** The nearest one, however far off the press was, so never more
  than half a beat. Exactly half way goes to the later beat. A loop is at least
  one beat long.
- **Undo** gives back the loop at the length it was pressed, and keeps the
  tempo. Redo trims it again.
- **Record on another track** closes the first take at once, since one track
  records at a time. If its beat is still ahead, the rest of the loop is
  silent, and the loop plays on in time.
- There is no setting and no message. With a tempo set, this is how a loop
  closes.

## When it applies

Every take that sets a loop's length, in all five modes. In Free and Song that
is every track's first take.

It does not apply when:

- no tempo is set (SEG-226 covers that);
- "Bars and tempo" sync is off, so loops have no beat;
- the track has a set length, which already ends on a bar;
- an external clock runs, which already ends takes on its bar;
- the nearest beat does not fit in the loop memory. The loop then keeps the
  press.

Later takes in Multi, Sync and Band already take their length from the first
loop, so they do not change.

## Decided with the approval

**Free does this too.** The click follows the loop in Free as well, and the same
drift was measured there. Tracks still have their own lengths; each lasts whole
beats.

## How it is built

The closing code from SEG-226 already does the hard part: it cuts a late press,
records an early one up to its line, joins the ends, and gives Undo the pressed
length.

1. **`le_take_snap_len`** (`engine_process.c`) gets a second way to find the
   line. With a tempo set, and none of the exceptions above, the line is
   `le_grid_beats_for_loop` beats of the tempo, rounded to a frame. This path
   does not depend on `a_take_snap`, the setting for SEG-226.
2. **`finalize_master`** sets the place to play on from after a late press for
   the shared loop only. In Free and Song it must set the track's own clock too,
   and the position written to the performance log.
3. **A loop of one beat.** The code assumes at least two beats and a press at
   most a third of a beat late. It must hold for one beat and half a beat.
4. **Undo keeps the tempo.** The entry that Undo restores moves the tempo
   only when it was derived. Add a test for a set and a tapped tempo.

### Order with SEG-226

[PR 2173](https://github.com/tomassasovsky/segno/pull/2173) changes the same
function and has conflicts with master. Whichever lands second is rebased. This
work does not wait for it. If it lands first, its notice "Loop trimmed to the
beat" must show only for takes with no tempo set.

## Tests

- Close 1, 2, 4, 7 and 12 beats at 0, 20, 100 and 240 ms early and late, in five
  modes. The length is whole beats, and no click is more than 2 ms from its
  note.
- After a late press, the sound goes on without a jump: compared sample by
  sample with a loop closed exactly on the beat.
- After an early press, the frames up to the line are in the loop, and a second
  Record while it waits does nothing.
- Undo returns the pressed length and its audio; Redo returns the trimmed one.
  The tempo is the same throughout.
- Every exception above keeps the pressed length.
- The random sessions of SEG-320 gain one rule: with a tempo set, a new loop is
  a whole number of beats.
- A rendered performance matches what was heard.

On the console: record against the click with early and late presses, in Multi
and Free.

## Acceptance

With a tempo set, closing a loop up to half a beat early or late gives a loop
that stays on the click for as long as it plays, in all five modes, and Undo gives the pressed length back.
