---
issue: SEG-116
status: approved direction; implementation underway
---

# SEG-116 multi-target pedal feedback

## Success Criteria

```success-criteria
GOAL: A single external-control event that changes multiple targets is reported together in a readable, short-lived bottom card, with same-event actions included.

SUCCESS CRITERIA:
- A multi-target event shows the neutral-header, shadowless bottom card with explicit result rows, at most three rows plus a localized “+N more” indicator; it is not duplicated in the main top bar. | verify: /Users/Tomas/development/flutter-3.50/bin/flutter test test/app/external_feedback_notices_test.dart test/control/view/external_feedback_text_test.dart test/screenshots/tracks_screenshots_test.dart
- A successful assigned action and landed target changes from the same CTRL or MIDI dispatch are emitted as one event payload; two nearby but distinct dispatches remain separate. | verify: /Users/Tomas/development/flutter-3.50/bin/flutter test test/control/external_dispatch_test.dart test/app/external_feedback_notices_test.dart
- The readout mirrors a concise summary for a multi-target event; one action and one changing value retain their existing top-bar presentation. | verify: /Users/Tomas/development/flutter-3.50/bin/flutter test test/app/external_feedback_notices_test.dart test/screenshots/tracks_screenshots_test.dart
- Value-only updates retain the existing 100 ms coalescing ceiling. The countdown waits 500 ms after the last change, then runs for 4 s; an action-containing dispatch is shown as soon as its own target writes settle and is never delayed for another dispatch. | verify: /Users/Tomas/development/flutter-3.50/bin/flutter test test/app/external_feedback_notices_test.dart test/control/view/external_feedback_text_test.dart
- Analysis, lint, formatting policy, and the widget-method guard pass. | verify: dart analyze && bloc lint lib test packages && dart run tool/check_no_widget_methods.dart
- The card matches the approved Penpot frame and its snapshot is paired with this app change. | verify: manual 1. Update the Segno Penpot design and its c/ note. 2. Refresh the segno-design snapshot and open a linked design PR. 3. Update `.github/segno-design.sha` if the new snapshot commit differs from the app's pinned design commit. 4. Compare the rendered screenshot with Penpot.
- USB MIDI and CTRL-jack pedal behavior is confirmed on the console. | verify: manual 1. Trigger a multi-target event from a USB MIDI controller. 2. Trigger a multi-target event from a CTRL-jack pedal. 3. Confirm the card contents and expiry on the main screen.

NON-GOALS:
- Changing which external controls are supported or including the built-in pedal.
- Changing expression-value coalescing or refusal messaging.
- Combining feedback from different physical events based on timing.

VERIFICATION COMMAND: /Users/Tomas/development/flutter-3.50/bin/flutter test test/app/external_feedback_notices_test.dart test/control/view/external_feedback_text_test.dart test/control/external_dispatch_test.dart test/screenshots/tracks_screenshots_test.dart && dart analyze && bloc lint lib test packages && dart run tool/check_no_widget_methods.dart
```

## Context

The approved product direction is recorded in
[`../brainstorm/2026-11-29-seg116-multi-target-feedback-brainstorm-doc.md`](../brainstorm/2026-11-29-seg116-multi-target-feedback-brainstorm-doc.md).
The existing SEG-116 implementation is on `claude/pedal-actions-SEG-116` and
PR #2005. Extend that thread; do not open a parallel PR.

`ExternalFeedbackNotices` currently sends all feedback through the top-bar
notice. `ExternalControlsSet` carries power and normalized value changes,
while `ExternalActionDone` is emitted separately. The main top bar and the
secondary readout both consume the notice state. Preserve the readout's concise
summary, but route a multi-target notice to the main-screen bottom card instead
of duplicating it in the main top bar.

CTRL writes are asynchronous and can follow the action that initiated them.
MIDI operations also settle across asynchronous writes. Aggregate only at the
dispatch boundary (with an explicit identity/context), after that dispatch's
landed results are known. Do not collect feedback by waiting a time window.
An action-containing event is shown after its own target writes settle;
value-only updates use the existing 100 ms latest-value coalescing. The
countdown holds until the value has been still for 500 ms, then runs for
4 s, so a moving expression pedal does not restart the bar. Later
value-only updates must not inherit actions from an earlier event. The
bottom card sits 184 px up, clear of the stage footer. That lift is a
departure from the Penpot frame and is owed a design writeback.

