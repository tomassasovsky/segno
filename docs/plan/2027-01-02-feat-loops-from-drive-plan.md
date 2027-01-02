---
title: "feat: a session too big for the memory plays from the drive"
type: feat
date: 2027-01-02
issue: SEG-381
status: waiting for approval
---

<!-- cspell:words pread fdatasync -->

## A session too big for the memory plays from the drive

## Overview

The console has about 6 GB for loops. A session made on a computer with more
memory can hold up to 22 GB at 48 kHz and 44 GB at 96 kHz. Since #2554, Open
refuses such a session. This plan makes it open and play, with its loops read
from the drive a few seconds ahead.

It was decided on 2026-12-25 that loops do not live on the drive. On 2027-01-02
one exception was approved: a session that cannot fit in memory at all, as long
as it is stable. Every other session stays in memory, as today.

## What the player sees

- **When I open a session that is too big for the memory, it opens and plays.**
  No message, and nothing to choose.
- **When I press Play, Stop, Restart, Reverse or Speed, it reacts as in any
  session.** Undo and Redo change the sound within about a twentieth of a
  second. Should one take longer, what plays goes on until then.
- **When I overdub or record, it works as in any session.** What I saved stays
  as it was until I save again.
- **When such a session is on a USB drive, it is first copied to the console,**
  so opening takes longer, and pulling the USB drive stops nothing.
- **If the drive is ever too slow, that loop goes silent for that moment and
  comes back in time.** It fades, so nothing clicks. The other loops, the live
  sound and the click go on.
- **When a session fits in memory, nothing is different.**

## What was measured

On the console, a WD_BLACK SN770 1 TB, with the limits written down before the
test existed. 192 files were read at once at 96 kHz (8 tracks, 8 inputs, 3
buffers each, 74 MB/s), with a take and a performance being recorded, 1 GB of
memory free and all four cores 75% busy with real-time work. Ten minutes each:

| | Limit | Ordinary | Hard |
|---|---|---|---|
| Longest wait for a quarter second of a loop | 500 ms | 70 ms | 118 ms |
| Longest hold-up of the take's writes | 2,000 ms | 266 ms | 167 ms |
| After a jump, until one track's first pieces are there | none | 9 ms | 32 ms |
| After a jump, until its next 2 seconds are there | none | 40 ms | 110 ms |

The hard run also saved 2 GB at full speed again and again, on a drive filled
until 8 GB were free. The drive reached 63 °C and warns at 84 °C.

The test stood in for the engine. It read past the system's file cache, with
four threads, always what is heard first. The engine has to read the same way.

A second measurement (Part 0) followed, with 8 seconds kept in memory and a
performance being recorded and another saved. At 8 times the speed every loop
is read 8 times as fast: 393 MB/s for 128 buffers. (Recording is refused then,
so the clean takes are not needed.)

| | Limit | Result |
|---|---|---|
| Speed at 8 times, 10 min: longest wait | 250 ms | 110 ms |
| The same, everything restarts, 17 times: latest piece before it is heard | 50 ms | 101 ms |
| Undo of everything, 17 times: until all first pieces are there | 50 ms | 37 ms |

All 192 loops asked at the same moment, and the last was served after 33 ms.
That is the drive's own speed with four readers, about 580 MB/s. It explains the
usual longest wait.

**Not known:**

- Why both ten-minute runs had their longest wait 16 s after the start. It did
  not come back in four short runs.
- Files written long ago, and any other drive.

## How it works

### All of a session's loops, or none

Open already works out whether the loops fit (`_loopsFit`). Where it refuses
today, it opens the session from the drive instead: every loop and every Undo
step of it, not only what is too much. So the memory is then free for what is
recorded, and a loop never changes from one way to the other while it plays.

### One more kind of image

A loop recorded at another rate is already an image that nothing changes
(`le_own_image`), which a thread converts half a second ahead of the play head
(`engine_own_ahead.h`). An image on the drive is the same with its audio in
files. Two threads follow each other:

1. **The drive threads** keep the next 8 seconds of recorded audio of every
   buffer that plays in memory. That takes at most 0.6 GB. It is 8 seconds at
   normal speed and 1 second at 8 times.
2. **The thread that exists** makes the callback's pieces from that. At the
   device's own rate it only copies.

What stays in memory besides:

- The first second of every loop that plays, for a start or a restart.
- The last half second that was played, for Reverse.

**The callback never reads a file and never waits.** It reads what was handed to
it. What is not there is silence, with a fade of 5 ms on each side, and is
counted as `ahead_late`.

**Files are read with `pread`, not mapped.** A failed read is then an error that
ends as silence. A failed read of a mapped file ends the app.

### Presses that land in the middle of a loop

Nothing in the middle of a loop is in memory unless it is about to play. After a
jump there, one track's first pieces took up to 32 ms. So no press may depend on
it:

