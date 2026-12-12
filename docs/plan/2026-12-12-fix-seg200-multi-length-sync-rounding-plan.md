---
issue: SEG-200
brainstorm: docs/brainstorm/2026-12-12-seg200-multi-length-sync-rounding-brainstorm-doc.md
status: awaiting owner approval
---

## SEG-200 Multi tracks are all one length, and Sync rounds a take down - Standard

## Overview

Segno's looper modes are meant to match the Looper X:

- **Multi:** every track is one loop long.
- **Sync and Band:** a later take snaps to ½, 1, 2 or 4 primary loops. It rounds down unless the take reached 7/8 of the next length.
- **No Later tracks setting and no per-track loop multiples.** On the Looper X the mode decides a track's length.

The work ships as three stacked PRs under SEG-200. Each PR leaves a working product.

## Problem Statement / Motivation

The owner reported two faults on the installed console:

- In Multi, a later take can be 2 or 4 loops long. It is rounded up to a multiple, or taken from Later tracks or a per-track setting. So Multi tracks are not one length.
- In Sync, a take goes to whichever allowed length is nearest on a log scale. A take of 1.5 loops becomes 2, which adds silence the player never played.

PR #2075 was reverted. Draft PR #2076 was built without a brainstorm, a plan or a code review. This plan replaces both.

## Proposed Solution

### Part 1: the rules in the engine (PR #2076, `fix/multi-equal-length-sync-round-down`)

#2076 already holds:
- the revert of #2075;
- Multi at ×1 (`le_effective_multiple`, `engine_private.h`);
- the 7/8 round-down (`le_sync_ratio_pow`, `engine_process.c`);
- the reworked native and app tests.

Still to add:

1. **Drop ¼.** `le_sync_ratio_pow` returns at least -1, so a take under 0.875 loops snaps to ½. Also:
   - Remove the ¼ branch from `le_restore_multiple_or_divisor`, the divisor-4 handling and the doc comments in `segno_engine_api.h` that name the quarter. Divisor 4 becomes invalid everywhere.
   - `test_sync_take_rounds_down_unless_near_the_next` gains rows for 0.2 → ½, 0.6 → ½, 0.875 → 1, 1.74 → 1, 1.75 → 2, 3.49 → 2 and 3.5 → 4.
   - Any test that records a ¼ division moves to ½.
2. **The mode gate and the session commit follow the same rules.** The decision is D3 below.
   - In Multi, every populated track must have the base span. Today any whole multiple of the shortest track is accepted.
   - In Sync and Band, every populated track must be ½, 1, 2 or 4 primary spans.
   - `le_engine_looper_mode_gate` and `le_engine_commit_session` (`engine_commands.c`) both apply this. An unfit set is refused with `LE_MODE_GATE_SPANS`, as the API already documents: "No take is trimmed, repeated, stretched or padded to fit."
3. **PR title, body and PROGRESS.md row name SEG-200.** The body says `Refs SEG-200`, because part 3 closes the issue.

### Part 2: the DAW export of an armed Sync take (`fix/multi-equal-length-sync-round-down-p2`)

`le_plog_push(e, frame, RECORD_START)` (`engine_process.c` ~2977) logs a quantized fire at the frame whose tick fires it, but recording begins one frame later. `le_pr_record_end_phase` (`perf_render.c` ~1395) takes `start_frame` from that log entry. For a take of k > 1 loops that starts exactly on a loop top, the export therefore rotates the take by one base loop.

