---
title: "feat: open a session recorded at another sample rate"
type: feat
date: 2026-12-25
issue: SEG-288
---

## Open a session recorded at another sample rate

## Overview

A session with audio saved at one sample rate is refused on a device running at
another (`SessionSampleRateMismatch`). This plan converts the audio to the
device's rate while the session opens, so it plays at the same pitch and tempo
and keeps its loops, layers and Undo.

The buffer size needs no work. A session does not store it and Open does not
check it.

An Open never refuses a session for memory (owner, 2026-12-25). "Memory" below
says how.

It ships as four pull requests:

1. **Engine.** A sample-rate converter for loops, a loader that reads a
   recording from its file straight into the engine, and a call that frees the
   loops of a cleared rig. Nothing changes for the player.
2. **Open without copies.** Open uses the loader at the same rate. Large
   sessions need less memory than today.
3. **Open at another rate.** Conversion, the choice of rate, the kept original
   and the notice.
4. **The outgoing session.** The save that an Open or a New session makes first
   writes one recording at a time.

Nothing here is built or measured yet. The facts under "What the code does
today" were read from master at `a9a85ba57`.

## Decisions for the owner

- **Q1. Convert without asking.** Open converts and says so afterwards. The
  alternative is a question before every such Open. Proposed: no question,
  because opening does not change the saved session.
- **Q2. Keep the original recordings at the first save.** The first save after
  a conversion writes the session at the new rate. The recordings at the old
  rate stay inside the session's folder, so the session takes about twice the
  space or more. Only the first original is kept. No screen restores it; it can
  be recovered from the files, as with sessions converted from an older Segno.
  Proposed: keep it.
- **Q3. The notice.** The existing notice after an Open, with new text: title
  "Session opened", detail "Converted from 44.1 to 48 kHz." No new screen.
- **Q4. Memory: decided.** No message. The session always opens. When the
  converted session would not fit, the audio runs at the session's own rate
  until another session is opened.

## What the code does today

- `SessionRepository.open` reads the manifest, compares its `sampleRate` with
  the engine's, and throws when they differ and the session has tracks. A
  session without audio opens at any rate.
- The engine already has a band-limited converter, `le_resample_offline`
  (`engine_decode.c`), used for backing tracks and the Library preview. It does
  not fit loops as it is: it reads silence outside the file, so both ends of a
  loop would be wrong at the loop point. It also refuses a reduction below one
  half, which 96 to 44.1 kHz is.
- The recall checks lengths exactly:
  - In Multi a track is as long as the loop. In Sync and Band it is 1/2, 1, 2
    or 4 loops (`le_mode_span_fits`).
  - Every image on a history stack has the length its nearest length edit
    gives, and each lane has the same lengths (`le_engine_finalize_history`).
  - A heard image is as long as its clean take.
  - After a tempo change is recalled, the loop must be exactly
    `baseLengthFrames` long (`LooperRepository._retimeSession`). The engine
    computes that length from the bars, the tempo and the rate, so a scaled
    value can differ from it by a frame or two.
- Opening a session does not make it count as changed: the fingerprint is taken
  after the Open. Leaving without an edit therefore writes nothing.
- An Open holds the audio several times over: the decoded files in the app, a
  temporary copy for each import, and the engine's own copy. The previous
  session's loop buffers also stay allocated after they are cleared
  (`le_engine_clear` empties the tracks; only a configure or a removed lane
  frees the buffers). They are locked in RAM and the console has no swap.
- A save copies every recording into the app before it writes the first
  (`_capture`), so it needs the session's size again.
- When the interface does not run at the rate the engine asks for, miniaudio
  converts between the two (`converterConfig` in `ma_device__post_init_setup`).
- A save replaces the bundle. It keeps an original only when the manifest is of
  an older schema (`_originalManifests`).

## Memory

The console has 8 GB of RAM. Three rules make an Open fit:

1. **One session at a time.** The files are checked first, without keeping
   their audio. The outgoing session is saved, cleared and its buffers freed.
   Only then is the new one loaded.
2. **No copies.** Each recording is read from its file in blocks, converted if
   needed, and written into the engine's buffer. The extra memory is the block
   and the filter, a few megabytes whatever the session's size.
3. **The session's own rate when the converted one is too large.** Its size is
   known before loading: frames after conversion, times four bytes, for each
   clean channel and two more for each heard take. After step 1 frees the old
   session, that size is compared with the available memory less
   `LE_MEM_RESERVE_BYTES`. When it does not fit, the engine is reopened at the
   session's rate and nothing is converted.

At its own rate a session needs the memory it took while it was being played,
since the engine held the same buffers then. That is why the last rule has no
further case to refuse. Only a conversion to a higher rate grows a session, so
the fallback always runs at a lower rate than the device's setting, where
effects cost less too.

