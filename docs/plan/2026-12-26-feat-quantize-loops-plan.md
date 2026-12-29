---
title: "feat: Quantize, a recorded loop's notes move onto the beat"
type: feat
date: 2026-12-26
issue: SEG-306
status: approved 2026-12-26
---

# Quantize: a recorded loop's notes move onto the beat

## Context

The owner asked for loops whose notes sit on the beat even when they were
played a little early or late. The approved brainstorm is
`docs/brainstorm/2026-12-26-quantize-loops-brainstorm-doc.md`: a setting per
track (Off, 1/4, 1/8, 1/8 triplet, 1/16, 1/16 triplet, and an amount), the
original kept, each overdub pass corrected by itself, and a foot mode in
layout A. This plan settles its open questions from the code. Nothing has been
measured or built yet.

Three facts shape it:

- Transpose and Follow tempo already render a track in the background and swap
  the result in while it plays (`engine_cache.c`). Quantize joins that render.
- The engine keeps no overdub pass by itself. It adds each pass into the loop
  and keeps the loop as it was before, for Undo.
- Transpose already has a foot mode with the same track selection.

## Decided with the approval

1. **Song mode is dimmed too**, not only Free and tempo sync off. In both Free
   and Song each track runs on its own length, with no shared beat to snap to.
2. **Several hits nearest the same line move together** and keep their spacing.
   The loudest one lands on the line. The mock-up stacks them. This keeps
   strums and flams, and it also keeps sixteenths played over a 1/8 setting.
3. **Passes that can no longer be told apart are corrected as one**: sessions
   saved before this feature, and passes whose oldest Undo steps were dropped
   to free memory (SEG-300).
4. **After an Undo or a change of setting** there can be a short wait before the
   new version is heard. After a change of setting the old version plays on.
   After an Undo whose version is no longer kept, the loop plays as recorded.

## How it works

### Finding the hits and moving them

- Hits are found on the clean sound of the pass, all inputs added together, so
  effects do not confuse it and every input gets the same correction. The
  detector is the one in `engine_analysis.c` (`le_analysis_grid_hop`), taken
  out of its live worker so it can also run over a stored buffer.
- The lines divide the loop itself, as `le_grid_loop_subdiv_*` does, not the
  nominal BPM. They start again at each bar, or at the loop's start when it has
  no whole bars. Triplets are added for Quantize only, not to Record timing.
- The loop is treated as a circle: a note just before the first beat moves onto
  it across the loop point. A track set to play once does not wrap.
- The amount scales each move. A move is shortened where the sound between two
  hits would be stretched below 1/2 or above 2 times its length.
- A pass with no hits is left as played.
- The result is a list of points, from recorded time to heard time. Follow
  tempo scales the same list and Transpose adds its pitch, so one render does
  all three.

### Rendering

Each attack is copied unchanged and the sound between attacks is stretched.
Copying matters because the stretch library works in windows of 100 ms or more
and would soften the attacks. All of a track's inputs and their recorded
effects use the same points.

Part 1 compares two ways to stretch the middle: Signalsmith, which accepts a
changing ratio, and the simpler method of the existing pitch bridge
(`engine_bridge.h`). The owner listens and one is kept.

### Keeping the passes apart

The pass is worked out when it is needed, instead of being stored:

    pass = loop after it - decay x loop before it

- Both loops are already kept for Undo. The engine only has to remember where
  the pass wrote and which decay it used: one number per 64 samples, about 2%
  of one input's audio, plus the exact start and end.
- When two passes were merged, their decays multiply and the pair is corrected
  as one pass, so no case has to be refused.
- The corrected loop is built up in order: the corrected first take, then for
  each pass the decay and the corrected pass. The last result is kept, so a new
  pass costs one render. A change of setting renders all of them again.
- Multiply and Divide are applied to the corrected loop. A Bounce result is
  already corrected, so its track goes to Off, and Undo restores the setting.

### Overdubbing on a corrected loop

It is allowed. The player keeps hearing the corrected loop, with the new pass
as played until its own correction is ready:

    heard = loop now + decay since the render x (corrected - loop it was made from)

This costs the audio thread two more reads per input, only while a quantized
track is overdubbed or has a pass waiting. Tracks changed by Transpose or Follow tempo still
refuse an overdub, as today.

### Memory

Corrected loops in use follow SEG-300's free-memory rule instead of the 192 MB
limit on renders, so a track is not left uncorrected because that limit is
full. Old Undo steps are dropped first. **Part 3 needs SEG-300 Part 1 merged.**

### Name in the code

`loopQuantize` / `loop_quantize`. The older `quantize*` names mean Record
timing. Renaming them would conflict with many open PRs, so they stay.

## Parts

Each part is its own PR, `feat/quantize-loops-p<K>`, with `Refs SEG-306`. The
last one closes the issue.

