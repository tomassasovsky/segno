---
issue: SEG-200
parent: docs/plan/2026-12-12-fix-seg200-multi-length-sync-rounding-plan.md
part: 5
status: approved 2026-12-12
---

## SEG-200 part 5: the engine and the FFI - Standard

## Overview

Part 5 of 5 of the approved plan ([parent](2026-12-12-fix-seg200-multi-length-sync-rounding-plan.md)). The decisions D1 to D6 and the risks are there.

## Tasks

### Part 5: the engine and the FFI
Branch `fix/multi-equal-length-sync-round-down-p5`, after part 4. The body says `Closes SEG-200`, and it removes the PROGRESS.md row.

- Delete:
  - `le_engine_set_track_multiple` and `le_engine_set_default_multiple`;
  - `default_multiple` and `target_multiple`, in `segno_engine_api.h`, `engine.c`, `engine_commands.c` and `engine_private.h`.
- `le_effective_multiple` becomes "1 in Multi, 0 (Auto) otherwise", or is folded into its callers if that is simpler. See D6 for the fallback cases.
- Regenerate the bindings with `dart run tool/ffigen.dart` in `packages/segno_engine`, then format them.
- Update `audio_engine.dart`, `native_audio_engine.dart`, `mock_audio_engine.dart` and the fakes in `looper_repository`, `performance_repository`, `session_repository` and `test/helpers`.

## Success Criteria

```success-criteria
GOAL: Part 5 of SEG-200: the engine and the FFI, leaving a working product.

SUCCESS CRITERIA:
- No engine call or field for the multiples remains | verify: ! grep -rnE "set_track_multiple|set_default_multiple|target_multiple|default_multiple|defaultMultiple|trackMultiple|laterTracks" lib packages/*/lib packages/segno_engine/src/core
- In Song, Free, and Sync before a primary, a take records as Auto | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- Every suite passes | verify: bash packages/segno_engine/src/test/run_native_tests.sh && /Users/Tomas/development/flutter-3.50/bin/flutter test && (cd packages/segno_engine && /Users/Tomas/development/flutter-3.50/bin/flutter test)

NON-GOALS:
- Work assigned to the other parts.

VERIFICATION COMMAND: ! grep -rnE "set_track_multiple|set_default_multiple|target_multiple|default_multiple|defaultMultiple|trackMultiple|laterTracks" lib packages/*/lib packages/segno_engine/src/core && bash packages/segno_engine/src/test/run_native_tests.sh && bash packages/segno_engine/src/test/run_native_tests.sh && /Users/Tomas/development/flutter-3.50/bin/flutter test && (cd packages/segno_engine && /Users/Tomas/development/flutter-3.50/bin/flutter test)
```

## Dependencies & Risks

After part 4. Closes SEG-200.
