---
title: "feat: open a session recorded at another sample rate"
type: feat
date: 2026-12-25
issue: SEG-288
---

## Open a session recorded at another sample rate

## Overview

A session with audio saved at one sample rate is refused on a device running at
another (`SessionSampleRateMismatch`). This plan makes it open.

The session is not converted when it opens. The engine keeps every recording
exactly as it was recorded and converts it while it plays. The audio always runs
at the device's rate, and new takes and overdubs are recorded at it.

What follows from that:

- **It fits in memory.** The loops take what they took when the session was
  saved, whatever the device's rate. A session made on the console fits on the
  console.
- **There is nothing to answer or read, and no added wait.** No conversion runs
  first, so there is no progress, question or notice.
- **The recordings never change.** The files on the drive are not rewritten.
  Opened again at its first rate, the session plays its original samples.

The buffer size needs no work. A session does not store it and Open does not
check it.

A prototype of the engine part works on a Mac ("The trial"). Nothing is built in
the app, and nothing has run on the console yet.

### Rejected

Converting the session while it opens. From 44.1 to 96 kHz the audio grows 2.2
times, so a large session may not fit. The owner rejected every way around that
on 2026-12-25: a message, running the device at the session's rate, a lower rate
for what does not fit, and keeping loops or Undo layers on the drive.

## What the player sees

Open works the same for every session. The loops play at the same pitch and
tempo. Recording, overdubbing, Undo, Redo, Peel, Reverse, Speed, Transpose, the
length edits, Bounce and Save work as they do now.

The text that refuses a session at another rate goes, in both languages.

## How it works

### A loop keeps its rate

Each image of a track (the live take, every Undo and Redo layer, and what each
was heard as) carries the rate it was recorded at and its own number of frames.
The song clock, the lengths and the playheads stay in the device's frames, so
nothing else in the engine has to know.

An image of `N` frames that stands for a loop of `L` device frames is read at
position `p * N / L`. Using the two lengths, not the two rates, closes the loop
exactly. The pitch is off by the rounding of `L`, at most half a frame a loop.

### The read

- A windowed sinc filter, the one `le_resample_offline` uses, 32 frames to each
  side. It is wider when the device's rate is the lower one, to remove what lies
  above its band.
- The loop is a circle to the filter: the frame before the first is the last.
- One table per recorded rate, made on the control thread when a session opens.
- The coefficients are worked out once per track and frame, and used for all its
  inputs.
- An image at the device's rate, of the loop's length, is read by today's code.
  A session at the device's rate plays exactly as it does now.

### Overdub, Undo and Redo

An image at another rate is never written. When a pass starts on one:

1. The pass's new buffer, at the device's rate, becomes the live image at once.
   The original becomes the pass's Undo image. It is complete from the start.
2. The new buffer is filled from the original in pieces of 32 frames. A write
   fills its own piece first. The rest is filled a little in every block.
3. A read of a piece that is not filled yet takes it from the original, through
   the filter.

Nothing waits for the fill, so Record and Undo answer as fast as today. A pass
fills what it writes, so the fill is done within one lap. A pass that wrote
nothing puts the original back.

The control thread allocates and clears the list of filled pieces together with
the pass's buffer. The fill stays inside the part of the buffer that
`engine_prefault.h` has made ready.

### Everything else that reads a loop

One function, `le_slot_read`, returns any range of an image at the device's
rate, whatever its own rate. Everything outside the mixer uses it:

| Where | What |
|---|---|
| `engine_commands.c` | layer staging, length edits, the take kept at a punch-in, Bounce |
| `engine_cache.c` | the copy a print is made from, the assembly of a whole track |
| `engine_render.c`, `perf_render.c` | the renders |
| `engine_heard.c`, `engine_heard_tail.c` | a heard image made from a take, its tail |
| `engine_process.c` | the crossfades between a loop and its copies |
| `engine_session.c` | the export of a track as it plays |

A length edit or a Bounce of such a loop writes its result at the device's rate.
The waveform is drawn from what plays, so it does not change.

### Transposed and tempo-changed tracks

These play from copies made in the background, kept within 192 MB
(`LE_CACHE_DEFAULT_CAP_BYTES`). At a higher rate the copies would be larger. One
that no longer fitted would leave its track at the recorded pitch, with a
message.

So a copy is made and kept at the loop's own rate and read through the filter.
It takes the memory it took before. The renderer already takes its rate and
lengths from the job (`le_cache_render_source`).

### Lengths

