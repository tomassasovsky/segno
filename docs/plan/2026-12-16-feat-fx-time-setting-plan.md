---
title: "feat: set the tempo-locked effects by time"
type: feat
date: 2026-12-16
issue: SEG-218
brainstorm: docs/brainstorm/2026-12-16-fx-time-setting-brainstorm-doc.md
---

## Set the tempo-locked effects by time - Standard

## Overview

The Looper X delay, the Harmonizer's two voice delays, the low-pass filter's
LFO, the Pumper and the Slicer take their time only as a note value. Each of
these six settings gets two buttons, **Note** and **Time**. Note is today's
list and stays the default. Time is a slider in ms or Hz that the tempo does
not move.

It ships as two pull requests, one per phase below: the delays, then the three
effects that run on a cycle.

## Problem Statement / Motivation

With no loop and no tempo these effects run at 120 BPM and cannot be set to
anything else in real units. A tempo change moves them. An exact time, as on a
pedal, cannot be entered. The owner asked for all three (2026-12-16).

## Proposed Solution

### What the player sees

Screen A of the brainstorm, the owner's choice. The setting keeps its name.
Under it are two full-size buttons, Note and Time, and under those the note
list or a full-width slider with its value on the label line.

| Setting | Time range | Curve |
| --- | --- | --- |
| Delay time | 1 to 1000 ms | exponential |
| Harmonizer voice 1 and 2 delay | 0 to 2000 ms | linear |
| Slicer step | 10 to 1000 ms | exponential |
| Filter LFO, Pumper rate | 0.05 to 30 Hz | exponential |

- Pressing **Time** copies the length the note has at the current tempo (120
  BPM with none), clamped to the range. Where a delay note is over a second,
  it copies the halved time that sounds. It copies on every press.
- Pressing **Note** goes back to the note the entry still holds.
- A pedal or MIDI control can hold Note / Time and the new slider. Switched
  that way nothing is copied: Time plays the time last set. A control mapped to
  the note list keeps writing it, unheard, while the effect is on Time.
- The Lo-Fi Rack's filter has no LFO, so it shows neither the buttons nor the
  slider.

### What the engine does

Each setting adds two parameters at the end of its kind's table: the choice
(`*_time_mode`, position 0 is Note, default 0) and the time. A saved entry is
shorter than the new table, so it reads as Note.

| Kind | Rows today | New rows |
| --- | --- | --- |
| Mode delay | 9 | 11 |
| Harmonizer | 27 | 31 (two per voice; the limit is 32) |
| LPF | 4 | 6 |
| Pumper | 2 | 4 |
| Slicer | 3 | 5 |

The **delays** take the time directly. The mode delay's kernel has an unsynced
setting that no rack uses (`le_lx_set_time`); the Harmonizer's takes ms already
(`le_harm_delay_ms`).

The **cycle effects** take a position and a speed. In Time they get their own
instead of the song's:

- A slot counts its cycles from the frame it starts on:
  `cycles = cycles at the anchor + frames since it * Hz / sample rate`. A new
  speed moves the anchor, so the cycle goes on from where it is.
- The anchor lives in the slot's own state (`le_fx_rhythm`, `le_fx_lpf`),
  which switching on clears. So switching on starts a cycle, and so does
  pressing Time. A loop top does not.
- Each kernel runs at a fixed note and reads the cycles as its beat: the LPF at
  one cycle a beat, the Slicer at one step a beat. The Pumper stays at 120 BPM
  and takes the speed as its rate, because its attack and release follow the
  BPM.

## Technical Considerations

- **Note must not change.** With the choice at 0 no new code runs past the
  branch, and the existing reference tests keep their expectations.
- **Loops are never printed with these effects** (`LE_FX_F_FREE_RUNNING`), so
  the loop cache needs no change.
- **Captures.** A capture replays switch-ons and settings at their frames, so a
  cycle that starts during it is right already. One already running when the
  capture is armed needs its anchor: the engine logs it at arm (events.log
  version 20, beside `LE_PLOG_FX_TEMPO`), and the render starts from it.
- **Bounces** start a cycle at 0, as a fresh chain does.
- **Segno-only controls.** `FxModuleBuild.params` holds preset keys, and saved
  chains are recognised by them (`fxLegacyEntryVariant`). The new parameters
  are not preset keys, so `FxModuleBuild` gets a `times` map: the note's
  parameter to its choice and its time. `exposed` lists both after the note.