**Part 1: the sound.** No app change.
- New `engine_quantize.{c,h}`: hits in a stored buffer, grouping, lines and
  points. Pure functions, shared later by live play, Bounce and stems.
- A render that follows the points, in both variants, and a bench
  `bench_quantize` that writes WAV files and times them.
- **Gate:** the owner listens to guitar, voice, bass and drums before and after,
  and picks one. On the console, a 30 s input must render in 1.5 s or less while
  the app plays (the limit already set for Transpose). If neither variant is
  good enough, stop here and return to the brainstorm's choice.

**Part 2: a take is corrected in the engine.**
- `segno_engine_api.h`: default and per-track setting, and an "as played"
  switch, with receipts like `le_engine_set_follow_tempo`. Snapshot: value in
  force, and as played / preparing / corrected.
- `engine_cache.c`, `engine_private.h`: the setting joins `le_wet_entry`,
  `le_wet_entry_key_matches_kind`, `le_src_entry_fits` and
  `le_cache_schedule_source`, which today skips a track with no pitch or length
  change. The old render plays until the new one is ready.
- `engine_process.c`: `le_src_pick`, `le_transpose_select` and the two places
  that hold back an effect print for a transposed track.

**Part 3: overdub passes.**
- Pass records written beside the mix in `engine_process.c` and
  `engine_heard.c`, filed when the pass retires (`le_dub_boundary`,
  `le_handle_retired`), and kept through Undo, Redo, Peel, Clear, Multiply,
  Divide and Bounce.
- The build-up render, the overdub formula above, and the memory rule.

**Part 4: saved audio sounds as heard.**
- Bounce and Save audio (`engine_render.c`: `le_render_src`,
  `le_render_lay_out`, `le_render_after_freeze`) use the same render.
- Performance stems (`perf_render.c`): the capture stores each corrected loop
  as it is swapped in, with the pass records, and the stem reads those. The
  `events.log` version goes up.

**Part 5: the setting through the app**, with no screen yet.
- Bindings (`tool/ffigen.dart`), `AudioEngine`, the mock and the four test
  fakes, then `looper_repository`, `settings_repository`, `PlaybackOptionsCubit`
  and `playback_settings.dart`, as Follow tempo does. `_InheritFamily` only
  holds a yes or no today, so it needs a value type with note value and amount.
- The next session format version: default, per-track settings, the as-played
  switch and the pass records, with a migration, a fixture and
  `docs/formats/session-bundle-format.md`.

**Part 6: the foot mode.** Layout A is approved. Preparing, no tempo and a take
in progress are not in the mock-up, so they are drawn there and approved first.
- New `foot_quantize.dart`, `foot_quantize_actions.dart`,
  `control_foot_quantize.dart`, `foot_quantize_view.dart`, copied in shape from
  the Transpose files. Lists to extend are the ones commit `878dd2fe1` touched.
- Different from Transpose: tracks at either end stay while the others step, a
  pressed track becomes the Rec/Play track, and the encoder sets the amount in
  5% steps (`ControlCubit.encoderTurned`, today special only for Mixer).
- An engine read for the hits' played and heard positions, for the note marks.
- `mode:quantize` for Custom pedals, CTRL and MIDI. No firmware change.

**Part 7: the setting on the console screen.** Drawn in an artifact and approved
first: next to Follow tempo and Pitch, as a default and per track. The track
board is a full 3 x 3 grid, so the drawing has to make room. Built in
`loop_playback_blocks.dart` and `loop_settings_page.dart`.

Parts 1 to 4 go in order. Part 5 can start after Part 2, except for the pass
records, which need Part 3. The two drawings can be made at any time.

## Verification

- **Hits and points** (native): early, late and across the loop point; triplets;
  3/4, 6/8 and 7/8; flams and strums; sixteenths over 1/8; a pad with no hits.
- **Render:** hits land within 2 ms of their line; attacks equal the source
  samples; the length never changes; no step at the loop point; two inputs stay
  aligned; amount 0% and Off are bit-identical to today.
- **Passes:** take plus passes rebuild the loop to float rounding, with decay
  changed mid-pass, merged laps, a punch-in during a fade, and sound past the
  loop's end. A tight pass stays tight under a loose one.
- **Overdub on a corrected loop:** no jump when a pass starts, ends or its
  correction lands. Random presses of Record, Stop, Undo, Redo, Peel, Clear,
  Multiply, Divide and Bounce, under the address and thread sanitizers.
- **Export:** Bounce, Save audio and stems match the live output.
- **Sessions:** a round trip sounds the same; an older session opens unchanged.
- **App:** cubit, dispatch and view tests beside the Transpose ones, plus
  screenshots in the PR.
- **Suites before each push:** `run_native_tests.sh`, the Flutter suite,
  `dart analyze`, `bloc lint lib test packages`, `check_no_widget_methods.dart`.
- **On the console:** render times, no late audio callbacks with eight tracks
  playing while renders land, and the owner playing with it.
