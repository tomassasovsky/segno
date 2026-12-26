---
title: "feat: auto loop detection trims a first take stopped a little late or early"
type: feat
date: 2026-12-20
issue: SEG-226
brainstorm: docs/brainstorm/2026-12-20-first-take-auto-trim-brainstorm-doc.md
---

## Trim a first take to the loop played - Standard

## Overview

The owner chose approach B on 2026-12-20: when the player closes a free first
take, the press snaps to the take's own beat. While the take records, the
analysis worker fits a beat grid to the take's onsets. At the press, the audio
thread reads that grid. Then:

- A press shortly after a beat line closes the loop on that line.
- A press shortly before one keeps recording to it.
- Any other press, or a take with no clear beat, closes where it was pressed,
  as today.

One Undo returns the take as pressed. The setting is Auto loop detection, on
Setup › Loop, on by default. Sheeran Looper and Loopy Pro use the same name
for the feature.

It ships as two pull requests:

1. **Engine.** The grid, the press decision, the close, the Undo entry, the
   engine switch (off in the engine until part 2 turns it on), and the
   repository's setter and trim stream. Nothing changes for the player yet.
2. **App.** The Auto loop detection block on Setup › Loop, saved as a device setting
   and on by default, and the notice on the track's column. Both are drawn
   ("The boards").

## Problem Statement / Motivation

Today the press sets the length of a free first take (`finalize_master`,
`len = t->record_pos`). A late press leaves a gap at the loop point, and an
early one cuts the last beat. Every later part is built on that length, and
the derived tempo is off with it. The Sheeran app's measured behaviour
(brainstorm, "Measured behaviour of the Sheeran app") shows the value and the
limits of fixing this: it fixes late presses up to about a beat, but never
lengthens an early press and fails on takes with no clear beat.

## Defaults the owner did not confirm

The owner answered only the direction. These are the brainstorm's proposed
values, and the plan builds them unless the plan review changes them:

- On by default, with the Auto loop detection setting on Setup › Loop.
- The window: the nearest whole beat, within a third of a beat of the press
  and no more than 300 ms either way. (Dropped on 2026-12-24; see the end of
  the "As built" notes.)
- A late press drops the audio past the beat line. The seam is crossfaded as
  today.
- Later layers, not in this plan: Free and Song tracks, moving the start to
  the first onset, and proposals after the take.

Also set here, not in the brainstorm: the switch is a device setting and is
not saved in a session. The trim is a
playing habit of the player, not part of a song.

## Proposed Solution

### Which takes

The same takes `le_analysis_wanted` (`engine_process.c`) already accepts: a
defining take in Multi, Sync or Band, with no tempo, tempo sync on, no length
preset and no external clock. In Free and Song mode, with a tempo set, or with
the switch off, nothing changes.

### The grid (worker, `engine_analysis.c`)

