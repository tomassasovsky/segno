---
title: "feat: open a session recorded at another sample rate"
type: feat
date: 2026-12-25
issue: SEG-288
status: approved by the owner 2026-12-26
---

## Open a session recorded at another sample rate

## Overview

A session with audio saved at one sample rate is refused on a device running at
another (`SessionSampleRateMismatch`). This plan makes it open.

The session opens as it was recorded, and the engine converts a loop while it
plays. In the background it then makes a converted copy of each loop that plays,
as long as there is room, and plays that instead. The audio always runs at the
device's rate, and new takes and overdubs are recorded at it.

What follows from that:

- **It fits in memory.** A session needs what it took when it was saved,
  whatever the device's rate. A session made on the console fits on the console.
  The copies are extra and only use what is free.
- **There is nothing to answer or read, and no added wait.** No conversion runs
  first, so there is no progress, question or notice.
- **It adds processor load only until the copies are made.** A loop that plays
  from its copy costs what any other loop does. Every other session costs what
  it costs today.
- **The recordings never change.** The files on the drive are not rewritten.
  Opened again at its first rate, the session plays its original samples.

The buffer size needs no work. A session does not store it and Open does not
check it.

A prototype of the engine part works on a Mac ("The trial"), and its cost was
measured on the console ("Cost"). The engine is being built ("Parts"). Nothing is
built in the app yet.

SEG-300's plan (`docs/plan/2026-12-26-fix-loop-memory-limit-plan.md`, #2358)
covers what happens when loops and Undo steps fill the RAM. The copies here
follow its rule for free memory, and the save that holds one recording at a time
moved there.

### Rejected

**Converting the whole session as it opens.** It is the simplest way, and going
through the audio in chunks keeps the conversion itself small. The result is
still 2.2 times larger from 44.1 to 96 kHz. On the console (8 GB, about 6 GB of
it for loops) that stops fitting at about 3 GB as saved. A take recorded with
effects holds three buffers per input, and every lap of an overdub adds a layer
to Undo, so 3 GB is about an hour and a half of overdubbing on one input. The
owner rejected every way around that on 2026-12-25: a message, running the
device at the session's rate, a lower rate for what does not fit, and keeping
loops or Undo layers on the drive.

**Converting only while a loop plays, without copies.** It always fits, but
every session pays for it with processor time as long as it plays, and at 96 kHz
the effects need that time.

**A swap partition**, so that more fits. The engine locks loops and Undo layers
in RAM (`rt_alloc.c`), because the audio cannot wait for the drive. So swap
could not hold them, and they are what fills the RAM. It could only hold idle
memory of the app and the system, a few hundred megabytes, and the screen would
stutter whenever that was needed again.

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
- The loop is a circle to the filter: the frame before the first is the last. An
  image's first frames are stored again after its last one, so no read has to
  wrap and the loop point costs what any other place does.
- One table per recorded rate, made on the control thread when a session opens.
- The coefficients are worked out once per track and frame, and used for all its
  inputs.
- Between two frames (half speed, a changed tempo) it follows a straight line,
  as the engine does for every loop.
- An image at the device's rate, of the loop's length, is read by today's code.
- The filter is compiled into two more copies of the mixer, as
  `engine_mix_heard.c` and `engine_mix_jobs.c` are today. A block takes one only
  while the engine holds an image at another rate, because an Undo can make one
  live inside a block. Every other block runs today's mixer, so a session at the
  device's rate plays exactly as it does now and costs the same.

### Overdub, Undo and Redo

An image at another rate is never written. A pass writes buffers at the device's
rate, as it does on every loop:

1. An image gets those buffers when it becomes the one its track plays: at an
   Open, an Undo or a Redo. Nothing has touched them, so they take no memory
   yet, and the loop plays from the image through the filter. A press of Record
   makes their memory ready, as it does for the Undo layers.
2. They are filled from the image in pieces of 32 frames, each one just before
   it is first written. A list says which pieces are filled. A read takes those
   from the buffers and the rest from the image.
