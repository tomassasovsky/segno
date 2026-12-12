---
issue: SEG-200
brainstorm: docs/brainstorm/2026-12-12-seg200-multi-length-sync-rounding-brainstorm-doc.md
status: approved by the owner 2026-12-12
---

## SEG-200 Multi tracks are all one length, and Sync rounds a take down - Standard

## Overview

Segno's looper modes are meant to match the Looper X:

- **Multi:** every track is one loop long.
- **Sync and Band:** a later take snaps to ½, 1, 2 or 4 primary loops. It rounds down unless the take reached 7/8 of the next length.
- **No Later tracks setting and no per-track loop multiple.** On the Looper X the mode decides a track's length.

The work ships as five PRs under SEG-200. Each one leaves a working product. Part 2 branches from master and runs alongside part 1. Parts 3 to 5 remove the setting from the top layer down (view → repository → engine), so every PR still compiles and runs.

## Problem Statement / Motivation

The owner reported two faults on the installed console:

- In Multi, a later take can be 2 or 4 loops long. It is rounded up to a multiple, or set by Later tracks or a per-track setting. So Multi tracks are not one length.
- In Sync, a take goes to the allowed length nearest on a log scale. A take of 1.5 loops becomes 2, which adds silence the player never played.

PR #2075 was reverted. Draft PR #2076 was built without a brainstorm, a plan or a code review. This plan replaces both.

## Proposed Solution

### Part 1: the rules in the engine
Branch `fix/multi-equal-length-sync-round-down`, PR #2076. The body says `Refs SEG-200`.

#2076 already holds:
- the revert of #2075;
- Multi at ×1 (`le_effective_multiple`, `engine_private.h:4017`);
- the 7/8 round-down (`le_sync_ratio_pow`, `engine_process.c` ~1975);
- reworked native and app tests.

To add:

1. **Drop ¼.**
   - `le_sync_ratio_pow` stops at p = -1, so a take under 0.875 loops snaps to ½. Its final `return -2` is the only source of ¼; `le_sync_choose_ratio`'s divisor loop follows from it.
   - Update its doc comment ("A take shorter than 7/32 of the primary is 1/4").
   - Delete the now-dead divisor-4 branch in `le_restore_multiple_or_divisor` (`engine_process.c:2084`).
   - Remove the quarter from the comments in `segno_engine_api.h` and `session.dart:297`.
2. **One span rule.** Change `le_mode_span_fits` (`engine_private.h:4201`) to:
   - Multi: `len == base`;
   - Sync and Band: `len` is base/2, base, 2×base or 4×base;
   - Song and Free: unchanged.

   Every caller follows this one predicate: the gate and its control-side check (`engine_commands.c:3047`, `:4434`, `:6512`, `:6515`, `:6632`), the session commit (`engine_session.c:675`), `engine_core.h:305` and `engine_process.c:860`.

   Also update the Multi base comment at `engine_private.h:4217` ("records longer takes as whole multiples"). It is no longer true.

   This newly refuses:
   - a Multi rig with a track longer than the shortest;
   - a Sync or Band rig with a ¼, ×3 or ×8 track.

   That covers the gate, session open and import. See D3.
3. **Tests.**
   - `test_sync_take_rounds_down_unless_near_the_next` covers 0.2 and 0.6 → ½, 0.875 → 1, 1.74 → 1, 1.75 → 2, 3.49 → 2 and 3.5 → 4.
   - Gate tests refuse Multi ×2, and Sync ¼, ×3 and ×8.
   - Tests that build a ¼ division move to ½.
4. **Tracking.** The PR title already ends `(SEG-200)`. Point the PROGRESS.md row and section at SEG-200.

### Part 2: the DAW export of an armed Sync take
Branch `fix/multi-equal-length-sync-round-down-p2`, from master. Only native code. The body says `Refs SEG-200`.

During #2076, a debug run of the render test of a fresh second track several loops long showed:
- the log stamped RECORD_START at frame 7 while the take's audio began at frame 8;
- the offline stem was rotated by one base loop against the live output.

The comment at the log site (`engine_process.c:2970`) says a deferred fire is stamped at its exact sample. The two disagree, so the test decides.

