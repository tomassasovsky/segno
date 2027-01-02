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
  session.** Undo and Redo change the sound within a twentieth of a second.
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

**Not measured yet:**

- **Speed.** At 8 times the speed every loop is read 8 times as fast: 393 MB/s
  for 128 buffers. (Recording is refused then, so the clean takes are not
  needed.) Part 0 measures this.
- What the longest waits are, all at one moment 16 s into both runs.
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

### Undo and Redo

The step's audio is on the drive and is needed in the middle of the loop. The
loop that plays goes on until the first quarter second of the step is there,
then the two are faded over. One track's was there within 32 ms in the hard run.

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

0. **Measure the rest on the console.** The limits were fixed before the test
   was written. At 8 times the speed the longest wait may be 250 ms, a quarter
   of what is in memory. When everything restarts at that speed, every piece is
   there 50 ms before it is heard. At normal speed, the first pieces of all 192
   buffers after an Undo of everything at once may take 50 ms. Over one of the
   first two, nothing is built until there is another answer for Speed. Over the
   third, the next Undo step has to stay in memory.
1. **An image on the drive, outside the callback.** Everything that reads a loop
   in blocks gives the same samples as from memory.
2. **It plays.** Start, Stop, Restart, Reverse, Speed, a changed tempo, the
   pitch grains, Undo and Redo. A late piece is silent and faded.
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
- **A session that fits is unchanged.** No engine test changes its expected
  result. A recorded run of sessions that fit gives the same samples before and
  after each part. On the console, one that fits has no drive thread, and its
  callback times are compared with the build before.
- **Races.** Clear, Undo, Redo and Open during a read, under the thread and
  address checkers.
- **On the console, before Part 5 merges:** a session of 22 GB at 96 kHz plays
  for two hours with overdubs, Undo, Reverse, Speed at every step, a performance
  recording and a save. Zero dropouts and zero late pieces. Then again with the
  drive almost full.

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
  a few hundredths of a second. It comes back if Part 0 shows that an Undo of
  everything takes longer.
