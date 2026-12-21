---
title: "A blocked loop mode shows its cause and the one action that clears it"
type: feat
date: 2026-12-09
issue: SEG-195
---

# A blocked loop mode shows its cause and the one action that clears it

<!-- cspell:words Penpot -->

Tracking: SEG-195 (`needs-merge`), planned with SEG-158. The owner's
prototype is the tab "Blocked loop mode" in
`docs/brainstorm/ux-flow-audit-designs/owner-three-flows.html`. It gives the
layout and the wording; the app's own widgets and theme draw it.

## What the engine does today

Read from `packages/segno_engine/src/core/engine_commands.c`
(`le_engine_looper_mode_gate`, `le_spans_fit_mode`) and
`engine_private.h` (`le_mode_span_fits`, `le_mode_base_channel`).

- The gate answers in this order: a take or a count-in (`capturing`), an
  armed action (`queued`), lengths that do not fit (`spans`), loops playing
  (`playing`), else `open`. It gives one answer and names no track.
- Lengths. Song and Free take any lengths. Multi measures every track
  against the **shortest** recorded track, and each must be a whole multiple
  of it: 4 and 8 bars fit, 4 and 3 do not. Sync and Band measure against the
  timing track (the crowned one when it holds a take, else the lowest
  recorded track): a whole multiple of it, or a half or a quarter of it.
- The engine has no idea of a minority. With tracks of 4, 4 and 3 bars it
  finds tracks 1 and 2 unfit against track 3. Clearing track 3, or clearing
  tracks 1 and 2, both open the gate.
- A Clear leaves a restore point (`LooperRepository.clear`). An Undo of it
  goes through `le_engine_history_mode_gate`, which refuses a restore whose
  length does not fit the mode in force (`LE_ERR_MODE_MISMATCH`, shown as
  the recovery notice). The mode switch keeps the restore point. So after
  "Clear Track 3 and switch" Undo is refused while Multi is on, and works
  again after switching back to the earlier mode.
- Ending a take. `stopRecordControl` is the record control's Stop: it
  cancels a count-in, or ends a live capture where Record timing puts its
  end (at once, or at the next bar or loop end). The take is kept. An
  overdub pass ends the same way and keeps its layer. `cancelArm` withdraws
  an armed action. The session Open and New flows already end takes this
  way (`SessionCubit._endCaptures`).
- Only the Loop mode page asks for a mode change today
  (`RecordOptionsCubit.requestLooperMode` has one caller). SEG-158's notice
  therefore remains for one case: the audio thread rejects a switch the gate
  had passed.

## Design

### The card (SEG-158 and SEG-195 draw it once)

A refused card is dimmed and carries a lock mark. It keeps its description,
shows the reason under it, and ends with "See how". The current mode's card
is unchanged.

### The panel

Tapping a card that is not the current mode opens a panel under the cards
(the cards end 544 px down the page; the panel takes the band below). One
panel at a time; tapping the same card again, or Keep, closes it. A mode
that is open with nothing playing switches at once, as today, with no panel.

| Cause | Title and text | Shows | Buttons |
|---|---|---|---|
| Lengths | "Multi needs every track the same length" and the tracks that do not fit | one row per recorded track with its bars; the tracks to clear are marked | Keep Sync / Clear Track 3 and switch |
| A take | "Track 2 is recording" (or overdubbing, or "Count-in is running") | the track's state chip | Keep recording / Stop the take and switch to Song |
| A queued action | "Track 4 is queued to record" | the track and its trigger | Keep it / Cancel it and switch to Song |
| Loops playing | "Switch to Free?" and "Playing loops will stop. Recordings stay intact." | nothing | Keep it / Stop loops and switch |

After the switch one line replaces the panel: "Switched to Multi. Track 3
cleared, ready to record again." The dialog (`showLooperModeStopDialog`) and
the `loop_settings_mode_confirm` frame are removed.

### Where each part lives

- **Engine**: one new query, `le_engine_looper_mode_unfit(engine, mode)`,
  returns the tracks to clear as a bit mask, from the same
  `le_mode_span_fits` rule the gate uses. The fit rule keeps one owner; the
  app does not copy it.
