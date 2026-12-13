---
issue: SEG-200
parent: docs/plan/2026-12-12-fix-seg200-multi-length-sync-rounding-plan.md
part: 2
status: approved 2026-12-12
---

## SEG-200 part 2: the DAW export of an armed Sync take - Standard

## Overview

Part 2 of 5 of the approved plan ([parent](2026-12-12-fix-seg200-multi-length-sync-rounding-plan.md)). The decisions D1 to D7 and the risks are there.

## Tasks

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

## Success Criteria

```success-criteria
GOAL: Part 2 of SEG-200: the DAW export of an armed Sync take, leaving a working product.

SUCCESS CRITERIA:
- A test of an exported Sync second track of 2 loops armed for the top fails on master before the fix | verify: manual 1. On master plus the new test only, run the native suite. 2. Confirm the new test fails.
- That take, a Multi one-loop take and an immediate press each line up sample for sample with the live output | verify: bash packages/segno_engine/src/test/run_native_tests.sh

NON-GOALS:
- Work assigned to the other parts.

VERIFICATION COMMAND: bash packages/segno_engine/src/test/run_native_tests.sh
```

## Dependencies & Risks

Branches from master. Independent of part 1; it copies `sync_record_at_loop_top`.
