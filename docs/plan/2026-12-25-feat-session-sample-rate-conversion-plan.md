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

It ships as two pull requests:

1. **Engine.** A sample-rate converter for loops, and its Dart call. Nothing
   changes for the player.
2. **Session.** Open converts, the first save keeps the original recordings,
   and the notice says what happened.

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
- **Q4. Not enough memory.** The Open is refused before the current session is
  touched, with today's notice and its Audio settings button. Detail: "Not
  enough memory to convert it. Set the device to 44.1 kHz."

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
- A save replaces the bundle. It keeps an original only when the manifest is of
  an older schema (`_originalManifests`).

## Part 1: the engine converts a loop

### The native call

```c
/* Converts one cycle of a loop, `in_frames` interleaved frames of `channels`
 * (1 or 2), to exactly `out_frames` frames. The input repeats: the frame
 * before the first is the last. */
LE_EXPORT int32_t le_resample_loop(const float* in, int32_t in_frames,
                                   int32_t channels, float* out,
                                   int32_t out_frames);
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
- The caller allocates the output. Before it does, it asks the engine whether
  that much memory can be used and still leave `LE_MEM_RESERVE_BYTES` for the
  loops and the system: the decoder's own check (`le_mem_allows`), exported.
- It uses no engine state and runs on a worker thread only.

### The Dart call

`AudioEngine.resampleLoop(Float32List samples, {required int channels,
required int frames})` returns the converted samples. It runs off the UI
isolate, as `filePeaks` does, and `MockAudioEngine` implements it. The session
repository already receives the engine, so it needs no new dependency.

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

## Part 2: Open converts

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
| Each clean and heard image | the mapped length, by `resampleLoop` |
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

### Order in `SessionRepository.open`

1. Read and check the manifest, then every recording (SEG-58), as today.
   Damaged audio is still reported against the original files.
2. Check the stored lengths against the mode, as today, on the original values.
3. Convert the images, at most three at a time, so one core stays free for the
   audio. Each source is released once its image is converted.
4. Return the converted bundle with the rate it was made for and the rate it
   came from.

All of this happens before the outgoing session is saved or stopped, so a
refusal changes nothing. `SessionCubit` compares the device's rate with the
bundle's again before it applies the rig, and refuses the Open if the rate
changed meanwhile.

`SessionSampleRateMismatch` goes. `SessionRateNotConverted` (session rate,
device rate) replaces it for Q4.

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
- The Library's refusal line and the stage notice use the text of Q4. Both
  languages. The two old strings go.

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
- Refused for memory: the current session still plays and is unchanged.
- Rate changed during the conversion: refused before anything is applied.
- The notice and the refusal, in the cubit and view tests, with a screenshot of
  each in the pull request.

## Check on the console

The time and memory of a large session are not known. Before Part 2 merges,
open a session with eight tracks of several layers, at 48 kHz from 44.1 kHz and
from 96 kHz, while the current session plays. Record how long the Open takes,
the lowest available memory, and the xruns. More than about 10 seconds needs a
progress display, which this plan does not include.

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
- [ ] A refused conversion leaves the current session playing.