3. The layer a pass leaves for Undo is copied in chunks, as today, with the list:
   a piece that is not filled here is not filled there, and the layer keeps the
   image too. So the layer of the first pass has no piece filled. Its buffers are
   freed, and it is the original again.
4. When all of its pieces are filled, a live image or a layer lets go of the
   original and is like any other.

Nothing waits for a conversion, so Record and Undo answer as fast as today, and
a pass costs the filter only for the pieces it writes first. The effects that
ring on after a pass fill what they reach in the same way.

The control thread allocates the buffers and the list. When it cannot have the
memory for them, the loop plays on and Record is refused, as on a reversed loop.

### The copy a loop plays from

The filter costs processor time for as long as the loop plays, so it is only the
start. When a track's live image is at another rate, a background worker
converts it whole, with the same filter (`engine_own_copy.c`).

- The worker needs no lock and no snapshot, because an original is never
  written. It holds a reference to the original until it is done.
- The callback puts what the worker has converted into the buffers that the
  track has for overdubs, a little in each block, and plays it from there. An
  overdub, an Undo or a Clear can come at any point of that. The copy holds the
  samples the filter gives, so nothing is heard. (The first design was to swap a
  finished copy in, which would have needed a second set of buffers.)
- The loop then plays like an ordinary one at the device's rate.
- The original stays behind the copy. What was copied and not written over since
  is marked, and an overdub's layer leaves that part to the original. Undo,
  Redo, Clear and Save name the original, not the copy.
- Every track gets a copy after an Open, and so does a track whose Undo or Redo
  makes an original live. Undo layers get none: they do not play, and they are
  most of a large session. An image that an Undo takes off the track gives its
  copy back.
- Copies follow SEG-300's rule for free memory (`engine_memory.c`). What a copy
  fills counts as free, and an overdub of its loop asks for it like for any other
  memory. So no press is refused, and no Undo step goes, that would not without
  copies. A copy is made only while 2.5 GB would stay free. Copies are given up
  when less than 2.25 GB is, before anything else, and their loops play through
  the filter again. The last 1 GB is never used for loops
  (`LE_MEM_RESERVE_BYTES`), and the 1 GB before it is left for the sounds of the
  instruments (`LE_MEM_SOUNDS_BYTES`, SEG-330).

### Everything else that reads a loop

A loop may have no copy yet, or no room for one. So one function,
`le_slot_read`, returns any range of an image at the device's rate, whatever its
own rate. Everything outside the mixer uses it:

| Where | What |
|---|---|
| `engine_commands.c` | layer staging, length edits, the take kept at a punch-in, Bounce |
| `engine_cache.c` | the audio a print is made from, the assembly of a whole track |
| `engine_render.c`, `perf_render.c` | the renders |
| `engine_heard.c`, `engine_heard_tail.c` | a heard image made from a take, its tail |
| `engine_process.c` | the crossfades between a loop and its prints |
| `engine_session.c` | the export of a track as it plays |

A length edit or a Bounce of such a loop writes its result at the device's rate.
The waveform is drawn from what plays, so it does not change.

### Transposed and tempo-changed tracks

These play from prints, rendered in the background from the original at the
device's rate (`le_cache_render_source`), and kept within 192 MB
(`LE_CACHE_DEFAULT_CAP_BYTES`). At a higher rate the prints are larger. One that
no longer fitted would leave its track at the recorded pitch, with a message.

So the limit is a length of audio, what 192 MB hold at 44.1 kHz, and not a
number of bytes (`le_cache_seed_cap`). It is 209 MB at 48 kHz and 418 MB at
96 kHz, taken only as far as that much is transposed, away from its tempo or
printed. The prints of effects share it, so a session keeps those at a higher
rate too. The same holds for loops recorded at the device's rate.

The 1 GB that SEG-300 keeps free was sized with 192 MB of prints. What goes past
that asks for its memory: a Transpose or tempo print takes the oldest Undo steps
for it, and a print of effects only what is free.

