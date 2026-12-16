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
| Slicer step | 10 to 990 ms | exponential |
| Filter LFO, Pumper rate | 0.05 to 30 Hz | exponential |

- Pressing **Time** while on Note copies the length the note has at the current
  tempo and time signature (120 BPM with none), clamped to the range. Where a
  delay note is over a second, it copies the halved time that sounds. Pressing
  Time while already on Time does nothing.
- Pressing **Note** goes back to the note the entry still holds.
- A pedal or MIDI control can hold Note / Time and the new slider. Switched
  that way nothing is copied: Time plays the time last set, or until one is
  set the default note's length at 120 BPM.
- A control mapped to the note list keeps writing it while the effect is on
  Time. It is not heard, except on the Slicer, where the note also picks the
  straight or triplet version of the pattern.
- Below 10 Hz a speed shows two decimals. Harmonizer delays show whole ms; its
  voices are 17 ms late at the least, so 0 to 17 ms sound the same.
- The drawn pedal keeps its knobs: one knob stands for the note, the choice and
  the time.
- The Lo-Fi Rack's filter has no LFO, so it shows neither the buttons nor the
  slider.

Two things sound different in Time, and both are the effect's own nature:

- **The Pumper's recovery** is drawn for 120 BPM. At another tempo, pressing
  Time keeps the speed and changes the shape of the dip slightly.
- **The Slicer's long steps** go partly dry: the backwards patterns (`<`) from
  about 500 ms, ABcccc from 667 ms. A note that long does the same today.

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

The **delays** take the time directly. The mode delay runs its kernel at the
quarter note with a beat of exactly the time set
(`spb = round(ms * rate / 1000)`). The kernel's own free time is not used: it
is half of what its comment says and loses a frame on many times. The
Harmonizer's kernel takes ms already (`le_harm_delay_ms`).

The **cycle effects** take a position and a speed. In Time they get their own
instead of the song's:

- The cycle runs on the engine clock, as the Tremolo's and the Echo's do
  (`le_clock_lfo`). It does not stop or restart at a loop top, a tempo change
  or a switch-on. A new speed goes on from where the cycle is, then slides back
  to the clock within about two seconds.
- Those effects need whole cycles counted, which `le_clock_lfo` drops. So its
  count becomes a shared function that returns the cycles and the speed of the
  frame, and `le_clock_lfo` returns that function's fraction.
- The LPF runs at one cycle a beat. The Slicer stays on the entry's note, and
  the cycles are turned into that note's beats, so its pattern does not change.
  The Pumper stays at 120 BPM and takes the speed as its rate.

## Technical Considerations

- **Note must not change.** With the choice at 0 no new code runs past the
  branch, and the existing reference tests keep their expectations.
- **Loops are never printed with these effects** (`LE_FX_F_FREE_RUNNING`), so
  the loop cache needs no change.
- **Captures, bounces and exported plugins** already carry the engine clock for
  the Tremolo, so the cycle renders where it was heard with nothing new logged.
- **Segno-only controls.** `FxModuleBuild.params` holds preset keys, and saved
  chains are recognised by them (`fxLegacyEntryVariant`). The new parameters
  are not preset keys, so `FxModuleBuild` gets a `times` map from the note's
  parameter to its choice. The time is always the parameter after the choice.
  `exposed` lists both after the note.
- **What the editors list.** `fxEntryControls` lists all three, so bindings see
  them. `fxEditorControls` gives the editors one row for the three. The
  single-effect editor calls it too, which it does not today.
- **The copy** is one pure function in `looper_repository` beside
  `fxEntryWithSettings`, with one table of note lengths. It takes the entry, the
  BPM and the time signature: the engine's quarter runs at `bpm * 4 / den`, and
  the Pumper's Bar is `num * 4 / den` quarters. The view passes what
  `TempoCubit` holds. It writes the time before the choice, since each write
  reaches the engine on its own.
- **Exported plugins** show one control per parameter, so a plugin shows the
  list, the choice and the slider.
- **Audio thread cost** is one branch a frame in Note.

### The alternative: the cycle starts with the press

Asked of the owner with this plan. The Slicer's pattern and the Pumper's dip
would start at the switch-on instead of wherever the clock has them. It adds to
Phase 2:

- an anchor for each slot, cleared with the slot's state;
- the anchor of each running cycle logged when a capture is armed
  (`{owner, slot, cycles}`, events.log version 20), and kept by the render
  until the slot's state exists;
- lane and output switch-ons logged at the frame the callback applies them, not
  when the control thread sends them, since a free cycle would keep that error;
- a cycle offset in the exported plugins' state, with a new state version;
- a first dip for the Pumper at the press, which its kernel does not give.

It has no advantage beyond the press, and the rest of the plan does not depend
on it.

## Implementation Phases

### Phase 1: Time on the delays

- **Status:** Not started
- **Scope:** The Looper X delay and the Harmonizer's voice delays, with the
  shared pieces: the parameter rows, the rack model, the copy, the two-button
  control and its strings. Branch `feat/fx-time-setting-p1`, on top of
  https://github.com/tomassasovsky/segno/pull/2107.
- **Tasks:**
  1. Engine: the new rows, each time's default being its default note at 120
     BPM; the mode delay's beat from the time; `le_harm_delay_ms` returns the
     time in Time, snapped to whole ms.
  2. Dart tables: `track_effect.dart`, `FxModuleBuild.times`, `exposed`,
     `fxEntryControls`.
  3. The copy function, with both kinds' note lengths.
  4. The editors' one row: the existing choice buttons, then the list or the
     existing slider, under one label. Both editors use it through
     `fxEditorControls`.
  5. One knob on the drawn pedals: `fxStompKnobs` gets the note, or the time
     while on Time, and never the choice.
  6. Strings (en, es), the plugins' value texts, faces and `daw_export` table,
     and `fx_factory_settings.inc`, all regenerated.
  7. Penpot: the rack's delay and Harmonizer, with a `c/` note saying why two
     buttons and not one, and the paired segno-design PR.