- **What the editors list.** `fxEntryControls` lists all three, so bindings see
  them. `fxEditorControls` gives the editors one row for the three. The
  single-effect editor calls it too, which it does not today.
- **The copy is arithmetic over the entry and the tempo.** It is a pure function in
  `looper_repository` beside `fxEntryWithSettings`. The view passes it the
  tempo `TempoCubit` holds and writes both parameters through `FxEdits`.
- **Exported plugins** show one control per parameter, so a plugin shows the
  list, the choice and the slider.
- **Audio thread cost** is one branch a frame in Note, and one multiply and add
  in Time.

## Implementation Phases

### Phase 1: Time on the delays

- **Status:** Not started
- **Scope:** The Looper X delay and the Harmonizer's voice delays, with the
  shared pieces: the parameter rows, the rack model, the copy, the two-button
  control and its strings. Branch `feat/fx-time-setting-p1`, on top of
  https://github.com/tomassasovsky/segno/pull/2107.
- **Tasks:**
  1. Engine: the new rows; the mode delay sets `LE_LX_DLY_SYNC` and
     `LE_LX_DLY_TIME` from them, inverting the kernel's `1 + 3999 t^2` ms; the
     Harmonizer's `le_harm_delay_ms` returns the time in Time mode. Check that
     1000 ms is not halved by the ring (`d->wrap`); if it is, the range ends at
     the longest time that is not.
  2. Dart tables: `track_effect.dart`, `FxModuleBuild.times`, `exposed`,
     `fxEntryControls`.
  3. The copy function, with the note lengths the two kinds use.
  4. `FxNoteTimeControl` in `fx_editor_parts.dart`, and its use in both
     editors through `fxEditorControls`.
  5. The pedal's Time knob shows the time while the entry is on Time.
  6. Strings (en, es), the plugins' value texts, faces and `daw_export` table,
     and `fx_factory_settings.inc`, all regenerated.
  7. Penpot: the rack's delay and Harmonizer, with a `c/` note saying why two
     buttons and not one, and the paired segno-design PR.
- **Files touched:** `packages/segno_engine/src/core/engine_fx.c`,
  `packages/segno_engine/src/core/segno_engine_api.h`,
  `packages/segno_engine/lib/src/track_effect.dart`,
  `packages/looper_repository/lib/src/models/fx_module_build.dart`,
  `lib/looper/model/fx_editor_controls.dart`, `lib/looper/model/fx_art.dart`,
  `lib/looper/view/fx/fx_editor_parts.dart`,
  `lib/looper/view/fx/fx_rack_editor.dart`,
  `lib/looper/view/fx/fx_effect_editor.dart`, `lib/l10n/`,
  `packages/segno_engine/vst3/`, `packages/daw_export/lib/`, and their tests
- **Acceptance criteria:** Both delays hold a set time through a tempo change
  and with no tempo. Note is unchanged. A saved chain loads on Note.
- **Validation:** `bash packages/segno_engine/src/test/run_native_tests.sh`

### Phase 2: Time on the filter, the Pumper and the Slicer

- **Status:** Not started
- **Scope:** The free cycle, its use by the three effects, and the captures'
  log. Branch `feat/fx-time-setting-p2`, stacked on Phase 1.
- **Tasks:**
  1. Engine: the cycle counter (`le_fx_free`) in `le_fx_rhythm` and
     `le_fx_lpf`; the rows; each kernel's position and speed in Time. Time runs
     with no usable tempo, where Note passes the input.
  2. Captures: log each running cycle's anchor at arm; read it in
     `perf_render.c`. `le_fx_pumper_seed_settled` starts a free Pumper at its
     anchor.
  3. Dart tables, `times` for the three builds, and the copy's note lengths.
     The Lo-Fi Rack's filter gets no `times`.
  4. Strings, plugin files and factory settings regenerated; Penpot and the
     paired segno-design PR.
- **Files touched:** `packages/segno_engine/src/core/engine_fx.c`,
  `packages/segno_engine/src/core/engine_private.h`,
  `packages/segno_engine/src/core/engine_process.c`,
  `packages/segno_engine/src/core/perf_log_ring.h`,
  `packages/segno_engine/src/core/lockfree_ring.h`,
  `packages/segno_engine/src/core/perf_drain.c`,
  `packages/segno_engine/src/core/perf_render.c`,
  `packages/segno_engine/lib/src/track_effect.dart`,
  `packages/looper_repository/lib/src/models/fx_module_build.dart`, `lib/l10n/`,
  `packages/segno_engine/vst3/`, `packages/daw_export/lib/`, and their tests