The first plan was to keep these prints at the loop's own rate and read them
through the filter. That takes no more memory than before, but such a track
would pay for the filter for as long as it plays. As it is, it costs what any
transposed track costs.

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
tempo is the session's and the length within a millisecond; a refused change
still fails. A loop at the 600 second limit can come out a few frames past it by that
rounding. `le_retime_length` then stops at the limit instead of refusing.

### The saved session

The manifest already names each recording's own rate and frames
(`SessionAudioIdentity`). Schema 34 allows them to differ from the session's
rate, and gives such a recording the length it stands for. An older Segno then
says the session is from a newer version, instead of reading it wrongly. A
session of schema 33 needs no change beyond the number.

An unchanged recording keeps its file in the next save, as today. A loop that
plays from its copy is saved as its original.

### Memory

Keeping the rate is not enough today. An Open holds the audio several times: the
decoded files in the app, a copy for each import, the engine's own copy, and the
previous session's buffers, which a clear does not free. A save copies every
recording before it writes the first. So:

1. **One session at a time.** The files are checked first, without keeping their
   audio. The outgoing session is saved, cleared and its buffers freed. Then the
   new one is loaded.
2. **Straight into the engine.** Each recording is read from its file in blocks
   into the engine's own buffer.
3. **A save holds one recording at a time.** SEG-300 does this, as its Part 2.

The engine without loops takes 100 MB at 44.1 kHz and 102 MB at 96 kHz.

## The trial

Two engines ran in step with the same commands and input, one with the loop at
the device's rate and one with it at its own. Everything they played and
exported was compared. The files and the figures are in the owner's notes,
`segno/2026-12-25-loop-rate-trial/`.

- Playing, Reverse, half and double speed, overdubs over several passes, every
  Undo and Redo and every exported layer match to 116 dB below the signal or
  better, for every pair of 44.1, 48 and 96 kHz and for 88.2 kHz recordings.
- The same holds while copies are swapped in and dropped at random moments of
  playing, 9,000 times.
- After undoing everything the original is back, sample for sample.
- 320 runs of random Record, Undo, Redo, Stop and Play presses match, with and
  without copies, but for one. Today's engine is wrong there: Stop during an
  overdub, Record within about 11 ms, then Undo does not bring the loop back.
  That is fixed since (SEG-299).
- Without copies a second run differs. Today's engine drops an Undo step when
  Record is pressed again before the last pass has finished, and a loop at its
  own rate keeps it.
- The engine's own core tests pass with the prototype in place, and the address
  and undefined-behaviour sanitizers report nothing.
- The filter's worst error is 99 dB below a tone at 19 kHz.

Not covered: Transpose and tempo-changed tracks, prints, length edits, Bounce,
the performance capture, loops shorter than the filter, the session files, and
the worker as a thread of its own (the trial made each copy between two blocks).

## Cost

Measured on the console on 2026-12-26 with the prototype, with Segno stopped:
the whole audio callback, for a 44.1 kHz session on a device at 96 kHz with 64
frames, in percent of a block. Each figure is the 99th percentile over the half
second after a press of Record.

| Tracks and inputs | At the device's rate | From copies | Through the filter |
|---|---|---|---|
| 8 tracks, 1 input, dry | 12.8 | 12.6 | 20.5 |
| 8 tracks, 1 input, recorded with effects | 18.1 | 18.9 | 28.3 |
| 8 tracks, 2 inputs, recorded with effects | 30.3 | 27.6 | 44.9 |
| 8 tracks, 8 inputs, dry | 60.4 | 59.4 | 65.4 |
| 8 tracks, 8 inputs, recorded with effects | 179.1 | 182.4 | 249.1 |

- **The filter adds 5 to 15 points** in the first four rows. With 32 frames it
  adds the same. At 48 kHz it adds 4 to 7.