The same fallback is used when the session's effects do not fit the budget at
the device's rate but do at its own. Otherwise some would be switched off.

The device's rate setting is not changed. The next Open or New session goes
back to it. If the interface cannot run at the session's rate, miniaudio
converts at the interface. That conversion is of lower quality than ours and
adds a little latency; it is reached only when both conditions hold.

### What this does not cover

- Missing or damaged recordings are still reported, with the repair sheet
  (SEG-58).
- A session made on a computer with more memory than the console can be larger
  than the console's memory. Segno is only released for the console.
- A Save pressed by the player still copies every recording first. A very large
  session can run out of memory there today. That is a separate issue.

## Part 1: the engine converts and loads a loop

### The converter

```c
/* Converts one cycle of a loop, `in_frames` interleaved frames of `channels`
 * (1 or 2), to exactly `out_frames` frames. The input repeats: the frame
 * before the first is the last. */
int32_t le_resample_loop(const float* in, int32_t in_frames, int32_t channels,
                         float* out, int32_t out_frames);
```

- Output frame `t` reads input position `t * in_frames / out_frames`, wrapped.
  Using the two lengths instead of the two rates makes the loop close exactly.
  The pitch error is the length's rounding: under one frame a loop.
- The filter is the one `le_resample_offline` uses (Kaiser-windowed sinc, half
  width 32, beta 10.06), widened for a reduction. The lengths give too many
  phases for an exact table, so it uses a fixed table and interpolates between
  neighbouring phases. 4096 phases are proposed; the test below decides.
- Ratios from 1/4 to 4 are accepted, which covers every pair of engine rates.
- Loops shorter than the filter wrap more than once.
- A block form converts any range of the output from the matching range of the
  input. The loader uses it, and its result equals the whole conversion.

### The loader

It fills one image of an empty track from a session's WAV, in three steps:

1. **Reserve**, on the control thread: the checks `le_engine_import_layer`
   makes, and the buffers for the clean image and its heard image.
2. **Fill**, on a worker isolate: read, convert and write in blocks. Nothing
   else reads the buffer until the session is committed.
3. **Seal**, on the control thread: mark the image staged, or drop it when the
   fill failed.

`le_engine_finalize_history` and `le_engine_commit_session` do not change.

### Freeing a cleared rig

`le_engine_release_loops` frees every track's buffers, spares and heard images
once the clear has been applied by the audio thread. It refuses while any track
holds or can restore a take. `applySession` calls it after `_awaitCleared`.

### Tests (native)

- A whole number of sine cycles converts to the same sine at the new length.
  The largest error over the whole cycle, the loop point included, is at least
  90 dB below the signal, for every pair of 44.1, 48, 88.2 and 96 kHz.
- On a reduction, a tone above the new band is at least 75 dB down.
- Rotating the input by a whole number of frames that maps to whole output
  frames rotates the output: no frame is special.
- One frame, a loop shorter than the filter, equal lengths (an exact copy), and
  each refused argument.
- The two channels of a stereo loop equal two mono conversions.
- The loader's result equals a whole conversion, for block sizes that do not
  divide the loop, and equals the file at the same rate.
- After a clear and a release, no loop buffer is allocated. A release during a
  take, or with a Clear that can be undone, is refused.
- A fill in progress when the engine is stopped or destroyed (ASan and TSan).

## Part 2: Open without copies

`SessionBundle` and `SessionRig` carry each recording's file and length instead
of its samples. `SessionRepository.open` checks lengths from the identities, or
from the WAV headers of a session saved before identities. The looper
repository imports through the loader, at most three fills at a time, so one
core stays free for the audio.

Tests: the existing Open tests pass with files; the memory used by an Open,
beyond the engine's buffers, stays under 64 MB for a session of 1 GB.

## Part 3: Open at another rate

### Lengths