1. Write a failing test first: a Sync version of `test_perf_render_fresh_multiloop_second_track_phase` (deleted in #2076). It records a second track of 2 loops armed for the top, exports, and compares the offline stem with the live output.
2. Log RECORD_START at the frame recording actually begins. The single log site serves both immediate presses and deferred fires, so the fix goes in the deferred-fire path. The renderer's phase maths is not changed. The test must pass with the stamp fixed and with no renderer change.
3. Confirm an immediate press still logs at its buffer frame. The existing perf render tests cover this.

### Part 3: remove Later tracks and the per-track multiples (`refactor/remove-later-tracks-p3`)

After part 1 the multiples are no longer read in any mode. Remove them at every layer. No compatibility layer is kept (AGENTS.md).

- **Engine** (`segno_engine_api.h`, `engine.c`, `engine_commands.c`, `engine_private.h`):
  - delete `le_engine_set_track_multiple`, `le_engine_set_default_multiple`, `default_multiple` and `target_multiple`;
  - `le_effective_multiple` becomes "1 in Multi, Auto otherwise", or disappears into its callers if that is simpler;
  - regenerate the FFI (`dart run ffigen --config ffigen.yaml`);
  - update `audio_engine.dart`, `native_audio_engine.dart` and `mock_audio_engine.dart`.
- **looper_repository**: delete the multiple setters and their state (`looper_repository.dart`, `session_rig.dart`, `transport_state.dart`) and their fakes and tests.
- **session_repository**:
  - remove `defaultMultiple` and any per-track multiple from `Session` (`session.dart`);
  - bump the format version;
  - an older bundle is read without those fields, and no value is carried over;
  - update `session_migration.dart` to drop the fields rather than map them.
- **settings_repository**: remove the stored Later tracks value.
- **App**:
  - remove the Later tracks row and its note from `lib/looper/view/loop_settings/loop_recording_page.dart`;
  - remove the multiples from `record_options.dart`, `record_options_cubit.dart`, `record_settings.dart`, `session_mapping.dart` and `audio_bootstrap.dart`;
  - update their tests and the `loop_settings` screenshot test.
- **Design**: in Penpot, remove the Later tracks row from the Recording page frame and add a `c/` note giving the reason. Open a segno-design snapshot PR and link it both ways.
- **PR images**: attach Recording page screenshots from before and after with `gh --attach`.

## Decisions

- **D1 Multi = ×1, enforced in the engine.** From the brainstorm.
- **D2 Sync rounds down unless the take reached 7/8 of the next length; allowed lengths are ½, 1, 2 and 4.** From the brainstorm and the owner's "Drop ¼".
- **D3 Old sessions that do not fit the rules are refused, not changed. Needs the owner's approval.**
  - The owner asked for "the same behaviour as the Looper X". On the Looper X such a session cannot exist.
  - The engine's documented gate already refuses an unfit take set and never trims, repeats or pads it. AGENTS.md also forbids migrations and compatibility layers.
  - So a Multi session with a ×2 track, or a Sync session with a ¼ track, fails to open with the mode-gate refusal notice, which names the mode.
  - The alternative I suggested in the session (cut a ×k Multi track to its first loop; double a ¼ track to ½) would need code that rewrites audio when a session opens. That is the migration AGENTS.md rules out.
  - **Risk:** sessions saved in Multi before this change may hold ×2 or ×4 tracks and will stop opening. If the owner wants them to open, the choice is between the rewrite above and opening them in Song or Free.
- **D4 The export fix is part of SEG-200 (owner).** The fix is in the log stamp, not in the renderer.
- **D5 Three stacked PRs.** Each one ships a working product. Part 3 is the largest and includes UI and design.

## Technical Considerations

- **Real-time safety.** Parts 1 and 2 change arithmetic and one log stamp on the audio thread. They add no allocation or lock. The Linux test of audio-thread page faults (`test_engine_rt_memory.h`) covers the audio-thread changes in CI.
- **One rule set.** Part 1 brings the mode gate and the session commit in line with the record path, so a rig that can be recorded and a rig that can be opened follow the same rules.
- **Layers.** Part 3 removes code at every layer. It adds nothing to cubits or views beyond deleting the row. The skips listed in the layer rules are not copied into new code.
- **Format.** Part 3 changes the session format. There is no backward compatibility to keep, so older bundles are read without the removed fields, and D3 decides whether their takes fit.

## Success Criteria

```success-criteria
GOAL: In Multi every track is one loop long; in Sync and Band a later take snaps down to ½, 1, 2 or 4 primary loops unless it reached 7/8 of the next; the DAW export of such takes matches what was heard; and there is no Later tracks setting or per-track multiple anywhere.

SUCCESS CRITERIA:
- A Multi take after the first auto-finishes after exactly one loop, whatever the old default or track multiple was set to | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- In Sync, takes of 0.2, 0.6, 0.875, 1.5, 1.74, 1.75, 3.49 and 3.5 loops snap to ½, ½, 1, 1, 1, 2, 2 and 4 | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- No take can become a ¼ division, and the mode gate refuses a rig that holds one | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- Switching to Multi, or committing a Multi session, is refused when a populated track is longer than the base span | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- An exported Sync second track of 2 loops, armed for the top, lines up sample for sample with the live output | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- The Recording page shows no Later tracks row, and no setting, session field or engine call for multiples exists | verify: /Users/Tomas/development/flutter-3.50/bin/flutter test test/looper test/session && ! grep -rnE "set_track_multiple|set_default_multiple|defaultMultiple|laterTracks" lib packages/*/lib packages/segno_engine/src/core
- Dart packages, analysis and lints are clean | verify: /Users/Tomas/development/flutter-3.50/bin/dart analyze && bloc lint lib test packages && /Users/Tomas/development/flutter-3.50/bin/dart run tool/check_no_widget_methods.dart
- On the console, four Multi takes of different played lengths all loop at the master length, and a Sync take of about 1.5 loops plays as 1 | verify: manual 1. Install the build. 2. In Multi, record a master, then three tracks stopped early and late. 3. Confirm each one loops with the master. 4. In Sync, record a primary, then a take of about 1.5 loops. 5. Confirm it plays as one loop.
- Recording page screenshots match the updated Penpot frame | verify: manual 1. Render `test/screenshots` with --update-goldens. 2. Compare the Recording page PNG with the Penpot frame.

NON-GOALS:
- Changing Song or Free lengths.
- Changing the first take's Track Length setting or the tempo derivation.
- Rewriting old sessions to fit the new rules (see D3).
- A time-based rounding tolerance (rejected in the brainstorm).

VERIFICATION COMMAND: bash packages/segno_engine/src/test/run_native_tests.sh && /Users/Tomas/development/flutter-3.50/bin/flutter test && /Users/Tomas/development/flutter-3.50/bin/dart analyze && bloc lint lib test packages && /Users/Tomas/development/flutter-3.50/bin/dart run tool/check_no_widget_methods.dart && ! grep -rnE "set_track_multiple|set_default_multiple|defaultMultiple|laterTracks" lib packages/*/lib packages/segno_engine/src/core
```

## Success Metrics

- The owner confirms on the console that Multi tracks stay one length and Sync rounds as expected.
- No further SEG issue about take lengths in Multi or Sync.

## Dependencies & Risks

- **D3 can lock old sessions out.** The owner approves D3 or picks another option before part 1 builds.
- **Order.** Part 2 reuses part 1's Sync test helper (`sync_record_at_loop_top`), and part 3 depends on part 1. The stack is p1 → p2 → p3.
- **Penpot access.** Part 3 needs a browser tab with the Penpot MCP plugin connected (AGENTS.md). Without one, part 3 waits on the owner.
- **The stamp fix touches every armed record.** Count-in, sound-triggered starts and quantized starts all share that path. The perf render tests for each must stay green.

## References & Research

- Looper X manual, transcribed: `docs/plan/2026-07-22-song-mode-spec.md` §1 ("Track length & quantize").
- Accepted behaviour: `docs/handoff/segno-app/accepted-behavior.md` §2.1.
- Mode gate contract: `packages/segno_engine/src/core/segno_engine_api.h` (looper mode section).
- Effective multiple: `packages/segno_engine/src/core/engine_private.h` (`le_effective_multiple`).
- Sync snap: `packages/segno_engine/src/core/engine_process.c` (`le_sync_ratio_pow`, `le_restore_multiple_or_divisor`).
- Export phase: `packages/segno_engine/src/core/perf_render.c` (`le_pr_record_end_phase`).
- Record-start log: `packages/segno_engine/src/core/engine_process.c` (`le_plog_push` … `LE_PLOG_RECORD_START`).
- PRs: #2075 (reverted), #2076 (part 1, draft), #2077 (bootstrap rule).