- **Copies add nothing.** The differences go both ways, here and in the other
  runs.
- **Every other session costs what it costs today**, within 0.3 points. The
  first prototype cost them all more, because the mixer checked each track in
  each frame. The two copies of the mixer removed that.
- **The filter's cost lasts until the copies are made.** For eight 30 second
  loops that takes 1.4 to 5.1 seconds of one core, and 15 in the last row. Only
  a session that leaves no room for copies keeps paying it.
- **The most expensive blocks are the two at the loop point** (found on a Mac),
  because the prototype wraps every read there by hand. The worst one on the
  console took 80 % of the time a block has in the third row, and 114 % in the
  fourth. Storing the first frames again after the last one removes that.
- **The last row does not fit today either.** Eight tracks with all eight
  inputs, each recorded with effects, need more than a block at 96 kHz whatever
  their rate.

Measured again on the merged engine (2027-01-01), the filter costs more than
that trial showed: 59 ns a frame for each track and 40 for each buffer it reads,
and 8 tracks with 2 inputs and effects add 22 % at 96 kHz. Copies are not free
either: 24 to 49 ns a frame for each track. Left as it is, the effects limit
would have to go from 8 racks to 7 at 48 kHz, and from 3 to 1 at 96 kHz, for
loops with no room for a copy.

So the filter moves off the callback for those as well (`engine_own_ahead.c`).
A background thread converts the half second in front of each play head. That
takes the same small memory however long the loops are. The callback converts only
what is not there yet, for a moment after a start or a jump. What was weighed
against it:

- **The filter on the effects workers.** They are what the racks run on, so the
  same time is spent out of the same budget.
- **A cheaper filter.** The steps below save a fifth to a half, and the cheaper
  ones can be heard.
- **Converting each loop in place.** An Undo step and a performance recording
  name the original, which has to stay.
- **Dropping Undo steps for the copies.** It takes away what the player recorded.

So the filter keeps its 32 frames to each side. If it ever has to cost less,
there are cheaper steps, in this order:

1. The level meter of a track that plays its recorded effects uses today's
   simple read. That saves a third on those tracks.
2. 24 frames to each side: still 97 dB up to 19 kHz, a fifth cheaper.
3. 16 frames to each side: about half the cost. Only sound above 18 kHz suffers.

## Parts

Each part is merged on its own and leaves the app working. Loops at another rate
exist only from Part 3 on.

### Part 0: the console check (done)

The bar was: for a session with no room for copies, 8 tracks with 2 inputs each,
recorded with effects, at 96 kHz and 64 frames, add at most 20 % of a block at
the 99th percentile, a Record press included. They add 14.6 %, and 14.0 % with
32 frames.

### Part 1: the engine

Four stacked pull requests:

- **p1** The read and its two copies of the mixer, an image's own rate, the
  import of one, and `le_slot_read` everywhere in the table above. The engine's
  own bench gains a row for it.
- **p2** Overdub, Undo, Redo and Clear on such an image.
- **p3** The copy a loop plays from: the worker, the callback's part, and what
  the history and the save name. It waits for SEG-300's Part 1, which brings the rule for
  free memory. That rule finds a loop's audio only in the ordinary buffers, so
  p3 also makes it count and free the images kept at their own rate.
- **p4** Room for the prints of Transpose and tempo changes at any device rate.

Tests (native):

- The trial's comparison and its random presses, with Clear, Undo Clear, Peel,
  length edits, Bounce, Speed and Reverse added, each with and without copies
  coming and going.
- With no memory free, no copy is made and everything works through the filter.
- Loops shorter than the filter, down to one frame.
- Transposed and tempo-changed tracks at each pair of rates. With the prints at
  the cap at 44.1 kHz, none is refused at 96 kHz.
- A session at the device's rate gives the same output as before, bit for bit.
- A stop, a configure and a destroy during a fill, with the address and thread
  sanitizers.

### Part 2: Open straight into the engine