- **Play on a stopped track** joins the running loop in phase, or starts from its
  top. The top is in memory. A stopped track's loop is also read along at the
  place where Play would join. That is no more reading than was measured, which
  was every track playing.
- **Undo and Redo** need another version of the loop at the same place. The one
  that plays goes on until the first quarter second of the other is there, then
  the two are faded over. So a slow drive makes the change late, never silent.
  Undo of a Clear has nothing to go on with: the loop comes back that much later,
  in time.
- **Reverse** turns into what was just played, which is in memory.
- **Double and Half** make a new loop in memory, and it plays from there first.
- **A restart** starts at the top.

Part 2 goes through every place where the callback sets a play position, and
each falls under one of these.

### What is recorded

A take or an overdub is written in memory, as today. The longest pass a track
can make takes 5.5 GB, so it fits nearly always. Where it does not, it ends by
the rule of SEG-300. When a pass is over and nothing waits on its track, a
thread writes it to a file and the memory is given back.

These files have no name from the moment they are opened, so the system removes
them when the app ends, in whatever way it ends. When the drive is full the
audio stays in memory, and the rule of SEG-300 applies.

### The session's own files

They are opened for reading and kept open. Saving replaces a session's files by
renaming, which leaves the open ones intact. Part 1 checks that every write to a
session does so, and deleting too.

### What reads a whole loop

Save, Bounce, Transpose, the effect prints, the waveform, the stems of a
performance and the export read through `le_slot_read`, `le_own_read` or a hold,
in blocks and off the callback. These read from the file. What Bounce and
Transpose make is a new loop, and goes to the drive like a take.

## Situations

| Situation | What happens |
|---|---|
| A track is cleared or the session closed during a read | The read holds a reference to the image; its result is dropped |
| Another session is opened | As today. Each one is asked anew whether it fits |
| The drive gives an error | That piece is silent and is asked for again until the loop has passed it |
| The drive fails altogether | The loops go silent. The live sound and what is still in memory play on |
| The drive is almost full | Measured. Only a full one matters: recordings stay in memory |
| A session on USB has no room on the console | Not opened, with the message that exists for a full drive |
| The device's rate or buffer changes | As for any session at another rate |
| The power goes | As today: what was not saved is lost |
| A computer with more memory | Opens in memory. Without a limit on memory (macOS, Windows), nothing is ever played from the drive |

## Parts

Each is a PR that leaves `master` working. Until Part 5 no session uses any of
it.

0. **Measure the rest on the console.** Done, see "What was measured". The limits
   were fixed before the test was written.
1. **An image on the drive, outside the callback.** Everything that reads a loop
   in blocks gives the same samples as from memory.
2. **It plays.** Start, Stop, Restart, Reverse, Speed, a changed tempo and the
   pitch grains. A late piece is silent and faded. Then, in a PR of its own, the
   presses that land in the middle of a loop, with Undo and Redo.
3. **Takes and overdubs** move to the drive when they are over.
4. **What makes a new loop:** Bounce, Transpose and length edits.
5. **Open chooses the drive** when the loops do not fit, and copies from USB
   first.
6. **The console check**, before Part 5 merges.

## How it is proven

- **The same sound.** Every fixture of the engine's own-rate tests is rendered
  from memory and from the drive, at the same rate and at another one, and
  compared sample by sample.
- **A late piece on purpose.** A test holds a read back: only that loop is
  silent, without a step in the signal, and it comes back at the right frame.
  The same for an Undo: the loop before it plays on without a gap.
- **A session that fits is unchanged.** No engine test changes its expected
  result. A recorded run of sessions that fit gives the same samples before and
  after each part. On the console, one that fits has no drive thread, and its
  callback times are compared with the build before.
- **Races.** Clear, Undo, Redo and Open during a read, under the thread and
  address checkers.
- **On the console, before Part 5 merges:** a session of 22 GB at 96 kHz plays
  for two hours with overdubs, Undo, Reverse, Speed at every step, a performance
  recording and a save. Zero dropouts and zero late pieces. The longest time
  from an Undo to its sound is logged. Then again with the drive almost full.

Two failures end the plan: the check on the console fails, or a part cannot keep
sessions that fit unchanged.

## Limits that remain

- The console's drive needs room for what is recorded: at 96 kHz 1.4 GB for an
  hour of one input, 4.1 GB with effects. It also needs room for the copy of a
  session on USB.
- Effects on such a session get no more processor time than today. Loops longer
  than the Longest loop setting stay with SEG-380.
- Only this drive is measured. Another model needs the same test.

## Rejected

- **Only what does not fit on the drive.** It saves reading, but two kinds of
  loops side by side double the cases to test.
- **Mapped files.** Simpler to build, but an error of the drive would end the
  app.
- **Copying every session first.** It needs as much free space as the session
  has, up to 44 GB. Only USB needs it.
- **A swap partition.** The system would choose what goes to the drive, and the
  callback would wait for it.
- **Keeping the next Undo step in memory too.** It doubles the reading, to save
  a few hundredths of a second.