- **Acceptance criteria:** The three effects run at a set speed whatever the
  tempo, start their cycle at switch-on, and a capture armed while one runs
  renders what was heard.
- **Validation:** `bash packages/segno_engine/src/test/run_native_tests.sh`

## Success Criteria

`<flutter>` is the absolute path in `docs/PROGRESS.md`, "How to build / test".

```success-criteria
GOAL: Each of the six note-value times can be set in ms or Hz instead, and an effect left on Note sounds exactly as before.

SUCCESS CRITERIA:
- Note gives the same output as before for all five kinds (the existing reference tests, expectations unchanged) | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- In Time, a tempo change during playback and no tempo at all give the same output as a steady tempo, sample for sample, for all five kinds | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- In Time at a note's exact length, the delay and the Harmonizer match their Note output; the LFO, Pumper and Slicer match theirs from a switch-on at beat 0 | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- Each end of every range is played as shown (no halved delay, no dry Slicer pattern at 10 ms) | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- Switching on starts a cycle at 0, and moving the slider mid-cycle does not jump the cycle | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- A capture armed while a cycle runs renders the same as the live output | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- Every exported plugin matches the engine's offline render | verify: bash packages/segno_engine/vst3/test/run_null_test.sh
- A chain saved before this change loads on Note with its rack's variant; a chain saved on Time loads on Time | verify: (cd packages/looper_repository && <flutter> test)
- Pressing Time writes the note's length at the tempo, at 120 BPM without one, clamped, with a long delay note halved as it sounds | verify: (cd packages/looper_repository && <flutter> test)
- Both editors show one row with Note and Time, and the list or the slider under them; bindings list all three controls | verify: <flutter> test test/looper test/control test/l10n test/vst3_faces
- Static checks are clean | verify: dart analyze . && dart run tool/check_no_widget_methods.dart
- The screens match the Penpot file | verify: manual 1. Delete test/screenshots/goldens and render the screenshot suite. 2. Compare the rack and the single-effect editor with the Penpot boards.
- It plays right on the console | verify: manual 1. With no loop, set the delay to 300 ms and play. 2. Set a tempo and change it: the delay stays. 3. Put the Slicer on Time and switch it on from a pedal: the pattern starts with the press. 4. Drag the filter's speed while it sweeps: no click.

NON-GOALS:
- A tap button for the time
- A switch for what restarts a cycle
- Times over one second on the delay, or over two on the Harmonizer
- Time on the plain Delay, Echo, Tremolo, Chorus and Mod, which are free of the tempo already

VERIFICATION COMMAND: bash packages/segno_engine/src/test/run_native_tests.sh && bash packages/segno_engine/vst3/test/run_null_test.sh && (cd packages/looper_repository && <flutter> test) && <flutter> test test/looper test/control test/l10n test/vst3_faces && dart analyze . && dart run tool/check_no_widget_methods.dart
```

## Success Metrics

The owner can play each effect at a set time on the console with no loop, and
hears no change in an existing chain.

## Dependencies & Risks

- **Depends on** https://github.com/tomassasovsky/segno/pull/2107, which frees
  the Harmonizer's 28th parameter. Without it the four new rows reach the limit
  of 32 exactly.
- **The Harmonizer is then at 31 of 32 parameters.** A later control for it
  needs a wider table first.
- **The Slicer past about 666 ms** plays some slices dry in patterns that reach
  back more than one step, as a quarter note under 90 BPM does today.
- **The Pumper's shape** follows the BPM. Holding it at 120 is right by the
  kernel's arithmetic and still has to be proved by the match at 120 BPM.

## References & Research

- The beat: `packages/segno_engine/src/core/engine_fx.c:2533`
- Pumper, Slicer, mode delay: `engine_fx.c:2685`, `engine_fx.c:2740`,
  `engine_fx.c:2845`
- LPF: `engine_fx.c:5687`; Harmonizer: `engine_fx.c:6295`
- The delay's unsynced time: `engine_fx_lx_delay.c:145`
- The chains' tempo and its log: `engine_process.c:1290`,
  `perf_render.c:2530`
- The rack model: `packages/looper_repository/lib/src/models/fx_module_build.dart:960`
- The instrument editors' note list and Hz slider: `lib/instruments/`
- Products compared: see the brainstorm