Images do not change, but the lengths in the manifest count frames at the rate
of the save. One pure function in `session_repository` maps them, so equal
lengths stay equal. For a clock of `C` frames (the loop, or a track's own span)
and `r` = device rate / saved rate:

1. The unit `U` is `C / 2` when an image on that clock is an odd number of half
   loops, else `C`.
2. `U` becomes `U * r`, rounded, at least 1, and at most what keeps the longest
   image inside 600 seconds.
3. If an image recorded at the device's rate holds a whole number of frames per
   unit within one frame of that, its number is used. This is what makes a
   return to the first rate exact.
4. A length that is `k` units stays `k` units. Any other length is scaled and
   rounded.

| Field | Becomes |
|---|---|
| `recordedLengthFrames`, `spanFrames`, track `lengthFrames`, `baseLengthFrames` | the mapped length |
| History entry `start` | mapped like a length, keeping its sign |
| `sampleRate` | the device's rate, at the next save |
| Tempo, beats, bars, anchor lap, fades, chains | unchanged |

The clock of a track is its span when it has one, else the recorded length when
the session has one, else the base length. In Free and Song each track is its
own clock. Two clocks of the same length are one clock.

After a tempo change the engine works out the loop's length itself, and it can
differ from the mapped one by a few frames. So `_retimeSession` checks that the
tempo is the session's instead of comparing the length; a refused change still
fails. A loop at the 600 second limit can come out a few frames past it by that
rounding. `le_retime_length` then stops at the limit instead of refusing.

### The saved session

The manifest already names each recording's own rate and frames
(`SessionAudioIdentity`). Schema 30 allows them to differ from the session's
rate, and gives such a recording the length it stands for. An older Segno then
says the session is from a newer version, instead of reading it wrongly. A
session of schema 29 needs no change beyond the number.

An unchanged recording keeps its file in the next save, as today.

### Memory

Keeping the rate is not enough today. An Open holds the audio several times: the
decoded files in the app, a copy for each import, the engine's own copy, and the
previous session's buffers, which a clear does not free. A save copies every
recording before it writes the first. So:

1. **One session at a time.** The files are checked first, without keeping their
   audio. The outgoing session is saved, cleared and its buffers freed. Then the
   new one is loaded.
2. **No copies.** Each recording is read from its file in blocks straight into
   the engine's buffer.
3. **A save holds one recording at a time.**

The engine without loops takes 100 MB at 44.1 kHz and 102 MB at 96 kHz.

## The trial

Two engines ran in step with the same commands and input, one with the loop at
the device's rate and one with it at its own. Everything they played and
exported was compared. The files and the figures are in the owner's notes,
`segno/2026-12-25-loop-rate-trial/`.

- Playing, Reverse, double speed, overdubs over several passes, every Undo and
  Redo and every exported layer match to 116 dB below the signal or better, for
  every pair of 44.1, 48 and 96 kHz and for 88.2 kHz recordings.
- After undoing everything the original is back, sample for sample.
- 320 runs of random Record, Undo, Redo, Stop and Play presses match, but for
  two, where today's engine is the one that loses something. One loses an Undo
  step when Record is pressed again before the last pass has finished. The other
  is a separate fault: Stop during an overdub, Record within about 11 ms, then
  Undo does not bring the loop back.
- The engine's own core tests pass with the prototype in place.
- The filter's worst error is 99 dB below a tone at 19 kHz.

Not covered: Transpose and tempo-changed tracks, prints, length edits, Bounce,
the performance capture, loops shorter than the filter, and the session files.

## Cost

The conversion takes processor time while such loops play. Measured on a Mac
(M4 Pro), the whole audio callback, for a 44.1 kHz session on a device at
96 kHz, in points of one core:

| Tracks and inputs | On average | In the most expensive block |
|---|---|---|
| 8 tracks, 1 input, dry | +1 | +2 |
| 8 tracks, 1 input, recorded with effects | +2 | +4 |
| 8 tracks, 2 inputs, recorded with effects | +4 | +7 |
| 8 tracks, 8 inputs, dry | +4 | +10 |
| 8 tracks, 8 inputs, recorded with effects | +14 | +14 to +30 |

At 48 kHz it is about half. The most expensive block includes a Record press.

**The console is not measured.** Where its figures can be compared with this
Mac's, it takes 1.2 to 2.6 times as long for the engine's own work, and up to
6.8 times for some effects. At 2.6 times the first four rows add 3 to 10 % of
its audio core on average. Part 0 measures it before anything is built.

If it is too high, there are cheaper steps, in this order:

1. The level meter of a track that plays its recorded effects uses today's
   simple read. That saves a third on those tracks.
2. 24 frames to each side: still 97 dB up to 19 kHz, a fifth cheaper.
3. 16 frames to each side: about half the cost. Only sound above 18 kHz suffers.

A loop stops costing anything extra once an overdub has replaced it.

## Parts

Each part is merged on its own and leaves the app working. Loops at another rate
exist only from Part 3 on.

### Part 0: the console check

With the owner's go-ahead, because Segno stops for a few minutes: build the
trial's cost programs for the console, as the engine's `bench_*` tools are, and
run them there at 48 and 96 kHz, with 32 and 64 frame blocks.

The bar: 8 tracks with 2 inputs each, recorded with effects, at 96 kHz and 64
frames, add at most 20 % of a block at the 99th percentile, a Record press
included. Missing it even with the steps above brings the plan back to the
owner.

### Part 1: the engine

Three stacked pull requests:

- **p1** The read, an image's own rate, the import of one, and `le_slot_read`
  everywhere in the table above.
- **p2** Overdub, Undo, Redo and Clear on such an image.
- **p3** Copies for Transpose and tempo at the loop's own rate.

Tests (native):

- The trial's comparison and its random presses, with Clear, Undo Clear, Peel,
  length edits, Bounce, Speed and Reverse added.
- Loops shorter than the filter, down to one frame.
- Transposed and tempo-changed tracks at each pair of rates. With the copies at
  the cap at 44.1 kHz, none is refused at 96 kHz.
- A session at the device's rate gives the same output as before, bit for bit.
- A stop, a configure and a destroy during a fill, with the address and thread
  sanitizers.

### Part 2: Open without copies

- **The loader**, in three steps. Reserve, on the control thread: the checks
  `le_engine_import_layer` makes, and the buffers. Fill, on a worker: read the
  file in blocks into them. Seal, on the control thread: mark the image staged,
  or drop it when the fill failed.
- `le_engine_release_loops` frees every track's buffers once the clear has been
  applied. It refuses while a track holds a take or can restore one.
  `applySession` calls it after `_awaitCleared`.
- `SessionBundle` and `SessionRig` carry each recording's file and length
  instead of its samples.

Tests: the existing Open tests pass with files. An Open of a 1 GB session uses
under 64 MB beyond the engine's buffers. After a clear and a release no loop
buffer is allocated.

### Part 3: Open at another rate

- `SessionRepository.open` checks each image's length and the 600 second limit
  at its own rate, then maps the lengths.
- Schema 30 and its step in `session_migration.dart`. A recording repaired with
  silence takes its own rate (`_trackWithout`).
- `SessionSampleRateMismatch`, `SessionError.sampleRateMismatch` and their texts
  go.
- The effects' budget (`fxBudgetNs`) leaves out what the conversion takes,
  charged as Part 0 measured it.
- The mixdown is summed from the tracks as they play, at the device's rate.

Tests:

- Length mapping: Multi; Sync with 1/2, 1, 2 and 4 loops; an odd length with a
  half track; spans after a tempo change; Free and Song; history with length
  edits; the 600 second limit, also after a tempo change. Every result passes
  the engine's own checks for each pair of rates.
- Save at 44.1 kHz, open at 96 kHz, save, open at 44.1 kHz: the same samples and
  the same lengths. The same with an overdub made at 96 kHz.
- Open and leave without an edit: the saved session is byte for byte the same.

### Part 4: a save holds one recording at a time

Every save copies one recording, takes its digest, links the file the session
already has or writes a new one, and releases it. The mixdown is summed as the
live images pass.

An overdub can start while a save runs. Each recording is found by its content
key (SEG-138). One that moved to the Undo stack meanwhile is read from there. If
its key is gone, the save starts again.

Tests: the saved session is byte for byte the one today's save writes. Memory
beyond the engine stays under one recording plus the mixdown. A save with
overdubs, Undo and Clear during it.

## Limits that remain

- **Effects.** They cost more at a higher rate. A take recorded with effects
  plays its recorded sound and costs nothing. Effects added later, and those on
  live inputs, can need more than the processor has. Today's rule then switches
  off what does not fit and names it. This plan does not change that rule. The
  conversion takes some of the same room: by the estimate, up to a sixth of it
  for 8 tracks with one input each, recorded with effects, at 96 kHz.
- **Recording more.** A new take at 96 kHz needs 2.2 times the memory of one at
  44.1 kHz. What happens when the RAM is full does not change.
- **A session made on a computer with more memory** can be too large for the
  console at any rate, as today. Its rate no longer adds to that.
- **Missing or damaged recordings** are still reported, with the repair sheet
  (SEG-58).

## Not in this plan

- Changing the device's rate while loops are loaded still clears them. After
  this plan they could be kept; that is a separate issue if wanted.
- Performance recordings and backing tracks. Backing tracks are already
  converted when they load.

## Acceptance criteria

- [ ] A session saved at 44.1, 48, 88.2 or 96 kHz opens at each of 44.1, 48 and
      96 kHz, at the same pitch and tempo, with no message or question, and in
      the time it takes at its own rate.
- [ ] The audio runs at the device's rate throughout.
- [ ] The loops of an opened session take the memory they took when it was
      saved.
- [ ] On the console, a session that nearly fills the RAM, recorded at 44.1 kHz,
      opens at 96 kHz while another large session is loaded.
- [ ] Undo, Redo, heard takes, half-length tracks, transposed tracks and
      tempo-changed sessions behave as at the first rate.
- [ ] No click at the loop point, or after a press of Record or Undo.
- [ ] Opened at its first rate again, a session plays its original samples.
- [ ] On the console, 8 tracks from a 44.1 kHz session play for ten minutes at
      96 kHz, with overdubs and Undo, without a dropout.
