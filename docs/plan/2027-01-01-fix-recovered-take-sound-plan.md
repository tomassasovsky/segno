---
title: "fix: a recovered take always has every track's sound"
type: fix
date: 2027-01-01
issue: SEG-327
status: proposed
---

<!-- cspell:words fdatasync TSan vfat NVMe exfat -->

# A recovered take always has every track's sound

Code was read at master `a6433cdc6`. Shorthand: `CORE` = `packages/segno_engine/src/core`,
`REPO` = `packages/performance_repository/lib/src`.

## What goes wrong

A take's audio (main output, inputs) and its event log reach the drive four times a second and are
made durable every 5 s. The sound of the loops does not. A loop's image (the audio of all its lanes)
is written to the take only when:

- the take starts (`_writeSettledLoops`, the loops already there);
- a later overdub pass finishes: the image from **before** that pass (`le_stage_layer`, kind 0);
- Undo, Redo, Clear or an edit replaces it (kinds 1 and 2);
- the take **stops** (`_disarmSnapshot`, `loops/…-end.wav`).

So the result of the last recording or overdub on each track is only in memory until Stop. After a
crash the log says the loop played, no file has it, and `perf_render.c` fails that lane for good
(`partial`, `final`).

## The ways, and the evidence

Test file: `packages/performance_repository/test/recovered_take_native_test.dart`. It runs the real
engine, copies the take's folder while it records, and recovers the copy. Checkpoints are every
100 ms there, and each copy is made 1.2 s after the last action, so nothing is merely late. "Both"
means a power cut (only the checkpoint is trusted) and a killed app (the files are trusted).

| # | Way | On the drive | Only in memory | Evidence | In use |
|---|---|---|---|---|---|
| 1 | A loop recorded in the take, not touched since | log, inputs, main output | the loop | test fails, both | almost every take |
| 2 | An overdub finished, not touched since | the loop before the pass | the loop with the pass | test fails, both | almost every take |
| 3 | Cleared, then recorded again | the cleared loop | the new loop | test fails, both | common |
| 4 | Several tracks | tracks finished before the take | each track recorded or overdubbed in it; the main mix made from the tracks is left out too | test fails, both | common |
| 5 | The take starts while a track overdubs | nothing of that loop | the loop | test fails, both | uncommon |
| 6 | The take starts while the first loop is being recorded | log without its end | nothing that was heard, but the renderer calls it lost | test fails, both | uncommon |
| 7 | Cut after Stop, before the take is finalized | `-end.wav` loops, with no file that names them | the disarm snapshot | test fails (power cut); the same take finished normally passes | the finalize's length: seconds on a long take |
| 8 | `performance.json` older than the checkpoint, or lost. Nothing syncs it while the take runs, and it alone describes the layer files | the layer files | nothing | both tests fail, with an older or removed file put in the copy | power cut or pulled drive soon after an overdub, Undo or Clear. How often a real drive does this was not measured |
| 9 | The log has a finished pass whose layer is not staged or written yet | log | the layer | test fails: 1 pass in the log, 0 layers listed | a short window at each pass; longer for a long loop or a busy app |
| 10 | USB drive pulled | as 1 to 9 | as 1 to 9 | test fails for a loop recorded in the take | as 1, for takes on a stick |
| 11 | Drive full: a layer that does not fit in the budget is dropped and the take stops, but its log entry stays (`le_pd_layer_begin`) | log | freed | read only | rare; also without a crash |
| 12 | Memory nearly full: the copy of a layer is refused (`le_mem_ask_copy` in `le_stage_copy_lanes`) | log | the slot, until reused | read only | rare; also without a crash |
| 13 | Cut between the arm and `arm-snapshot.json` | audio, the arm loops | the facts that name the loops | read only | tens of milliseconds |

Rejected, each by a passing test for both kinds of cut:

- A loop from before the take, left alone. Its file is written and synced before the take starts.
- An overdub followed by Undo. Both images are staged.
- A loop cleared in the take. Its image is staged before the Clear.

Read, not tested:

- Edits of a loop's length and bounces stage their image as Undo does (`le_stage_source_image`), so
  they are in the same class as Undo until the next pass.
- A loop at its own sample rate is staged by reference and written by the drain. It is like any other
  loop: way 2 after an overdub.
- Instruments are recorded into lanes like inputs: ways 1 and 2.
- New names are made durable: the checkpoint syncs the take's folder after the files. The one file
  renamed without a sync is `performance.json` (way 8).
- A log ring that overflows, or more than 2,048 layers in a take, also fails stems for good. Neither
  comes from a crash. The log ring is outside this plan; the layer limit is covered by part 5.

## The design

**The drive gets each loop's sound as soon as it is finished, and a take ends where every sound is
on the drive.**

