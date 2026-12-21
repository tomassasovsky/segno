---
issue: SEG-200
parent: docs/plan/2026-12-12-fix-seg200-multi-length-sync-rounding-plan.md
part: 3
status: approved 2026-12-12
---

## SEG-200 part 3: the app and the Recording page stop using the multiples - Standard

## Overview

Part 3 of 5 of the approved plan ([parent](2026-12-12-fix-seg200-multi-length-sync-rounding-plan.md)). The decisions D1 to D7 and the risks are there.

## Tasks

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
- **Copy and diagrams that still describe the old rules.** The Sync card in `lib/looper/view/loop_settings/loop_mode_page.dart` (~253) still draws a ¼ track; redraw it as a half, in Penpot too. The Later tracks note (`app_en.arb` ~4105) says Auto rounds up to whole loops, which is wrong in Multi; it goes with the row.
- **The refusal notice (D3).** After part 1, a session that breaks the mode's lengths fails at commit with `LE_ERR_MODE_MISMATCH`. `looper_repository.dart` (~5989) throws a plain `StateError`, so the app shows its generic open-failure notice. Give that refusal its own error from the repository and show the mode-gate refusal notice D3 promises. A saved ¼ Sync track fails earlier, at the structural length check, with `LE_ERR_INVALID`; treat a commit refusal of either code as the mode notice. Test it with the v1 and v2 fixtures that `test/session/session_conversion_test.dart` already expects to be refused.
- **Penpot:** remove the row from the Recording page frame, with a `c/` note giving the reason. Open a segno-design snapshot PR and link the two PRs both ways.
- **PR images:** before and after, attached with `gh --attach`.
- The repositories and the engine still expose the setters, but nothing calls them, so the product works.

## Success Criteria

```success-criteria
GOAL: Part 3 of SEG-200: the app and the Recording page stop using the multiples, leaving a working product.

SUCCESS CRITERIA:
- The Recording page shows no Later tracks row | verify: /Users/Tomas/development/flutter-3.50/bin/flutter test test/looper
- Nothing in lib/ refers to the multiples | verify: ! grep -rnE "defaultMultiple|trackMultiple|laterTracks|setTrackMultiple|setDefaultMultiple" lib
- Analysis and the widget-method check are clean | verify: /Users/Tomas/development/flutter-3.50/bin/dart analyze && /Users/Tomas/development/flutter-3.50/bin/dart run tool/check_no_widget_methods.dart
- Recording page screenshots match the updated Penpot frame | verify: manual 1. Delete test/screenshots/goldens/. 2. Run flutter test --tags screenshots --update-goldens test/screenshots. 3. Compare the Recording page PNG with the Penpot frame.

NON-GOALS:
- Work assigned to the other parts.

VERIFICATION COMMAND: /Users/Tomas/development/flutter-3.50/bin/flutter test test/looper && ! grep -rnE "defaultMultiple|trackMultiple|laterTracks|setTrackMultiple|setDefaultMultiple" lib && /Users/Tomas/development/flutter-3.50/bin/dart analyze && /Users/Tomas/development/flutter-3.50/bin/dart run tool/check_no_widget_methods.dart
```

## Dependencies & Risks

After part 1. Needs the Penpot MCP tab open.