- `le_beat_tracker_step` (`le_aubio.c`) also returns whether aubio marked a
  beat in this hop, and the beat's position in the take's frames
  (`aubio_tempo_do`'s output and `aubio_tempo_get_last`). The take's frames
  are counted from its begin marker, so they are the same timeline as
  `record_pos`: the record offset does not move them.
- The worker keeps the take's beat times, up to a fixed cap allocated in
  `le_analysis_create`. After each new beat, it fits the period `T` with a
  least-squares line through the beat times against their beat numbers. It
  then publishes three atomics: `T` in frames (float bits), a confidence flag,
  and the take number the grid belongs to.
- The flag is set only when all of these hold:
  - aubio's confidence is at least `LE_ANALYSIS_EST_CONF`;
  - the fit holds at least 4 beats;
  - the line's residual is under a tenth of `T`;
  - the line's intercept is within a quarter of `T` of frame 0, because the
    take starts on its first beat (the sound trigger or the press);
  - the take holds at least two beats.

  A drone, silence or free-time playing never sets it.
- The bar choice after the close is unchanged and runs on the trimmed length.
  3- and 6-bar candidates, which the Sheeran measurements suggest, are not
  part of this plan (Non-goals).

### The press (audio thread, `engine_process.c`)

In the `LE_TRACK_RECORDING` press branch, before `request_master_finalize`:

1. If the switch is on, the take is analysed, and the grid is confident and
   belongs to this take, let `P = record_pos`, `k = round(P / T)` with
   `k >= 2`, and `G = round(k * T)`.
2. If `|P - G| <= min(T / 3, 300 ms)` and `G` fits the buffer
   (`G + F <= max_loop_frames`, with `F = seam_xfade_frames`):
   - **Late press (`G < P`).** The close goes ahead as today. The track keeps
     recording the `F` seam frames past the press, then finalizes at
     length `G` instead of `P`. The seam folds `[G, G + F)`, which is
     recorded already. The frames from `G` to the press are dropped.
     Playback goes on at the phase the take has passed `G` by, so the
     phrase the player started again carries on in time.
   - **Early press (`G > P`).** The track stays RECORDING until
     `record_pos` reaches `G`. Then the close runs as today
     (`request_master_finalize` at `G`, seam frames past `G`, playback from
     the phase they leave).
   - Both store `P` and `G` on the track for the Undo entry, save the head's
     first `F` frames per lane before the seam fold overwrites them (a
     buffer allocated with the track, so the callback allocates nothing),
     and count one trim on the track's snapshot.
3. Otherwise the press closes as today.

The phase after a trim must match how today's deferred close sets the phase
after its `F` seam frames (`finalize_master_xfade`, then
`trk_play_pos = 0` in `finalize_master`). The build reads that path first and
keeps one rule for both: the loop's phase at the finalize is the take's
frames past `G`.

While an early press waits (300 ms at most), the track shows RECORDING. Clear
drops the take, as it does any recording. Another Record or Stop press does
nothing new, because the close is already decided.

### The Undo entry (control thread, `engine_commands.c`)

The trim is one history entry above the take, built like a length edit
(#1168, `le_engine_edit_length`):

- When `le_engine_drain_events` sees a trimmed close, it builds the
  as-pressed image in a free slot: the frames `[0, P)` from the live slot,
  the saved head put back, and the seam `[P, P + F)` folded into it. Those
  frames are in the buffer, since recording ran to at least `P + F`. It does
  the same for the heard image's planes (#1713).
- It files an `LE_HIST_LENGTH` entry with that slot and length `P`, marked so
  that applying it derives the tempo again from its length, as a first take
  does (`sync_grid_to_loop`). A plain length edit keeps the tempo. The
  entry's Redo derives it again from `G`.
- The first Undo returns the take as pressed, with its tempo. The second
  Undo empties the track, as today. If no slot can be found, the trim
  stands and the entry is not filed. The snapshot says so, so the app does
  not offer an Undo the engine cannot do.

### The switch and the counter (API)

- `le_engine_set_take_snap(engine, enabled)` in `segno_engine_api.h`, stored
  like `le_engine_set_rec_dub`. The engine default is off.
- `le_track_snapshot.take_snaps`: the number of trimmed closes on the track,
  never reset, like `length_history_refusals`.
- Dart: `AudioEngine.setTakeSnap` (native and mock), the regenerated
  bindings, and `TrackSnapshot.takeSnaps`.
- `LooperRepository.setTakeSnap({required bool enabled})` and
  `Stream<TakeSnap> takeSnaps` (the channel, and whether Undo returns the
  press), raised when the counter grows, in
  the same snapshot pass as `lengthHistoryRefusals`.

### The app (part 2)

- `SettingsRepository.loadAutoLoopDetection` / `saveAutoLoopDetection`, key
  `looper.auto_loop_detection`, default `true`.
- `RecordSettings` loads it at start and applies it to the repository, as it
  does Rec/Dub. `RecordOptions.autoLoopDetection`, and
  `RecordOptionsCubit.setAutoLoopDetection`.
- Names: everything part 2 adds says auto loop detection. The engine and
  `LooperRepository` names from part 1 (`setTakeSnap`, `takeSnaps`) stay:
  they name what the engine does at the press.
- The setting's block and the notice, as below. l10n strings in English and
  Spanish.

This section was rewritten on 2026-12-22 for the redesign (SEG-227). The
Loop settings tabs and `loop_recording_page.dart` are gone.

#### The setting: a block on Setup › Loop

Setup › Loop is one page of blocks (`loop_settings_page.dart`, the SetupLoop
board). The new block is `LoopDetectionBlock` in
`lib/looper/view/loop_settings/loop_recording_blocks.dart`, beside
`LoopSecondPressBlock`:

- A `SetupBlock` with a two-option `SetupChoice<bool>` in a `LoopBlockFoot`.
  Every on/off setting on this page is drawn that way (Second Rec/Play press,
  When the tempo changes), and none uses `SetupSwitch`.
- Title "Auto loop detection" (`setupLoopDetectionTitle`), options "On" and
  "Off" (the shared `toggleOn` and `toggleOff`). The help is "Trims
  a first loop stopped a little early or late to the beat."
  (`setupLoopDetectionHelp`), on or off.
- While First loop length is Set, the recording stops by itself, so the
  choice is dimmed, as Pitch is when loops keep their speed. The help is then
  "Only with First loop length on Auto." (`setupLoopDetectionHelpSet`).
- It reads and writes `RecordOptionsCubit`. It is disabled while a take
  records (`watchLoopRecordingLocked`), as Second Rec/Play press is.
- It is on the defaults page only. The setting is for the whole device, so a
  track's own page does not show it.

**Place.** Every block stays where it ships. The new one takes the third
column of the last row, and Each track goes from three columns to two:

| Column 1 | Column 2 | Column 3 |
| --- | --- | --- |
| Move the tempo | (same block) | Bars and tempo |
| Or on the next note | When the tempo changes | Pitch |
| Each track | (same block) | Auto loop detection |

#### The notice: on the track's column

The Stage notices boards (SEG-230, #2137) set the rule: a message a track
caused shows on that track's column, in place of its meter, inside a dashed
white ring. When the column is not on screen, the band says it after the
track's name.

- `TrackNoticeKind.autoLoopDetected` and `autoLoopDetectedNoUndo` in
  `LooperNoticesCubit`, from the repository's `takeSnaps`.
- `_showLooperNotice` in `lib/app/view/app.dart` maps it to a `Notice` with a
  new `AppNoticeId.autoLoopDetected` and passes it to `NoticesCubit.showOnTrack`.
  `TrackNotice`, `TrackNoticeRing` and the band already draw the rest,
  including the fallback to the band.
- Tone: neutral, which is the rules' tone for an explanation or an offer to
  undo. It stays 4 s. It has no action button: Undo is on the pedal.
- Short cause "Auto loop detection", message "Loop trimmed to the beat",
  second line "Undo keeps your press" (`autoLoopDetectedOverline`,
  `autoLoopDetectedTitle`, `autoLoopDetectedBody`). It leads with the grey undo mark
  (`NoticeIcon.undo`).
- **The second line and the undo mark show only when Undo returns the
  press.** On Overdubs the trim has no Undo entry of its own (Undo peels the
  overdub, then empties the track), and the engine skips the entry when no
  slot or memory is free. The engine says which: `take_snap_undos` on the
  track's snapshot counts the trims whose entry was filed, and `take_snaps`
  now rises with it, once the entry is settled. The repository's
  `takeSnaps` carries both facts (`TakeSnap`: the channel and
  `undoKeepsPress`). The notice therefore comes a moment after the close.
- The band's time line sits on the band's bottom edge, as the boards draw it.
  It was drawn against the words for every passing message.
- Nothing is added to the 7-inch readout.

#### The boards

On the "Segno redesign designs" canvas, drawn 2026-12-22 from the SetupLoop,
NoticePassing and StageFirst boards:

| Board | Shows |
| --- | --- |
| [SetupLoopDetect](https://claude.ai/artifact/JkFpFAkcpv1DAbQGh6bZYb#artboard-SetupLoopDetect) | The page scrolled down, On chosen |
| [SetupLoopDetectOff](https://claude.ai/artifact/JkFpFAkcpv1DAbQGh6bZYb#artboard-SetupLoopDetectOff) | Off chosen |
| [SetupLoopDetectLocked](https://claude.ai/artifact/JkFpFAkcpv1DAbQGh6bZYb#artboard-SetupLoopDetectLocked) | Locked while a take records |
| [SetupLoopDetectSet](https://claude.ai/artifact/JkFpFAkcpv1DAbQGh6bZYb#artboard-SetupLoopDetectSet) | Dimmed while First loop length is Set |
| [NoticeDetect](https://claude.ai/artifact/JkFpFAkcpv1DAbQGh6bZYb#artboard-NoticeDetect) | The notice on its track, with the Undo line |
| [NoticeDetectDub](https://claude.ai/artifact/JkFpFAkcpv1DAbQGh6bZYb#artboard-NoticeDetectDub) | The same when the second press overdubs, without it |
| [NoticeDetectBand](https://claude.ai/artifact/JkFpFAkcpv1DAbQGh6bZYb#artboard-NoticeDetectBand) | The same in the band, for a track in the other bank |

The notice covers the meter for the first 4 s of the new loop. The bar
segments and the bars and layers line above it stay visible, as the boards draw
them. The owner chose this for every track message (2026-12-22).

In the Rings view the ring and its count stay whole and the message sits under
the ring
([NoticeDetectRings](https://claude.ai/artifact/JkFpFAkcpv1DAbQGh6bZYb#artboard-NoticeDetectRings),
[NoticePassingRings](https://claude.ai/artifact/JkFpFAkcpv1DAbQGh6bZYb#artboard-NoticePassingRings)).
The owner approved both boards for every track message (2026-12-23).

## Technical Considerations

- **Layers.** View → `RecordOptionsCubit` → `LooperRepository` /
  `SettingsRepository` → engine. No new client, no cubit imports another,
  and the view calls no repository outside `BlocProvider.create`.
- **Audio thread.** Three atomic loads and a few multiplies at the press.
  Saving the head copies `F` frames per lane (480 at 48 kHz) once per take.
  An early press records up to 300 ms more. No allocation, no wait.
- **Worker.** One least-squares update per detected beat: a few dozen
  operations. The beat array is allocated at create, sized for the longest
  take at 200 BPM.
- **Grid lag.** The worker publishes every 5 ms (`LE_ANALYSIS_PERIOD_NS`).
  `T` is fitted over many beats and changes little per beat, so a grid a few
  hops old moves `G` by a fraction of a millisecond per beat. A test checks
  that `G` read at the press and `G` from the full take differ by under a
  millisecond.
- **Session and render.** The loop is saved at `G`. The performance log
  already logs the length (`LE_PLOG_LOOP_LENGTH_LOCKED`) and a later
  length change (`LE_PLOG_LENGTH`). The build checks that the render replays
  a trimmed take and its Undo exactly (#1805's replay).
- **SEG-117.** Clear forgets the derived tempo, as today. The Undo entry
  derives it from `P`.

## Implementation Tasks

Part 1, engine (`Refs SEG-226`), in two stacked PRs. The engine's switch
is off until the app turns it on in part 2, so neither PR changes what a
player hears.

- `feat/first-take-snap-engine-p1`: tasks 1 to 3, 5 and 6.
- `feat/first-take-snap-engine-p2`: tasks 4 and 7.

Task 4 as built: the entry is filed once the take is settled and still
holds the recorded image. A close into rec/dub starts the overdub at once,
which writes the image, so that snap has no entry of its own: Undo peels the
overdub, then empties the track. Once another track has content the entry
is dropped (it re-clocks the rig to the press, which only a track alone
can do), and Undo empties the track as before. A saved Session keeps the entry as a plain
length edit, whose Undo the beat rule then refuses (and reports). Task 7 is
`src/test/bench/take_snap_replay.sh`.

Task 1 as built: aubio's beat tracker was not used. The worker finds onsets
in its own spectral-flux curve, timed to 32-frame energy bins, takes a
coarse beat from a comb over that curve, and fits a line through the
onsets (`le_analysis_fit_grid`).

Added 2026-12-24, after the owner's first try on the console: a repeating
pattern. A syncopated part has no even beat, or gives a wrong one (a dotted
note's), so the beat alone left such takes untrimmed and could trim one to
the wrong place. The worker now also scores the lengths near the take's head
by how well their half and quarters bring the same attacks back
(`le_analysis_pattern_line`). A clear pattern the beat does not agree with
replaces it: the take closes where the pattern ends, when the press is
within a third of a beat of it (the beat being the half, quarter and so on
nearest 120 BPM). A press within 35 ms of the pattern's end stands. With no
clear pattern, or one the beat agrees with, the beat decides as before.

Changed 2026-12-24 (owner: "Auto trim should not have the 0.3s limit"): the
press may be any distance from the loop's end. This replaces the windows
above and in the build steps. The nearest whole beat is taken with no window.
Far from the end the nearest beat is often not the end, so the pattern is
looked for first:

- The player has not played for 150 ms: the loop ends at the length, from the
  last note on, that repeats best without what comes after it. Only silence is
  dropped, so the usual score (0.4) is enough.
  The rest at its end is at most a third of the loop, so a long wait changes
  nothing, and one held note has no pattern.
- The player is still playing and no pattern ends within 300 ms of the head:
  the nearest length from two thirds of the take to a fifth more than it, with
  a score of 0.75, because this drops notes that were played.

A steady strum has no bar in its timing. When the player goes on past the end
of one, it can close on the nearest beat instead of the bar.


1. `le_aubio.c/.h`: the beat flag and position from the tracker step.
2. `engine_analysis.c/.h`: the beat times, the fit, the three atomics, and
   `le_analysis_grid(a, take, &period)` for the audio thread. A pure
   `le_analysis_fit_grid` exposed for tests, like `le_analysis_choose_bars`.
3. `engine_private.h`, `engine_process.c`: the switch, the decision at the
   press, the late and early close, the saved head, and the counter.
4. `engine_commands.c`: the as-pressed slot, the `LE_HIST_LENGTH` entry with
   its tempo mark, and its Undo and Redo.
5. `segno_engine_api.h`, then the ffigen bindings, `audio_engine.dart`,
   `native_audio_engine.dart`, `mock_audio_engine.dart`, and the snapshot
   field.
6. `looper_repository`: `setTakeSnap`, `takeSnaps`, and their tests.
7. A native replay tool under `src/test/` that runs raw first-take captures
   (#1805) through the engine offline and prints the press, `G`, and whether
   the trim applied. The captures stay out of the repository.

Part 2, app (`feat/auto-loop-detection`, `Closes SEG-226`), after part 1:

8. `settings_repository`: the key and its load and save.
9. `RecordSettings`, `RecordOptions`, `RecordOptionsCubit`: the setting.
10. `loop_recording_blocks.dart` and `loop_settings_page.dart`: the block and
    its place. `LooperNoticesCubit`, `app_notices.dart` and `app.dart`: the
    notice on the track's column. l10n.
11. Screenshot suites rendered and compared with the boards
    (`loop_settings_screenshots_test.dart`, `tracks_screenshots_test.dart`),
    with the images on the PR. The boards carried into Penpot, and a
    segno-design PR with the snapshot.

## Tests

Native (`test_engine_core.c`, next to the `test_analysis_*` tests):

- Synthetic clicked and plucked takes at 70, 95, 120, 140 and 180 BPM, in 4/4
  and 3/4, closed 50, 150 and 250 ms late and early. Each closes at the
  whole-beat length within 1 ms, derives the matching tempo, and plays on in
  phase, when the press is inside the window. A press outside it keeps its
  length: a third of a beat is 143 ms at 140 BPM and 111 ms at 180 BPM, so
  the 150 and 250 ms cases there keep their press.
- Kept as pressed: a 17-beat loop pressed on its beat, a 4-bars-and-an-eighth
  loop, a drone, silence, a take shorter than two beats, the switch off, a
  take with a tempo set, and Free and Song mode.
- A nonzero record offset gives the same `G`.
- Undo returns length `P` and the tempo from `P`, and the head matches an
  untrimmed close at `P` sample for sample. A second Undo empties the track.
  Redo returns `G`.
- Rec→Dub after a late and an early trim dubs from the right phase.
- Clear during an early press's wait drops the take.
- The press path neither allocates nor waits (the existing callback guard).
- `le_analysis_fit_grid` on beat lists with jitter, a missed beat and an
  extra beat.

Dart:

- `looper_repository`: `setTakeSnap` reaches the engine; `takeSnaps` raises
  once per counter step.
- Part 2: `settings_repository` default and round trip; `RecordSettings`
  applies the saved value at start; `RecordOptionsCubit.setAutoLoopDetection`
  (`blocTest`); `LooperNoticesCubit` says the notice; `app_test.dart` shows it
  on the track that trimmed, with the second line only when Undo returns the
  press; a widget test of the block, including disabled during a
  take and absent from a track's page; screenshots.

On the console, by the owner, before part 2 merges:

- A set of first takes (strummed guitar, a single-note riff, beatbox, a pad),
  each closed late, early and on time, captured raw with Auto loop detection
  Off (with it on, the capture logs the trimmed length as the close). The
  replay tool reports
  how far real presses land from the beat, which checks the window.
- Callback time and worker CPU during a take, by the method of #1724, before
  and after.

## Success Criteria

```success-criteria
GOAL: A free first take with a clear beat, closed within a third of a beat (at most 300 ms) late or early, plays as a whole number of beats from the press on, and one Undo returns it as pressed.

SUCCESS CRITERIA:
- Synthetic takes closed late or early inside the window close at the whole-beat length within 1 ms and play on in phase, and those outside it keep their press | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- Takes with no clear beat, odd-length loops pressed on their beat, and every take with the switch off keep the length they were pressed at | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- Undo after a trim gives the as-pressed length and tempo, a second Undo empties the track, and Redo gives the trim back | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- Auto loop detection is on by default, survives a restart, and Off on Setup › Loop stops trims | verify: /Users/Tomas/development/flutter/bin/flutter test test/looper packages/settings_repository packages/looper_repository
- A trim shows the notice once per trimmed take, on the track's column, or in the band when that column is not on screen | verify: /Users/Tomas/development/flutter/bin/flutter test test/looper test/app test/notices
- Analysis and lint are clean | verify: dart analyze && bloc lint lib test packages && dart run tool/check_no_widget_methods.dart
- Real takes on the console land as expected, and callback time does not grow | verify: manual 1. Record the take set on the console, each late, early and on time. 2. Run the replay tool on the captures and check each trim. 3. Compare callback time and worker CPU with the #1724 method.
- The block and the notice match their boards | verify: manual 1. Render the screenshot suites. 2. Compare Setup › Loop and the column and band notices with the boards.

NON-GOALS:
- Free and Song tracks, sound-triggered or not.
- Moving the start of the take to its first onset.
- Proposals after the take, or a manual trim panel.
- 3- and 6-bar candidates in the bar choice (a separate change to le_analysis_choose_bars).
- Snapping later takes in Sync or Band, which SEG-200's rounding already covers.

VERIFICATION COMMAND: bash packages/segno_engine/src/test/run_native_tests.sh && /Users/Tomas/development/flutter/bin/flutter test test/looper packages/settings_repository packages/looper_repository && dart analyze && bloc lint lib test packages && dart run tool/check_no_widget_methods.dart
```

## Success Metrics

- In the owner's take set, every late or early close within the window
  lands on the beat, and no take without a clear beat is moved.
- No new callback overrun on the console.

## Dependencies & Risks

- **The design.** Drawn on the redesign canvas ("The boards"). segno-design
  does not hold that canvas. Part 2 carries the boards into Penpot, with the
  snapshot PR.
- **The owner's take set (blocks part 2's merge).** Only real presses show
  whether a third of a beat is the right window. The Sheeran app snaps up to
  about a beat late; widening the window is a constant.
- **aubio's beat phase.** aubio's beats may sit a hop or two off the
  attacks. Only the period `T` is used for `G`, and the intercept check only
  gates confidence, so a constant offset does not move `G`. If the fit is too
  loose on real takes, the fallback is to fit `T` on the onset peaks
  (`odf`) near aubio's beats.
- **The Undo slot.** The as-pressed image needs a free history slot. When
  memory or slots run out, the trim stands without its Undo entry (Undo then
  empties the track). The test covers this.
- **Phase convention.** The build must match today's deferred close exactly,
  or a trimmed take would sit 10 ms off an untrimmed one. The test that plays
  on in phase checks this.

## References & Research

- Brainstorm: `docs/brainstorm/2026-12-20-first-take-auto-trim-brainstorm-doc.md` (#2122).
- Close path: `packages/segno_engine/src/core/engine_process.c`
  (`finalize_master`, `request_master_finalize`, `finalize_master_xfade`, the
  `LE_TRACK_RECORDING` press branch).
- Analysis: `packages/segno_engine/src/core/engine_analysis.c`,
  `le_aubio.c`.
- Length edit and its Undo: `engine_commands.c` (`le_engine_edit_length`,
  `le_length_history`), `engine_process.c` (`le_length_apply`), #1168.
- Counter pattern: `length_history_refusals` (snapshot, repository stream,
  `LooperNoticesCubit`).
- Switch pattern: Rec/Dub (`le_engine_set_rec_dub`, `RecordSettings`,
  `SettingsRepository.loadRecDub`).
- Prior art: Loopy Pro's First Loop pages, the Sheeran app's measured
  behaviour (brainstorm).