1. **When a recording or pass ends, its result is written.** The pieces exist: a kind-2 entry ("what
   the track played", numbered by how many results the track had) is what the renderer already looks
   for first. Today it is staged only before a replacement. It will be staged when the loop settles.
2. **The audio thread does nothing new.** The control thread notices the change in its regular poll
   (`le_engine_drain_events`) and hands over a reference. A low-priority thread of its own reads the
   loop from the engine's memory in blocks of about 1 MB and writes them. It uses the hold that
   session saves use (`engine_hold.h`, SEG-300), so nothing is copied first and no extra memory is
   needed.
3. **Not on the drain thread.** That thread has 2 s of buffer. The comment above
   `le_pd_fd_write_all` records that a sync there once put silence in takes (#710, #726). A 5-minute
   loop is hundreds of megabytes.
4. **Each image is written once.** The next pass's "before" layer is the same image, so its entry
   names the file that is already there.
5. **The checkpoint says how far the take is whole.** `whole_frames` is the first frame at which any
   track was heard playing a result that is not yet synced, or the take's length when there is none.
   Recovery ends every stream and the log there. Audio after it goes to `after-checkpoint/`, which
   recovery already does for a power cut.

Rejected:

- Writing the disarm snapshot every few seconds. It is a second list beside the checkpoint, it
  rewrites whole loops, and it does not say which result an image is.
- Rebuilding a loop from the recorded inputs. Feedback, effects and folds make it a different sound.
- Streaming each overdubbed sample from the audio thread. It adds work there, and folds and fades
  write outside the write head.

### Write load (estimated, not measured)

One lane costs 4 bytes a frame, 12 with its heard image (stereo). At 96 kHz:

| | |
|---|---|
| A 10 s loop, one lane | 11.5 MB |
| A 5 min loop, one lane | 346 MB |
| 8 tracks of 5 min, one lane each | 2.8 GB |
| One lane overdubbed without a pause | 1.15 MB/s |
| 8 tracks overdubbed at once, one lane each | 9.2 MB/s |
| The take's audio today: stereo main, 8 inputs heard and raw | 10 MB/s |

Over a take the total is close to today's: every pass's layer is already written, and the last image
is already written at Stop. What changes is when. `docs/research/2026-07-22-rpi5-embedded-boot-experience-research.md`
gives 400 to 900 MB/s for NVMe on this board, so a 5-minute lane needs about a second. Part 2 measures
it on the console, with `a_perf_zero_filled_frames` and the callback times beside it. The writer syncs
every 16 MB, so that one large sync does not hold back the take's audio.

## Parts

Each part leaves master working. Estimates are changed lines, without generated files.

**Part 1. The checkpoint describes the layers (way 8).** About 350 lines. `perf_checkpoint.c` writes
each layer's whole entry instead of its file name, and the log overrun count. Recovery takes `layers`
from the checkpoint when it does not trust the files or the sidecar does not read. The list of names
goes. Done when the two `performance.json` tests pass.

**Part 2. Loop images are written from their own thread, without a copy (way 12).** About 800 lines.
Kinds 0, 1 and 2 use holds; the malloc copies (`le_stage_copy_lanes`) and the layer writing in the
drain cycle go. The control thread releases a hold when the writer says it is done. The checkpoint
names an image only when its file is complete and synced. The final pass at Stop waits for the writer.
Race tests under TSan: an overdub, Undo, Clear and a device change while an image is being written.
Console measurement before merge.

**Part 3. Every finished loop is written when it settles (ways 1, 2, 3, 4, 7, 10; 6).** About 700
lines, many of them removed. Stage kind 2 from the poll. A later kind-0 entry names the same file. At
Stop only what is not written yet is waited for, so the disarm pass's `-end.wav` files,
`perfNoteLoop` and `_deleteEndLoops` go; the disarm snapshot keeps the tempo and the chains. The
renderer treats a track that was still recording its first loop at the cut as never heard. Done when
all tests pass except way 5 and way 9.

**Part 4. A loop is written while the next pass runs over it (way 5).** About 500 lines. A pass
already saves each
chunk to its layer before it changes it. The writer reads a chunk from the layer when it is marked
there, else from the live loop, and checks the mark again after the read. The chunk marks become
atomic; the audio thread does the same stores as now with release order. This is the riskiest part:
heard images, loops at their own rate and the Sync fold each have their own path. Without it a player
who overdubs without a pause has up to a lap or two at risk. It needs TSan, a sequence fuzz, and a
callback time comparison on the console.

**Part 5. A take ends where every sound is on the drive (ways 9, 10, 13; the layer limit).** About
600 lines. The drain follows each track's results in the log and publishes `whole_frames`.
`reconcileTake` uses it after a power cut, a killed app and a pulled drive. Log entries past the end
are dropped. A take without an arm snapshot has no whole frame and is not offered as a recording.
Parts 1 to 4 come first, or this would cut minutes instead of seconds. The test for way 9 then
becomes "the recovered take ends before that pass and is whole".

**Part 6. A full drive keeps room for the sounds (way 11).** About 300 lines. The audio's budget
leaves out the bytes of every image not yet written, and of the loop or pass being recorded on each
track. The take then stops while all its sounds still fit. USB drives get the same budget with no
reserve; today they have none and run until a write fails.

After part 6 `final` can only appear for takes recorded before this work and for the log overflow
above. Those old takes cannot be repaired.

## Full and pulled drives

- **Full:** the take stops a little earlier, with every sound. Nothing is dropped.
- **Pulled:** the take ends at the last checkpoint's whole frame when the stick comes back, on all
  tracks alike. What was in memory only is lost with the pull, as the take's audio is today.
- **Slow stick:** the audio has priority. If a stick writes 20 MB/s, a 5-minute lane takes about 17 s
  to get there, and a pull in that time ends the take before that loop first sounded.

## What stays at risk

- The last moments before the cut, on all tracks alike: up to 5 s since the last checkpoint, plus the
  time to write the newest loop. On NVMe that is estimated at under 1 s for loops up to a few
  minutes, and about 7 s if 2.8 GB finished at the same moment.
- A loop still being recorded at the cut is not in the take as a loop. It had not played yet. What was
  played is in the input recordings.
- A drive that breaks, or says data is written when it is not. No software removes that.

## What the owner would notice

- While playing: nothing is meant to change. Parts 2 and 4 must prove that on the console.
- Stop finishes sooner with long loops.
- After an app crash, a take can end a few seconds before the crash. Today its audio goes on to the
  crash, but tracks are missing. The cut audio stays in `after-checkpoint/`.
- On a nearly full drive a take stops a little earlier.
- No new message.
