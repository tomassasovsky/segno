---
issue: SEG-200
parent: docs/plan/2026-12-12-fix-seg200-multi-length-sync-rounding-plan.md
part: 4
status: approved 2026-12-12
---

## SEG-200 part 4: repositories and the session format - Standard

## Overview

Part 4 of 5 of the approved plan ([parent](2026-12-12-fix-seg200-multi-length-sync-rounding-plan.md)). The decisions D1 to D7 and the risks are there.

## Tasks

### Part 4: repositories and the session format
Branch `fix/multi-equal-length-sync-round-down-p4`, after part 3. The body says `Refs SEG-200`.

- `looper_repository`: delete the multiple setters and their state (`looper_repository.dart`, `session_rig.dart`, `transport_state.dart`), and their fakes and tests.
- `session_repository`:
  - Remove only `Session.defaultMultiple` (`session.dart:988, 1102, 1289, 1420, 1501, 1563, 1632`) and its uses in `session_repository.dart` (192, 245, 358, 2630).
  - **Keep** the per-track `multiple` field (`session.dart:230-330`): it is the take's recorded length, and restore needs it.
  - Delete the `defaultMultiple` fill in `session_migration.dart:568`.
  - **No format version bump.** `fromJson` ignores keys it does not read, so a stored `defaultMultiple` is never read again. Bumping would require a new migration step, which AGENTS.md rules out.
  - Update the fixtures that carry the key, only where a test compares them byte for byte.
- `session_repository.dart` (~2210): the recall check still accepts a live image a quarter of the base (`live * 4 != base`) and says so in its message and comment. Part 1 made the engine refuse it at commit, so drop the quarter here too.
- `settings_repository`: remove the Later tracks key and the per-track `track_multiple.$channel` keys (`settings_repository.dart:920-928`).

## Success Criteria

```success-criteria
GOAL: Part 4 of SEG-200: repositories and the session format, leaving a working product.

SUCCESS CRITERIA:
- No repository refers to the multiples settings | verify: ! grep -rnE "defaultMultiple|trackMultiple|track_multiple|setTrackMultiple|setDefaultMultiple" packages/looper_repository/lib packages/session_repository/lib packages/settings_repository/lib
- A session saved before this change still opens when its takes fit | verify: cd packages/session_repository && /Users/Tomas/development/flutter-3.50/bin/flutter test
- Repository and app tests pass | verify: for p in looper_repository settings_repository performance_repository; do (cd packages/$p && /Users/Tomas/development/flutter-3.50/bin/flutter test) || exit 1; done && /Users/Tomas/development/flutter-3.50/bin/flutter test

NON-GOALS:
- Work assigned to the other parts.

VERIFICATION COMMAND: ! grep -rnE "defaultMultiple|trackMultiple|track_multiple|setTrackMultiple|setDefaultMultiple" packages/looper_repository/lib packages/session_repository/lib packages/settings_repository/lib && cd packages/session_repository && /Users/Tomas/development/flutter-3.50/bin/flutter test && for p in looper_repository settings_repository performance_repository; do (cd packages/$p && /Users/Tomas/development/flutter-3.50/bin/flutter test) || exit 1; done && /Users/Tomas/development/flutter-3.50/bin/flutter test
```

## Dependencies & Risks

After part 3.