- **Files touched:** `packages/segno_engine/src/core/engine_fx.c`,
  `packages/segno_engine/src/core/segno_engine_api.h`,
  `packages/segno_engine/lib/src/track_effect.dart`,
  `packages/looper_repository/lib/src/models/fx_module_build.dart`,
  `lib/looper/model/fx_editor_controls.dart`, `lib/looper/model/fx_art.dart`,
  `lib/looper/view/fx/stomp/fx_stomp_face.dart`,
  `lib/looper/view/fx/fx_editor_parts.dart`,
  `lib/looper/view/fx/fx_rack_editor.dart`,
  `lib/looper/view/fx/fx_effect_editor.dart`, `lib/l10n/`,
  `packages/segno_engine/vst3/`, `packages/daw_export/lib/`, and their tests
- **Acceptance criteria:** Both delays hold a set time through a tempo change
  and with no tempo. Note is unchanged. A saved chain loads on Note.
- **Validation:** `bash packages/segno_engine/src/test/run_native_tests.sh`

### Phase 2: Time on the filter, the Pumper and the Slicer

- **Status:** Not started
- **Scope:** The cycle count and its use by the three effects. Branch
  `feat/fx-time-setting-p2`, stacked on Phase 1.
- **Tasks:**
  1. Engine: the shared cycle count out of `le_clock_lfo`; the rows; each
     kernel's position and speed in Time. Time runs with no usable tempo, where
     Note passes the input. Seeding a Pumper for a render uses its own cycle.
  2. Dart tables, `times` for the three builds, the copy's note lengths, Bar
     and the 1/4T step (4/3 of a beat in the kernel) among them, and the Hz
     text. The Lo-Fi Rack's filter gets no `times`.
  3. The one knob on the three pedals.
  4. Strings, plugin files and factory settings regenerated; Penpot and the
     paired segno-design PR.
- **Files touched:** `packages/segno_engine/src/core/engine_fx.c`,
  `packages/segno_engine/src/core/engine_private.h`,
  `packages/segno_engine/lib/src/track_effect.dart`,
  `packages/looper_repository/lib/src/models/fx_module_build.dart`,
  `lib/looper/model/fx_labels.dart`, `lib/looper/model/fx_art.dart`,
  `lib/l10n/`,
  `packages/segno_engine/vst3/`, `packages/daw_export/lib/`, and their tests
- **Acceptance criteria:** The three effects run at a set speed whatever the
  tempo, keep the pattern they had on Note, and a capture armed while one runs
  renders what was heard.
- **Validation:** `bash packages/segno_engine/src/test/run_native_tests.sh`

## Success Criteria

`<flutter>` is the absolute path in `docs/PROGRESS.md`, "How to build / test".

```success-criteria
GOAL: Each of the six note-value times can be set in ms or Hz instead, and an effect left on Note sounds exactly as before.

SUCCESS CRITERIA:
- Note gives the same output as before for all five kinds (the existing reference tests, expectations unchanged) | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- In Time, a tempo change during playback and no tempo at all give the same output as a steady tempo, sample for sample, for all five kinds | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- In Time at a note's exact length, the delay and the Harmonizer equal their Note output; the Slicer equals its Note output on every pattern and step, and the Pumper at 120 BPM, from the same position; the LFO matches to -100 dB | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- A delay set to 1, 300 and 1000 ms echoes after exactly that time at 44.1, 48 and 96 kHz, to one frame | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- The Slicer plays no dry slice at 10 ms in any pattern, nor at 990 ms in the patterns that reach back one step | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- Moving the slider mid-cycle does not jump the cycle | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- A capture armed while a cycle runs renders the same as the live output | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- Every exported plugin matches the engine's offline render | verify: bash packages/segno_engine/vst3/test/run_null_test.sh
- A chain saved before this change loads on Note with its rack's variant; a chain saved on Time loads on Time | verify: (cd packages/looper_repository && <flutter> test)
- Pressing Time writes the note's length at the tempo, at 120 BPM without one, in 6/8 and with Bar in 3/4, clamped, with a long delay note halved as it sounds; on Time it writes nothing | verify: (cd packages/looper_repository && <flutter> test)
- Both editors show one row with Note and Time, and the list or the slider under them; bindings list all three controls; each pedal keeps the knobs it has today | verify: <flutter> test test/looper test/control test/l10n test/vst3_faces
- Static checks are clean | verify: dart analyze . && dart run tool/check_no_widget_methods.dart
- The screens match the Penpot file | verify: manual 1. Delete test/screenshots/goldens and render the screenshot suite. 2. Compare the rack and the single-effect editor with the Penpot boards.
- It plays right on the console | verify: manual 1. With no loop, set the delay to 300 ms and play. 2. Set a tempo and change it: the delay stays. 3. Put the Slicer on Time at 200 ms: the cuts stay even through a tempo change. 4. Drag the filter's speed while it sweeps: no click.

NON-GOALS:
- A tap button for the time
- A cycle that restarts with the press, unless the owner picks it (above)
- ms and Hz in the pedal and MIDI range editors, which show percentages for every effect today: a follow-up
- Longer times than the ranges above, which the effects' lines do not hold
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
- **The Slicer's and the Pumper's kernels count frames** to their next point,
  and count again when the position leaves its line. While a speed change slides
  back to the clock, they are given the sliding speed, so they do not count
  again every block. This is the part most likely to need care.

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