One pure function in `session_repository` maps every length, so equal lengths
stay equal. For a clock of `C` frames (the loop, or a take's own span) at
ratio `r`:

1. The unit `U` is `C / 2` when any image on that clock is an odd number of
   half loops, else `C`.
2. `U` becomes `floor(U * r)`, at least 1.
3. A length that is a whole multiple of `U` becomes the same multiple of the
   new `U`. Any other length becomes `floor(length * r)`, at least 1.

Rounding down keeps a loop at the 600-second limit inside it.

| Field | Becomes |
|---|---|
| Each clean and heard image | the mapped length, by the converter |
| `recordedLengthFrames`, `spanFrames`, track `lengthFrames` | the mapped length |
| `baseLengthFrames` | the mapped length; with a recorded pair, scaled and rounded |
| History entry `start` | mapped like a length, keeping its sign |
| `sampleRate` | the device's rate |
| Tempo, beats, bars, anchor lap, fades, chains | unchanged |

The clock for a track is its span when it has one, else the recorded length
when the session has one, else the base length. In Free and Song each track is
its own clock.

`_retimeSession` accepts a loop within 2 frames of `baseLengthFrames` and also
checks that the tempo is the session's, so a refused tempo change still fails.

### Order of an Open

1. Read and check the manifest, then every recording (SEG-58), as today.
   Damaged audio is still reported against the original files.
2. Check the stored lengths against the mode, on the original values, and map
   them to the device's rate.
3. Save the outgoing session, clear it and free its loops.
4. Choose the rate ("Memory"), and reopen the engine if it changes. The same
   step returns the engine to the device's setting when the last Open left it
   at another rate.
5. Load, finalize and commit, as today.

Steps 1 and 2 can refuse, and leave the current session as it was. After step 3
a failure means a file could not be read a second time or the interface was
lost. The outgoing session is saved by then, and today's handling of a failed
apply is kept.

`SessionSampleRateMismatch` and its texts go. Nothing replaces them.

### Keeping the original

`_originalManifests` also returns the bundle's own manifest when the save is at
another rate, the manifest has tracks, and no kept original in the bundle is
already from a rate change. The existing `_keepOriginals` then moves it, with
its recordings, into `session.v<N>/`. The recordings are linked, not copied.

Going back to the first rate later converts the converted audio. The kept
original is not used for that, because it lacks everything recorded since.

### The app

- `SessionState` carries the two rates of a converted Open, beside
  `conversion`. The notice in `tracks_commands.dart` adds the detail of Q3. A
  session that is also of an older schema shows both details.
- After a fallback the detail reads "Playing at 44.1 kHz." Setup shows the rate
  in use, as it does today.
- The refusal texts for another sample rate go, in both languages.

### Tests

- Length mapping: Multi; Sync with 1/2, 1, 2 and 4 loops; an odd base length
  with a half track; spans after a tempo change; Free and Song; Undo and Redo
  with length edits; the 600-second limit. Every result passes the engine's own
  checks for each pair of rates.
- Round trip through the native engine: save at 44.1 kHz, open at 48 kHz, then
  Undo, Redo, Multiply and Divide, save, and open again.
- Open and leave without an edit: the bundle is byte for byte the same.
- First save keeps the original; a second save and a second rate change do not
  add another. A power cut at each step of the save recovers as it does today.
- Converted size over the available memory (set by the test): the session opens
  at its own rate, the device's setting is unchanged, and the next Open goes
  back to it.
- Effects over the budget at the device's rate only: the same.
- The notice, in the cubit and view tests, with a screenshot in the pull
  request.

## Part 4: the outgoing session

The save an Open or a New session makes first exports one recording at a time:
copy it, take its digest, link the file the bundle already has or write a new
one, and release it. The mixdown is summed as the live images pass. New takes
are held off while it runs, so the recordings cannot change under it. The
bundle is written beside the old one and swapped, as today.

Tests: the bundle equals the one a Save writes, byte for byte; its memory use
beyond the engine stays under one recording plus the mixdown.

## Check on the console

The time a large session takes is not known. Before Part 3 merges:

- Open a session with eight tracks of several layers, at 48 kHz from 44.1 kHz
  and from 96 kHz. Record how long it takes, the lowest available memory, and
  the xruns. More than about 10 seconds needs a progress display, which this
  plan does not include.
- Record a session at 44.1 kHz until about 1 GB is available, save it, and open
  it with the device set to 96 kHz while another large session is loaded. It
  must open at 44.1 kHz.
- Repeat the fallback with an interface fixed at 48 kHz, to test miniaudio's
  conversion with the console's exclusive ALSA setup.

Listen to a sustained note across the loop point, and compare with the same
session opened at its own rate.

## Not in this plan

- Changing the device's rate while loops are loaded still clears them. The same
  conversion could keep them; that is a separate issue if wanted.
- Performance recordings and backing tracks. Backing tracks are already
  converted when they load.
- Restoring a kept original from a screen.

## Acceptance criteria

- [ ] A session saved at 44.1, 48, 88.2 or 96 kHz opens at each of the others,
      at the same pitch and tempo.
- [ ] No click at the loop point in any converted track.
- [ ] Undo, Redo, heard takes, half-length tracks and tempo-changed sessions
      open and behave as at the original rate.
- [ ] Opening alone leaves the saved session unchanged.
- [ ] The first save keeps the original recordings, once.
- [ ] No Open is refused for memory or for the sample rate, on the console, with
      a session made on the console.
- [ ] A session that cannot be converted for memory opens at its own rate, and
      the device's setting is kept.
