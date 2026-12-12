---
issue: SEG-200
parent: docs/plan/2026-12-12-fix-seg200-multi-length-sync-rounding-plan.md
part: 1
status: approved 2026-12-12
---

## SEG-200 part 1: the rules in the engine - Standard

## Overview

Part 1 of 5 of the approved plan ([parent](2026-12-12-fix-seg200-multi-length-sync-rounding-plan.md)). The decisions D1 to D6 and the risks are there.

## Tasks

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

## Success Criteria

```success-criteria
GOAL: Part 1 of SEG-200: the rules in the engine, leaving a working product.

SUCCESS CRITERIA:
- A Multi take after the first auto-finishes after exactly one loop, whatever the old default or track multiple was | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- In Sync, takes of 0.2, 0.6, 0.875, 1.5, 1.74, 1.75, 3.49 and 3.5 loops snap to ½, ½, 1, 1, 1, 2, 2 and 4 | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- The mode gate and session commit refuse Multi ×2 and Sync ¼, ×3 and ×8 rigs, and accept fitting ones | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- Session and looper tests that drive the engine pass | verify: /Users/Tomas/development/flutter-3.50/bin/flutter test test/session && (cd packages/looper_repository && /Users/Tomas/development/flutter-3.50/bin/flutter test) && (cd packages/session_repository && /Users/Tomas/development/flutter-3.50/bin/flutter test)

NON-GOALS:
- Work assigned to the other parts.

VERIFICATION COMMAND: bash packages/segno_engine/src/test/run_native_tests.sh && bash packages/segno_engine/src/test/run_native_tests.sh && bash packages/segno_engine/src/test/run_native_tests.sh && /Users/Tomas/development/flutter-3.50/bin/flutter test test/session && (cd packages/looper_repository && /Users/Tomas/development/flutter-3.50/bin/flutter test) && (cd packages/session_repository && /Users/Tomas/development/flutter-3.50/bin/flutter test)
```

## Dependencies & Risks

PR #2076. Depends on nothing. Parts 3 to 5 come after it.