The UI changes must also be written into the Segno Penpot file, then snapshotted
in a linked `segno-design` PR as required by `AGENTS.md`. A Penpot MCP editing
connection is required; do not use another editor or edit the frozen
`segno-ui.pen` snapshot.

## MVP

1. Represent one dispatched event's successful action(s), landed power
   changes, and landed normalized values in one payload. The payload must be
   assembled at the CTRL or MIDI dispatch boundary after its writes settle;
   never correlate events by elapsed time.
2. Keep the existing top-bar notice for a single action or one target. For a
   multi-target result, show one brief bottom card on the main stage with the
   neutral batch icon, no shadow, explicit result rows, and at most three
   visible targets followed by `+N more`. Binary rows say `ON`/`OFF`; value
   rows show the value each editor would report.
3. Keep the readout's concise summary of the event, without duplicating the
   multi-target card in the main top bar.
4. Keep the 100 ms coalescing for value-only updates. Hold the countdown
   for 500 ms after the last change, then run it for 4 seconds. Show
   action-containing events as soon as that dispatch's writes settle, and
   never carry an action into later value-only updates.
5. Do not report refused or non-landed changes as successful.
6. Add focused dispatch, presentation, presenter, and screenshot tests. Update
   progress and the linked design snapshot when available.

## Dependency-ordered tasks

1. **Aggregate event results.** Update
   `lib/control/model/external_feedback.dart`,
   `lib/control/cubit/control_cubit.dart`, and
   `lib/control/cubit/control_midi.dart` so each CTRL or MIDI dispatch reports
   its successful actions and landed target changes as one event payload.
   Cover same-event aggregation, partial success, and distinct adjacent
   dispatches in `test/control/external_dispatch_test.dart`.
2. **Present the event.** Update
   `lib/control/view/external_feedback_text.dart` and
   `lib/app/external_feedback_notices.dart`; add the generic notice detail rows
   and bottom-card presentation in `lib/notices/model/notice.dart`,
   `lib/notices/view/notice_bar.dart` or a dedicated stage-surface widget, and
   `lib/looper/view/tracks_view.dart`. The main top bar suppresses the
   multi-target card notice; `lib/app/view/app.dart` continues to provide a
   concise title to the readout. Add English and Spanish localization entries.
   Preserve existing one-action and one-target top-bar wording.
3. **Update the design source.** Add the chosen multi-target card and same-event
   action treatment, including the Penpot `c/` rationale. Snapshot it in
   `segno-design`, update `.github/segno-design.sha` if needed, and link the
   design PR to #2005.
4. **Verify and document.** Add focused tests in
   `test/control/view/external_feedback_text_test.dart`,
   `test/app/external_feedback_notices_test.dart`, and
   `test/screenshots/tracks_screenshots_test.dart` for rows/overflow,
   placement, readout summary, partial results, and expiry; render and compare
   the screenshot against Penpot. Update `docs/PROGRESS.md`, run the documented
   targeted checks, then the required full validation once before pushing.

## Risks

- CTRL-jack and MIDI dispatch paths complete actions and target writes at
  different points. The dispatch identity must be carried explicitly so
  asynchronous work is combined with its own event and never a nearby event.
- External writes may partially land. Only successful actions and targets
  must appear in the card.
- The main-screen bottom card must not obscure essential stage controls or
  break the readout's existing notice mirror.
- The card's event identity and row ordering must remain stable through
  asynchronous CTRL/MIDI writes; a value-only update cannot inherit an action
  from a previous input event.

## References

- Related issue: SEG-116
- Existing implementation PR: [#2005](https://github.com/tomassasovsky/segno/pull/2005)
- Product decisions:
  [`../brainstorm/2026-11-29-seg116-multi-target-feedback-brainstorm-doc.md`](../brainstorm/2026-11-29-seg116-multi-target-feedback-brainstorm-doc.md)