- **Repository** (`looper_repository`): `looperModeBlock(mode)` returns the
  gate and the tracks that cause it (the tracks to clear, the tracks
  capturing, the tracks armed). `clearLooperModeBlock(mode)` runs the one
  action: it clears those tracks as one clear group (one Undo restores them
  together), ends the takes, or withdraws the arms.
- **Cubit** (`RecordOptionsCubit`, which already owns the gates and the
  request): `resolveLooperMode(mode)` runs the action and holds the switch
  until the gate opens; the state carries what was resolved for the result
  line. The switch is awaited, and a rejection emits a refusal (SEG-158).
- **View**: `LoopModePage` draws the cards, the panel and the result line,
  and keeps which card's panel is open. `LooperModeRequests` keeps the
  notice for a rejected switch, and the notice names the mode (SEG-158).

"Stop the take and switch" posts the stop and waits: the panel reads
"Finishing the take" until the gate stops reading `capturing`. If the gate
then reads another block (the new take's length does not fit), the panel
shows that cause instead of switching.

### Not in this change

- Multiply or Divide beside Clear. It fixes only lengths a factor of two
  apart; 3 against 4 bars is the common case and it cannot fix that.
- Choosing the timing track for Sync and Band (SEG-94).

## Owner decisions (2026-12-09)

1. **Undo after "Clear and switch".** The panel says how: "To get it back,
   switch back to Sync and press Undo." No engine change.
2. **Which tracks are named.** The fewest tracks whose clearing lets the mode
   start. When two choices tie, the lowest-numbered track they disagree on
   is kept (Tracks 1-2 at 4 bars and 3-4 at 3 bars clears Tracks 3 and 4).
   For Sync and Band a tie keeps the timing track first, so the panel does
   not contradict the card's "Lengths must follow Track N".
3. **Stop the take.** As the record control's Stop: the take is kept. A first
   take ends where Record timing puts its end, an overdub keeps its layer, a
   count-in is cancelled. The panel reads "Finishing the take" until it
   ends, then the mode switches.
4. **SEG-158.** Built in the same PR. The PR closes both issues.

## As built

- SEG-200 merged while this was in review and changed the fit rule stated
  under the engine facts above. Multi now takes one length only, and Sync
  and Band take 1/2, 1, 2 or 4 times the timing track. The gate and
  `le_engine_looper_mode_unfit` share `le_mode_span_fits`, so both follow it.
- The same rule can refuse the Undo in Sync or Band: with lengths 1, 4, 4
  and the timing on track 1, clearing track 1 hands the timing to track 2,
  and one quarter of it does not fit back. From Multi, Sync and Band the
  panel therefore says "switch to Free and press Undo". From Song and Free
  it still names the mode in force.
- The lengths panel's title is "Multi cannot start with these lengths", not
  "Multi needs every track the same length": when it was written the engine
  took whole multiples in Multi (4 and 8 bars fit), and one title serves
  Sync and Band too.
- Tracks are named as the app names them ("TRACK 3", or the name the player
  gave).
- `RecordOptionsCubit` keeps which card's panel is open, not the page: the
  switch it holds for a take's end belongs to that panel, and one owner
  keeps them from disagreeing.
- While the switch waits, the action button is a status ("Finishing the
  take") and Keep reads "Keep Song": the take is already ending, so what
  Keep still decides is the mode.
- With more than two tracks to clear the button counts them ("Clear 4
  tracks and switch"); the sentence and the rows still name each one.
- The result line stays until the player picks a card or leaves the tab.

## Parts

1. Engine query, binding, repository method and their tests.
2. Cubit: choice, resolve, result, awaited switch; `record_options_cubit_test`.
3. View: card, panel, result line; strings in `app_en.arb` and `app_es.arb`;
   widget tests for each cause, Keep, the fix, and the available mode.
4. Penpot: Loop setup, Loop mode: the blocked card, the four panel states
   and the result line, with a `c/` note; remove the confirm frame. A
   segno-design snapshot PR, linked both ways.
5. Screenshots: `loop_settings_mode` plus one scene per panel state,
   compared with Penpot.

## Done when

SEG-195's and SEG-158's lists: the widget tests above,
`record_options_cubit_test` (a rejected `setLooperMode` emits a refusal),
`looper_mode_change_test` (the notice names the mode), the screenshots
match Penpot, and `dart analyze`, `bloc lint lib test packages` and
`dart run tool/check_no_widget_methods.dart` are clean.