- **The loader**, `le_engine_import_begin` and `le_engine_import_write`. The first
  makes the checks of an import and takes the buffers. The second is handed the
  recording block by block, as the app reads it from its file. A history over an
  image that is not whole is refused, and a Clear ends an import that is given
  up. The blocks come from the control thread, as a save's do (SEG-300): each is
  a copy of a few hundred kilobytes, so a worker of the engine's own is not
  needed.
- `le_engine_release_loops` gives back the memory of every track once the clear
  has been applied. It refuses while a track holds a take or can restore one.
  `applySession` calls it after `_awaitCleared`.
- `SessionBundle` and `SessionRig` carry each recording's file and length
  instead of its samples.
- It loads by SEG-300's rule for free memory: the loops that play first, then the
  Undo steps from the newest to the oldest, as far as they fit. A session whose
  loops alone do not fit is refused before the current one is cleared.

Tests: the existing Open tests pass with files. An Open of a 1 GB session uses
under 64 MB beyond the engine's buffers. After a clear and a release no loop
buffer is allocated.

### Part 3: Open at another rate

- `SessionRepository.open` checks each image's length and the 600 second limit
  at its own rate, then maps the lengths.
- Schema 34 and its step in `session_migration.dart`. A recording repaired with
  silence takes its own rate (`_trackWithout`).
- `SessionSampleRateMismatch`, `SessionError.sampleRateMismatch` and their texts
  go.
- The effects' budget (`fxBudgetNs`) leaves out what the filter takes, for
  tracks that will have no copy. The thread of `engine_own_ahead.c` makes that
  small enough to stay out of it; the console has to confirm it.
- The mixdown is summed from the tracks as they play, at the device's rate.

Tests:

- Length mapping: Multi; Sync with 1/2, 1, 2 and 4 loops; an odd length with a
  half track; spans after a tempo change; Free and Song; history with length
  edits; the 600 second limit, also after a tempo change. Every result passes
  the engine's own checks for each pair of rates.
- Save at 44.1 kHz, open at 96 kHz, save, open at 44.1 kHz: the same samples and
  the same lengths. The same with an overdub made at 96 kHz.
- Open and leave without an edit: the saved session is byte for byte the same.

### Part 4: a save holds one recording at a time (moved to SEG-300)

It is Part 2 of SEG-300's plan, which builds what follows with two changes. The
save also reads and writes in blocks. An old Undo step that is dropped while it
runs is left out, where this plan started the save again.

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
  off what does not fit and names it. This plan does not change that rule. A
  session with no room for copies leaves the effects less at 96 kHz: a sixth
  less for 8 tracks with one input each, recorded with effects, and a fifth less
  with two.
- **Eight tracks with all eight inputs, each recorded with effects,** need more
  than the audio core has at 96 kHz, as today. At 48 kHz they just fit.
- **Recording more.** A new take at 96 kHz needs 2.2 times the memory of one at
  44.1 kHz. SEG-300 covers what happens when the RAM is full.
- **A session made on a computer with more memory** can be too large for the
  console at any rate. It then opens without its oldest Undo steps, or not at all
  when its loops alone do not fit (SEG-300). Its rate no longer adds to that.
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
      saved, and copies only what is free.
- [ ] On the console, once the copies are made, 8 tracks from a 44.1 kHz session
      cost the audio core what they cost recorded at 96 kHz.
- [ ] A session at the device's rate costs the audio core what it costs today.
- [ ] On the console, a session that nearly fills the RAM, recorded at 44.1 kHz,
      opens at 96 kHz while another large session is loaded.
- [ ] Undo, Redo, heard takes, half-length tracks, transposed tracks and
      tempo-changed sessions behave as at the first rate.
- [ ] No click at the loop point, or after a press of Record or Undo.
- [ ] Opened at its first rate again, a session plays its original samples.
- [ ] On the console, 8 tracks from a 44.1 kHz session play for ten minutes at
      96 kHz, with overdubs and Undo, without a dropout.