1. **Failing test first.** Restore the render test of a fresh second track several loops long (added in `e7d4db5f4`, #260), recording its second track in Sync as a 2-loop take armed for the top. Copy the `sync_record_at_loop_top` helper from #2076; part 2 does not depend on part 1.
   - Add a Multi one-loop take and an immediate press to the same test, so a stamp change cannot shift them.
   - The test must fail on master before any fix.
2. **Find the cause, then fix it.** Change only the frame RECORD_START is stamped at, or only the renderer's phase, whichever the test points to. Record the cause in the PR.
3. **Keep the other starts green.** Count-in, sound-triggered and quantized starts share the log site. Their perf render tests must stay green.

### Part 3: the app and the Recording page stop using the multiples
Branch `fix/multi-equal-length-sync-round-down-p3`, after part 1. The body says `Refs SEG-200`.

- Remove the Later tracks row and its note from `lib/looper/view/loop_settings/loop_recording_page.dart`.
- Remove the multiple fields and calls from:
  - `lib/looper/model/record_options.dart`
  - `lib/looper/cubit/record_options_cubit.dart`
  - `lib/looper/application/record_settings.dart`
  - `lib/session/session_mapping.dart`
  - `lib/app/audio_bootstrap.dart`
- Update their tests, and the screenshot tests that fake those calls.
- **Penpot:** remove the row from the Recording page frame, with a `c/` note giving the reason. Open a segno-design snapshot PR and link the two PRs both ways.
- **PR images:** before and after, attached with `gh --attach`.
- The repositories and the engine still expose the setters, but nothing calls them, so the product works.

### Part 4: repositories and the session format
Branch `fix/multi-equal-length-sync-round-down-p4`, after part 3. The body says `Refs SEG-200`.

- `looper_repository`: delete the multiple setters and their state (`looper_repository.dart`, `session_rig.dart`, `transport_state.dart`), and their fakes and tests.
- `session_repository`:
  - Remove only `Session.defaultMultiple` (`session.dart:988, 1102, 1289, 1420, 1501, 1563, 1632`) and its uses in `session_repository.dart` (192, 245, 358, 2630).
  - **Keep** the per-track `multiple` field (`session.dart:230-330`): it is the take's recorded length, and restore needs it.
  - Delete the `defaultMultiple` fill in `session_migration.dart:568`.
  - **No format version bump.** `fromJson` ignores keys it does not read, so a stored `defaultMultiple` is never read again. Bumping would require a new migration step, which AGENTS.md rules out.
  - Update the fixtures that carry the key, only where a test compares them byte for byte.
- `settings_repository`: remove the Later tracks key and the per-track `track_multiple.$channel` keys (`settings_repository.dart:920-928`).

### Part 5: the engine and the FFI
Branch `fix/multi-equal-length-sync-round-down-p5`, after part 4. The body says `Closes SEG-200`, and it removes the PROGRESS.md row.

- Delete:
  - `le_engine_set_track_multiple` and `le_engine_set_default_multiple`;
  - `default_multiple` and `target_multiple`, in `segno_engine_api.h`, `engine.c`, `engine_commands.c` and `engine_private.h`.
- `le_effective_multiple` becomes "1 in Multi, 0 (Auto) otherwise", or is folded into its callers if that is simpler. See D6 for the fallback cases.
- Regenerate the bindings with `dart run tool/ffigen.dart` in `packages/segno_engine`, then format them.
- Update `audio_engine.dart`, `native_audio_engine.dart`, `mock_audio_engine.dart` and the fakes in `looper_repository`, `performance_repository`, `session_repository` and `test/helpers`.

Part plans: [part 1](2026-12-12-fix-seg200-multi-length-sync-rounding-part-1-plan.md), [part 2](2026-12-12-fix-seg200-multi-length-sync-rounding-part-2-plan.md), [part 3](2026-12-12-fix-seg200-multi-length-sync-rounding-part-3-plan.md), [part 4](2026-12-12-fix-seg200-multi-length-sync-rounding-part-4-plan.md), [part 5](2026-12-12-fix-seg200-multi-length-sync-rounding-part-5-plan.md).

## Decisions

- **D1. Multi is ×1, enforced in the engine.** From the brainstorm.
- **D2. Sync rounds down; four allowed lengths.** It rounds down unless the take reached 7/8 of the next length, and the allowed lengths are ½, 1, 2 and 4. From the brainstorm and the owner's "Drop ¼".
- **D3. Old sessions that break the rules are refused, not changed. The owner must approve this.**
  - On the Looper X such a session cannot exist.
  - The engine's documented gate already refuses an unfit set and never trims, repeats or pads one (`segno_engine_api.h`, looper mode section). AGENTS.md also forbids migrations.
  - So the following fail to open with the mode-gate refusal notice:
    - a Multi session with a ×2 or ×4 track;
    - a Sync or Band session with a ¼, ×3 or ×8 track.
  - **Risk:** sessions saved in Multi before this change may hold ×2 tracks, because Multi used to round up. Those stop opening.
  - Part 1 refuses them at commit (`LE_ERR_MODE_MISMATCH`), and the app shows its generic open-failure notice until part 3 adds the mode notice.
  - The alternative is to rewrite their audio on open: cut a Multi track to its first loop, double a ¼ track to ½. That needs code that changes recordings when a session opens.
- **D4. The export fix is part of SEG-200** (owner). The failing test decides whether the stamp or the renderer changes.
- **D5. Five PRs.**
  - Part 2 runs alongside part 1.
  - Parts 3 to 5 remove the setting from the top layer down, so every PR compiles and runs.
  - The generated FFI change sits alone in part 5.
- **D6. Where the setting used to apply, a take now records as Auto.** Today the multiples apply in Song and Free, and in Sync and Band before a primary is established (`engine_private.h:4017-4023`, `engine_process.c:2252`). After part 5, a take in those cases records as Auto, which is today's behaviour for a player who never set Later tracks. The Looper X has no such setting. A native test pins each case down. The change is visible only to a player who had set Later tracks.

- **D7. Multi's one-loop rule covers every track, always** (owner, 2026-12-12, decided while building part 1). It applies to the gate, the session commit and length edits, not only to new takes. In Multi, Double and Multiply are refused while another track holds content, bouncing into a longer track is refused, and a session with a longer Multi track does not open. Engine tests that built Multi rigs with ×2 or ×4 tracks move to Sync (×2, ×4) or Free (other spans).

## Technical Considerations

- **Real-time safety.**
  - Parts 1 and 2 change arithmetic and at most one log stamp on the audio thread, with no allocation or lock.
  - Part 5 removes two atomics.
  - The Linux page-fault test (`test_engine_rt_memory.h`) covers the audio thread in CI.
- **One rule set.** Part 1 changes the one predicate every gate, commit and import uses, so a rig that can be recorded and a rig that can be opened follow the same rules.
- **Layers.** Parts 3 to 5 only delete code, in layer order. Nothing new crosses a layer, and none of the listed skips is copied.
- **Format.** No version bump (part 4). Old manifests keep an unread key.

## Success Criteria

```success-criteria
GOAL: In Multi every track is one loop long; in Sync and Band a later take snaps down to ½, 1, 2 or 4 primary loops unless it reached 7/8 of the next; the DAW export of such takes matches what was heard; and there is no Later tracks setting or per-track multiple anywhere.

SUCCESS CRITERIA:
- A Multi take after the first auto-finishes after exactly one loop, whatever the old default or track multiple was | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- In Sync, takes of 0.2, 0.6, 0.875, 1.5, 1.74, 1.75, 3.49 and 3.5 loops snap to ½, ½, 1, 1, 1, 2, 2 and 4 | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- The mode gate and session commit refuse Multi ×2 and Sync ¼, ×3 and ×8 rigs, and accept fitting ones | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- An exported Sync second track of 2 loops armed for the top, a Multi one-loop take and an immediate press each line up sample for sample with the live output | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- The Recording page shows no Later tracks row | verify: /Users/Tomas/development/flutter-3.50/bin/flutter test test/looper
- No setting, session field or engine call for the multiples remains (after part 5) | verify: ! grep -rnE "set_track_multiple|set_default_multiple|defaultMultiple|trackMultiple|track_multiple|laterTracks|target_multiple|default_multiple" lib packages/*/lib packages/segno_engine/src/core
- App and package tests pass | verify: /Users/Tomas/development/flutter-3.50/bin/flutter test && for p in segno_engine looper_repository session_repository settings_repository performance_repository; do (cd packages/$p && /Users/Tomas/development/flutter-3.50/bin/flutter test) || exit 1; done
- Analysis and the widget-method check are clean | verify: /Users/Tomas/development/flutter-3.50/bin/dart analyze && /Users/Tomas/development/flutter-3.50/bin/dart run tool/check_no_widget_methods.dart
- bloc lint is clean | verify: manual 1. Copy the tree outside `.claude/worktrees/` (PROGRESS.md "How to build / test"). 2. Run `bloc lint lib test packages` there.
- Recording page screenshots match the updated Penpot frame | verify: manual 1. Delete `test/screenshots/goldens/`. 2. Run `flutter test --tags screenshots --update-goldens test/screenshots`. 3. Compare the Recording page PNG with the Penpot frame.
- On the console, Multi tracks loop at the master length and a Sync take of about 1.5 loops plays as 1 | verify: manual 1. Install the build. 2. In Multi, record a master, then three tracks stopped early and late. 3. Confirm each loops with the master. 4. In Sync, record a primary, then a take of about 1.5 loops. 5. Confirm it plays as one loop.

NON-GOALS:
- Changing the first take's Track Length setting or the tempo derivation.
- Rewriting old sessions to fit the new rules (D3).
- A time-based rounding tolerance (rejected in the brainstorm).

VERIFICATION COMMAND: bash packages/segno_engine/src/test/run_native_tests.sh && /Users/Tomas/development/flutter-3.50/bin/flutter test && for p in segno_engine looper_repository session_repository settings_repository performance_repository; do (cd packages/$p && /Users/Tomas/development/flutter-3.50/bin/flutter test) || exit 1; done && /Users/Tomas/development/flutter-3.50/bin/dart analyze && /Users/Tomas/development/flutter-3.50/bin/dart run tool/check_no_widget_methods.dart && ! grep -rnE "set_track_multiple|set_default_multiple|defaultMultiple|trackMultiple|track_multiple|laterTracks|target_multiple|default_multiple" lib packages/*/lib packages/segno_engine/src/core
```

The grep criterion holds only after part 5. Parts 3 and 4 each grep their own layer: `lib` for part 3, `packages/*/lib` outside `segno_engine` for part 4.

## Success Metrics

- The owner confirms on the console that Multi tracks stay one length and that Sync rounds as expected.
- No new SEG issue about take lengths in Multi or Sync.

## Dependencies & Risks

- **D3 can lock old sessions out.** The owner approves D3, or picks the rewrite, before part 1 builds.
- **Order.** Part 1 must come before parts 3, 4 and 5, which go in that order. Part 2 is independent.
- **Penpot access.** Part 3 needs a browser tab with the Penpot MCP plugin connected (AGENTS.md). Without one, part 3 waits on the owner.
- **Part 2's cause is unproven.** The failing test settles it before any change.

## References & Research

- Looper X manual, transcribed: `docs/plan/2026-07-22-song-mode-spec.md` §1 ("Track length & quantize").
- Accepted behaviour: `docs/handoff/segno-app/accepted-behavior.md` §2.1.
- Span rule: `packages/segno_engine/src/core/engine_private.h:4201` (`le_mode_span_fits`).
- Effective multiple: `engine_private.h:4017`. Sync snap: `engine_process.c` (`le_sync_ratio_pow`, `le_restore_multiple_or_divisor`).
- Export phase: `packages/segno_engine/src/core/perf_render.c:1395`. Log site: `engine_process.c:2977`.
- Session format: `packages/session_repository/lib/src/models/session.dart:1008` and `session_migration.dart:62-89, 568`.
- Technical review, 2026-12-12: simplicity, conventions and splitting reviewers. Their findings are folded in above.
- PRs: #2075 (reverted), #2076 (part 1, draft), #2077 (the rule that work stops at bootstrap without Jira).
