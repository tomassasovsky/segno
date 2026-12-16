---
title: "One Pedals screen for the console pedals and both jacks"
type: feat
date: 2026-12-09
issue: SEG-197
status: approved
---

# One Pedals screen for the console pedals and both jacks

Tracking: SEG-197, `needs-merge` (`needs-plan-approval` until the owner
approved this plan on 2026-12-09). The study behind it is SEG-196
(`docs/brainstorm/2026-12-09-pedal-assignment-structure-brainstorm-doc.md`
and the demo `pedal-mapping-demo.src.html`, both on the branch
`docs/ux-flow-audit` and not on master when this plan was written). Related
work: SEG-65 (session-owned mappings), SEG-173 (Hold time), SEG-150 and
SEG-155 (default Custom map), SEG-39 (assignable actions), SEG-140 (ask
before dropping a draft).

**Approved by the owner on 2026-12-09.** The six points under "Open
points" were all answered as recommended. The build follows the parts
below.

## Owner decisions, 2026-12-09

These are settled. The plan builds them and does not reopen them.

1. **One screen.** Settings > Pedals edits the ten console pedals and both
   CTRL jacks. It replaces the Track controls tab, the Custom controls tab,
   the External pedals page and Effects > Pedal assignments.
2. **A built-in pedal keeps Press, Hold and its colours.** Those are what it
   does in Custom mode.
3. **A built-in pedal gains a Controls list.** It is the list an external
   switch has today: activations and parameter values, each with its
   condition.
4. **A built-in pedal's Controls list runs in FX mode only.** In Custom mode
   the pedal runs its Press or its Hold and nothing else. A jack's Controls
   run in every mode, as today.
5. **Default.** Each track pedal starts with one control: "TRACK n · Every
   effect · On". That is what a track pedal does in FX mode today.

Not chosen, and not planned here: the list running in every mode, and a
Custom action "This pedal's controls".

## Where it stands

What the app has today, from the code on master at `16f3f433a`, checked
again at `d0ce0af71` on 2026-12-09. Between the two, SEG-57 raised the
session format to 20 and changed `SessionCubit`; `control_cubit.dart` and
the pedal setup views did not change.

**Four places edit what a pedal does.**

| Place | File | Edits | Saves to |
| --- | --- | --- | --- |
| Settings > Pedals, Track controls tab | `lib/control/view/pedal_setup/pedal_setup_page.dart` | MODE Press and Hold, the Rec/Play Hold, the track pedals' Hold | `pedal.setup` |
| Settings > Pedals, Custom controls tab | same page | Press and Hold of the eight assignable pedals, track pedals per bank | `pedal.setup` |
| Settings > Pedals > External pedals | `lib/control/view/pedal_setup/external_pedal_page.dart` | Each jack's type, switch type, Press, Hold, On change, Controls, calibration | `pedal.setup` (the `external` part) |
| Effects > Pedal assignments | `lib/control/view/fx_pedal_assignments_body.dart` | What each pedal switches in FX mode | `pedal.bindings`, and a copy in every session |

The Pedals page and the External pedals page each hold their own draft of
the same stored `PedalSetup`. Each saves the whole setup with the other's
part read from the cubit at save time. Effects > Pedal assignments has no
draft: every tap saves.

**Two stores, two models.**

- `PedalSetup` (`lib/control/binding/pedal_setup.dart`), stored under the
  settings key `pedal.setup`: `modePress`, `modeHold`, `recordHold`,
  `trackHold`, `custom` (Press and Hold per `PedalBindingKey`), `leds`,
  `external`.
- `PedalBindingSet` (`lib/control/binding/pedal_binding_set.dart`), stored
  under `pedal.bindings` and copied into each session's manifest as
  `pedalBindings`: per `PedalBindingKey`, one target with a behaviour
  (toggle or momentary), and an optional second target on Hold.

**FX mode today** (`lib/control/cubit/control_cubit.dart`, press routing
near line 3310). A press looks the pedal up in the bindings in force. A
bound pedal runs `_pressBinding`: a toggle reads the target's state and
inverts it, a momentary one switches it and restores it on release. An
unbound track pedal calls `toggleTrackChain(channel)`, which reads the
track's whole chain and inverts it. Unbound Rec/Play, Stop, Undo and Clear
do nothing. MODE leaves FX mode. BANK changes bank; holding it starts and
stops performance recording.

**A jack switch today.** `_onConsoleEvent` hands a contact change to
`_fireExternal`, which runs the switch's Press, Hold or On change, and
`_queueExternalControls`, which runs its `ExternalControls`. The on/off
state of a toggling switch is `_externalOn`, saved as
`ExternalPedalSetup.logicalOn`. Everything is keyed by `PedalCtrlInput`.

**Who owns an FX assignment today.** `SessionCubit` saves the bindings in
force into every session. On load, a session's non-empty set replaces the
console's set whole. An edit on Effects > Pedal assignments writes the
console's set and drops the session's (the study's conflict 15).

**The effects budget.** `fxReachOf` (`lib/control/binding/fx_assignments.dart`)
adds up what every control could switch on: the bindings in force, every
track chain, MIDI, each jack switch's controls, expression mappings. A save
that would not fit throws `FxReachOverBudget`, and the page shows the notice
`fxBindOverBudget`.

## What goes away

Stated once, so nobody is surprised by it later.

- **FX assignments made today are not converted.** `pedal.bindings` stops
  being read. A console that had assignments on Effects > Pedal assignments
  starts with the default lists (decision 5) and the player makes them again
  on the new screen. The repo's rule is no migration layer, and the two
  models do not map one to one (see the next point).
- **A second target on Hold.** A binding today can switch one thing on a
  press and another on a hold. A Controls list has no Hold gesture. Its
  Held and Released conditions cover "on while my foot is down". Nothing
  replaces press-one-thing, hold-another in FX mode.
- **A session's own FX pedal map** (O1).
- **The big jack drawing** on the External pedals page. The same drawing
  is small, on the jack's tile on the pedal map, and a switch is selected
  with the Button 1 and Button 2 chips, not by touching the drawing.

## The stored model

### Controls on a built-in pedal

`PedalSetup` gains one field:

```dart
/// What each built-in pedal controls in FX mode. A track pedal is keyed per
/// bank, as in [custom].
final Map<PedalBindingKey, ExternalControls> fxControls;
```

- **Keys.** The same eight pedals `custom` takes: Rec/Play, Stop, Undo and
  Clear with no bank, and the four track pedals once per bank. That is
  twelve keys. MODE and BANK are refused (`PedalBindingKey.unbindable`), as
  in `custom`.
- **Value.** `ExternalControls`
  (`lib/control/binding/external_controls.dart`), the class a jack switch
  uses, unchanged. Its name says "external" and it now also serves the
  built-in pedals. Renaming it and its four sibling classes would touch
  about 26 files and change nothing a player or a test can observe, so
  this stack does not rename them.
- **Stored form.** `pedal.setup` gains `"fx"`, a list of
  `{"button", "bank"?, "activations"?, "parameters"?}`. `encode()` always
  writes the key, also when every list is empty.
- **Reading.** A missing `"fx"` key decodes to the default. An explicit
  empty list means the player removed every control. A malformed `"fx"`
  value throws `FormatException`, like the rest of `decode`, and the cubit
  reports `pedalSetupUnavailable`.
- **This is a new rule for a collection field, and the one place the plan
  reads an old stored setup differently from a new one.** Today the scalar
  fields (`modePress`, `recordHold`, `trackHold`) decode a missing value to
  their default, and the collection fields (`custom`, `leds`, `external`)
  decode a missing key to empty and are not written when empty. `fx` cannot
  follow the collection rule: a setup stored before this change has no
  `fx` key, and decision 5 says its track pedals must keep doing what they
  do today. So "missing" has to mean "default", and "empty" has to be
  written out to stay different from "missing". There is still one reader
  and one stored form; nothing is rewritten when the app starts.
- **Default.** `PedalSetup.defaultFxControls`: track pedal n in bank A holds
  one `ExternalActivation(FxChainTarget(<track n's chain>), ExternalCondition.on)`,
  and in bank B the same for track n + 4. The other four pedals have no
  controls. `PedalSetup.fresh` uses it.
- **Helpers**, next to the ones `custom` has: `fxControlsFor(button, bank:)`,
  `withFxControls(key, controls)`.
- **The const constructor.** `const PedalSetup()` has no FX controls, as it
  has no Custom map: the default's keys cannot be const. It is
  `ControlState`'s value before `load()` finishes, so until then a track
  pedal does nothing in FX mode. `load()` stores `PedalSetup.fresh` on a
  console with no saved setup, as today. Tests of FX mode seed
  `PedalSetup.fresh`.
- **Equality.** `props` flattens `fxControls` in key order, as it does
  `custom`. `copyWith` takes the field.
- **Clear custom assignments** keeps clearing `custom` only. "Use default
  assignments" keeps replacing `custom` only. The dialog's text says so
  (see Strings).

### What is removed

Nothing below is converted to the new field, and nothing keeps reading the
old store.

- `PedalBinding` and `PedalBindingSet`
  (`lib/control/binding/pedal_binding.dart`, `pedal_binding_set.dart`).
  `PedalBindingKey` stays and moves to its own file,
  `pedal_binding_key.dart`. Its `holdable` set goes with the Hold target.
- `BindingScope` and `resolveBindingTarget`
  (`lib/control/binding/binding_scope.dart`). Their users are
  `pedal_binding.dart`, `fx_assignments.dart`, `fx_assignment_names.dart`,
  `control_cubit.dart` and `foot_fx.dart`. Each use is in code this plan
  removes or rewrites to read the lists.
- In `ControlState`: `globalBindings`, `sessionBindings`, the `bindings`
  getter, `heldMomentary`, and `stompFor` (which has no caller today).
- In `ControlCubit`: `setGlobalBindings`, `applySessionBindings`,
  `_pressBinding`, `_releaseBinding`, `_armBoundHold`, the restore
  bookkeeping around `_heldRestore`, and `_boundSwitches`, `_boundReading`,
  `_boundChains`. `PedalBindingKey.unbindable` stays. Its users outside the
  removed code are `pedal_led_map.dart`, `pedal_setup.dart` (two places),
  `control_projection.dart` and `pedal_setup_page.dart`. Its uses in
  `pedal_binding_set.dart`, `fx_pedal_assignments_body.dart` and the cubit's
  `_boundSwitches` go with that code.
- Tests that exist only for the removed code:
  `test/control/binding/pedal_binding_set_test.dart`,
  `pedal_binding_hold_test.dart`, `binding_scope_test.dart`, the binding
  cases in `fx_assignments_test.dart`, the `stompFor` group and the binding
  groups in `test/control/control_cubit_test.dart`, and the eleven
  `FxPedalAssignmentsPage` cases in `test/control/control_face_test.dart`.
- In `SettingsRepository`: `loadPedalBindings`, `savePedalBindings` and the
  key `pedal.bindings`. The stored value is left where it is and never read.
  `load()` today uses "no stored bindings" as one of its signs of a first
  install when it decides whether to show the FX Stop notice. That decision
  will read the stored setup and the retired boot mode only.
- The session field `pedalBindings` (O1).

### The session file

`Session.pedalBindings` is removed (O1). `Session.formatVersion` goes from
22 to 23, and the new step in `session_migration.dart` deletes the key.
(Master is at format 22 at `613519d54`. If another change takes 23 before
Part 3 merges, Part 3 takes the next free number.) The session format has
its own version chain with one step per bump and a test that checks the chain is
complete, so this step is that format's normal mechanism and not a
compatibility layer in the app. `SessionControls` loses `bindingsInForce`
and `setBindingsInForce`; it keeps `releaseHeld` and `commands`.

One thing the session's map carried must stay. On every session load,
`applySessionBindings` also cancels the gestures in flight and forgets the
last Custom actions. So the "a session was loaded" signal stays, without
the map:

- `SessionControls.loadBindings(String encoded)` becomes
  `SessionControls.sessionLoaded()`, with no argument. It calls each
  follower, as `loadBindings` does today.
- `SessionControls.follow` takes `loaded:`, a `void Function()`, in place
  of `loadedBindings:`.
- `SessionCubit` calls `sessionLoaded()` at the two places it calls
  `loadBindings` today.
- The control layer cancels its gestures and forgets the last Custom
  actions in its `loaded` callback.

`SessionCubit` also stops carrying the map in its fingerprint, in
`liveSession` and in `_pendingLoadedBindings`.

## Run time

### One write path for a Controls list

The code that runs a jack switch's Controls already does what a built-in
pedal needs: it turns rows into writes, queues them, arbitrates between
several sources that hold the same target, and restores what a held foot
changed. Two things tie it to a jack today:

- `_queueExternalControls` takes an `ExternalSwitchSetup` and reads only
  its `controls`. It will take the `ExternalControls` list.
- `_queueExternalControls`, `_queueExternalWrite`, `_retireExternal` and
  the state they keep per switch (`_externalTokens`, `_externalQueues`,
  `_externalNumericReleases`, `_externalPowerReleases`,
  `_externalHeldTargets`, `_externalMixReleased`, `_externalHeldSetups`)
  are keyed by `PedalCtrlInput`. The holder maps (`_activationHolders`,
  `_parameterHolders`) are already keyed by an `Object`, which for a jack
  is the `MappingTrigger` from `_externalTrigger(input)`. The write path
  and its per-switch state will be keyed by that same holder key. A jack
  switch passes its `MappingTrigger`, as today. A built-in pedal passes its
  `PedalBindingKey`.

No new type is added for this. What belongs to a jack alone stays keyed by
`PedalCtrlInput` and stays in `_fireExternal`: the contact state, the
stored on/off (`_externalOn`, `logicalOn`), the hold gesture, the Press,
Hold and On change actions, calibration and the expression reading. A
built-in pedal in FX mode has none of those.

### FX mode

A press of one of the eight pedals in FX mode reads
`state.pedalSetup.fxControlsFor(button, bank: activeBank)`.

- **Empty list:** nothing happens. That is today's unbound Rec/Play, Stop,
  Undo and Clear, and it is new for a track pedal whose list the player
  emptied.
- **Contact:** Held rows apply. On/Off rows flip (see "Whether a list is
  on").
- **Release:** Released rows apply, and Held rows are undone, as the jack
  dispatcher does.
- **No Hold gesture.** The hold timer is not started in FX mode for these
  pedals. Track Hold and the Rec/Play Hold already do nothing in FX mode.
- **MODE** leaves FX mode. **BANK** changes bank, and held, starts and stops
  performance recording. Both as today.
- **Bank change while a pedal is down.** The release goes to the key that
  took the press, not to the pedal's key in the new bank.
- **Retiring a pedal.** Leaving FX mode, a session change, a saved setup
  and a lost pedal link retire every built-in pedal's key the way
  `_retireExternal` retires a jack switch today: held values are restored,
  nothing stays latched by a foot that is no longer there.
- **A locked take** blocks the dispatch as it blocks a binding today.
- **A touch on the FX face** (`footFxPressed`, `footFxReleased`,
  `footFxCancelled`) goes through the same press and release as a foot. A
  cancelled touch releases what it held and does not flip anything.
- **An accessible activation** (`activateFootFxPedal`) is a whole press and
  release. On/Off rows flip. Held and Released rows do nothing, as a
  momentary binding does nothing there today. Its `hold` argument stays for
  BANK only.
- **A digit key in FX mode** (`lib/looper/view/tracks_commands.dart`) today
  runs the pedal's binding if it has one, and otherwise sends
  `LooperTrackChainToggled`. It will always call `activateFootFxPedal` for
  that track's pedal, so the key does what the pedal does. With the default
  list that is the same chain toggle as today.
- **Refusals.** `FootFxRefusal.unavailable` and `.failed` and their notices
  stay.

### Custom, Record and Mute

Not touched. In Custom mode the press goes to `_armCustom` and the pedal's
`ControlGesturePair`, and the pedal's Controls list is never read. One test
pins that (see Parts).

### Whether a list is on

**A built-in pedal's list has no stored on/off flag. It reads the rig**
(O5).

- A list "reads on" when its first On/Off control, in the order the list
  shows, is at its On side. For an activation: the target's enabled state
  matches the row's condition. For a value: the current value is nearer the
  row's On value than its Off value.
- A press moves every On/Off control in the list to the other side. After
  one press all of them agree, whatever state each was in before.
- The pedal's LED and the FX face show the same reading.
- A list with only Held and Released rows has no on/off state. Its LED is
  lit while the pedal is down.

For the default control this is exactly today's `toggleTrackChain`: read
the chain, invert it. A jack keeps its stored `logicalOn`, because a
latching switch has to be compared with something that survives a restart.

### The effects budget

- `fxReachOf` reads every `fxControls` key in both banks, with the same
  on/off and held/released pairs and the same value moves it counts for a
  jack switch. It stops reading bindings. It still counts every track chain
  unconditionally, so the default lists add nothing.
- `_persistPedalSetup` runs `_admitReach` when `fxControls` changed, as it
  does today when the external configuration changed.
- The cubit's `emit` override tells the looper repository the new reach
  (`_looper.setFxReach`) when the bindings, MIDI or `external` changed. It
  will compare `fxControls` in place of the bindings, by value: `copyWith`
  wraps the map again each time, so `identical` is never true.
- An over-budget Save is a notice from `NoticesCubit` on the External
  pedals page today, and the Pedals page's `_save` has no branch for it.
  On the new screen both the refusal at Add and the refusal at Save show
  `fxBindOverBudget` in the title row's message place, and `_save` gains an
  `on FxReachOverBudget` branch.
- The demo refuses at Add, before Save. Today the check runs only at Save:
  `_admitReach` is private, takes a `ControlState`, and needs the room the
  looper repository reports, so a page cannot call it. For the refusal at
  Add the cubit gains one void method,
  `checkPedalSetupReach(PedalSetup draft)`, which throws
  `FxReachOverBudget` and changes nothing. The page calls it when a control
  is added or changed, and shows `fxBindOverBudget` in the title row's
  message place. Save checks again, because the rig may have changed since.
  With one Save for more than a dozen switches, a refusal only at Save would not say
  which control caused it; that is why the refusal at Add is kept.
- `removeFxAssignments` clears `fxControls` rows that name a removed effect,
  in the same `_enqueuePedalSetup` write that clears the jacks' rows.
- `fxAssignmentsTo` and `fxAssignmentNames` (the names on an effect card in
  the Effects page) read console lists where they read bindings.
  `fx_page.dart` selects `state.bindings` for those names and selects the
  setup instead.

### The FX face and the LEDs

- `ControlState.fxSwitches` stays a `Map<PedalButton, FxSwitchReading>`. It
  is filled from the lists' readings for the bank in force.
- `projectFootFx` (`lib/control/model/foot_fx.dart`): `FootFxRole.binding`
  and `FootFxRole.trackChain` become one role, `controls`. `FootFxPedal`
  carries the list's first control and how many more there are, in place of
  `binding`, `target` and `holdEntries`. A pedal with an empty list has the
  role `inert`. `bank` and `exit` stay.
- For a pedal with several controls the face draws the first control's
  name and "+N" (O6).

### Where each piece lives

| Piece | Layer | File |
| --- | --- | --- |
| `PedalSetup.fxControls`, its default, reach | pure model | `lib/control/binding/` |
| Dispatch, on/off reading, `checkPedalSetupReach`, `fxSwitches` | cubit | `lib/control/cubit/control_cubit.dart` |
| FX face projection | pure function | `lib/control/model/foot_fx.dart` |
| `pedal.setup` load and save | repository | `packages/settings_repository` (no change beyond losing `pedal.bindings`) |
| Session field removal | repository | `packages/session_repository` |

`ControlCubit` keeps one job. No cubit is added: the page's draft is view
state, as it is today on both pages (`.claude/rules/cubit-ownership.md`).
`LooperRepository`, `pedal_repository`, the engine and the firmware do not
change. `firmware/test/run_tests.sh` is not required by this stack.

## The view

### The screen

`PedalSetupPage` keeps its route (`segno/pedal-setup`) and its place under
`SettingsDestination.pedals`. Its top bar has two tabs: **Pedals** and
**LED colors**. LED colors is not changed by this plan.

The Pedals tab, top to bottom, in the 1920 by 1080 frame:

1. **Title row.** "Pedals", then right-aligned: a message place, Restore
   assignments (only while a cleared map can be brought back), Clear custom
   assignments, Cancel, Save.
2. **The pedal map**, at three quarters of today's size, with the two jack
   tiles (CTRL 1, CTRL 2) on the rear row to the right of BANK, and the bank
   letter next to it.
3. **The editor** for whatever is selected on the map:
   - **A built-in pedal:** its name and "Custom mode · Bank A" (or "Custom
     mode"), Press, Hold, Active and Pressed colours. Under the name, the
     Record and Mute field ("Hold · Arm overdub" for all track pedals,
     "Hold · Undo recording" for Rec/Play) or "This control has a fixed
     action." To its right, "Controls · FX mode · N" with Add control and
     the control tiles.
   - **MODE:** "Record and Mute", Press and Hold (the mode actions), and the
     note that MODE exits in the other modes.
   - **BANK:** "Bank A is showing" and the note about what BANK does. A
     second tap on BANK shows the other bank.
   - **A jack with a switch:** "Every mode", the pedal type, Button 1 and
     Button 2 for a dual switch, Press and Hold with the Switch type chips
     (or On change for a latching switch), and "Controls · N" with the
     tiles.
   - **A jack with an expression pedal:** the pedal type, the live position
     meter, Calibrate, and the Controls tiles.
4. **Control tiles**, three columns and three rows. With more than nine
   controls the ninth place is "N more", which pages the grid.

A tap on a control tile opens the control dialog (Active when, or the two
values, or the pedal range; Change control, Remove, Done). Add control goes
to the destination view and then the control view; Calibrate goes to the
calibration view. Those three are views inside `ExternalPedalPage`'s state
today, not routes. They become views inside `PedalSetupPage`'s state, with
the same widgets (`ExpressionDestinationPicker`, `ExpressionControlPicker`,
the calibration panel) and the same crumb (`pedalSetupCrumb`).

### One draft, one Save

The page `State` holds one `PedalSetup` draft, as it does today. The jacks'
part of the draft is the `external` field it already has and today
overwrites from the cubit at save time. Save calls
`ControlCubit.setPedalSetup(draft)` once. Cancel returns to the last saved
setup. Calibration keeps going through `beginExternalCalibration` and
`endExternalCalibration`.

### Parts of the screen as widgets

Each is a widget class that takes its data through its constructor. None is
a method that returns a widget. All in `lib/control/view/pedal_setup/`. The
table lists the public ones. A piece used once inside one of them (a
heading line, a note, the "more" tile) is a private widget class in that
file, as `_SetupActions` and `_GestureEditor` are today.

| Widget | New or existing | What it is |
| --- | --- | --- |
| `PedalSetupPage` | existing, rewritten | Draft, selection, bank, save state, the title row |
| `PedalSetupMap`, `PedalSetupCap` | existing | Map at the new size; takes the jack tiles |
| `PedalJackTile` | new | One jack: `ExternalPedalArt` at tile size, name, type, contact dots |
| `PedalBuiltInEditor` | new (from `_GestureEditor`) | Heading, Press, Hold, colours, the Record and Mute field; MODE's two fields and note; BANK's note |
| `PedalJackEditor` | new (from `_ActionsPanel`, `_HardwareChoice`, `_ButtonPicker`, `_ExpressionWorkspace`) | Pedal type, button chips, Press and Hold or On change, Switch type; or the position meter and Calibrate |
| `PedalControlsGrid` | new (from `ControlRowList`, `ControlRowTile`) | The heading with Add control, and the nine places |
| `PedalControlDialog` | new (from `_ActivationRule`, `_ParameterRule`) | The control dialog |
| `PedalField` | new | The 72 px value field (O3) |

The "more" place is what the accepted demo draws. A grid that scrolls would
be less code, but it hides controls with no sign that they exist. The
"more" place says how many there are.

**Reused:** `PedalHardwareFace`, `ExternalPedalArt` (without
its switch selection), `PedalLedEditor`,
`PedalColorField`, `showPedalColorDialog`, `showPedalChoicePicker`,
`showControlActionPicker`, `ExpressionDestinationPicker`,
`ExpressionControlPicker`, `ExternalControlTargetList`, the calibration
panel, `LoopSettingsFrame`. Settings > MIDI imports three of these files
(`expression_target_picker.dart`, `external_controls_editor.dart`,
`pedal_choice_picker.dart`); what MIDI uses stays where it is and looks as
it does.

**Removed:**

- `ExternalPedalPage`, its route `segno/external-pedals`,
  `SegnoNavigator.openExternalPedals`, and the External pedals button on
  the Pedals page.
- `_ContextTabs`' Track and Custom contexts, `_EditorTitle`'s Actions and
  Controls tabs, `_JackToolbar`.
- `ExternalControlsEditor` (the Controls panel of the External pedals
  page). `ExternalControlTargetList`, in the same file, stays: Settings >
  MIDI uses it.
- `ExternalPedalArt`'s switch selection (`selected`, `onSelect`): the
  Button 1 and Button 2 chips select a switch. The drawing itself stays and
  is what a jack tile shows, at the tile's size, with its measured switch
  and indicator positions. So `test/control/external_pedal_art_test.dart`
  stays, and with it the CI `design` job's clone of segno-design and
  `.github/segno-design.sha`, which that test is the only reader of.
- `FxPedalAssignmentsPage`, `FxPedalAssignmentsBody`, the route
  `segno/fx/pedal-assignments`, `SegnoNavigator.openFxPedalAssignments`, and
  the Pedal assignments button on the Effects page (`fx_page.dart`, key
  `fx_pedal_assignments`).

### Strings

Both files in `lib/l10n/arb/` change in the same part as the widget that
uses the string. Spanish follows the wording the app already uses
("Pulsar", "Mantener", "Banco").

<!-- cspell:disable -->

**New keys.**

| Key | English | Spanish |
| --- | --- | --- |
| `pedalSetupSubCustom` | Custom mode | Modo personalizado |
| `pedalSetupSubCustomBank` | Custom mode · Bank {bank} | Modo personalizado · Banco {bank} |
| `pedalSetupSubEveryMode` | Every mode | Todos los modos |
| `pedalSetupSubRecordMute` | Record and Mute | Grabación y silencio |
| `pedalSetupSubBankShowing` | Bank {bank} is showing | Se muestra el banco {bank} |
| `pedalSetupRecordMuteTracks` | Record and Mute · all track pedals | Grabación y silencio · todos los pedales de pista |
| `pedalSetupHoldValue` | Hold · {action} | Mantener · {action} |
| `pedalSetupModeNote` | In Custom, FX and the other modes, MODE exits. That cannot be changed. | En Personalizado, FX y los demás modos, MODE sale. Eso no se puede cambiar. |
| `pedalSetupBankNote` | BANK switches the four track pedals between bank A and bank B. Outside Custom mode, holding it starts and stops performance recording. Neither can be changed. | BANK cambia los cuatro pedales de pista entre el banco A y el banco B. Fuera del modo personalizado, mantenerlo inicia y detiene la grabación de actuación. Ninguna de las dos cosas se puede cambiar. |
| `pedalSetupBankNoteAgain` | Press it here again to see the other bank. | Pulsalo acá de nuevo para ver el otro banco. |
| `pedalControlsHeading` | Controls · {count} | Controles · {count} |
| `pedalControlsHeadingFx` | Controls · FX mode · {count} | Controles · modo FX · {count} |
| `pedalControlsEmptyFx` | Choose what this pedal controls in FX mode. | Elegí qué controla este pedal en el modo FX. |
| `pedalControlsMore` | {count} more | {count} más |
| `pedalControlsRange` | {first}–{last} of {total} | {first}–{last} de {total} |
| `pedalControlsBackToFirst` | Back to the first {count} | Volver a los primeros {count} |
| `externalPedalType` | Pedal type | Tipo de pedal |
| `externalPedalTypeTitle` | {jack} · Pedal type | {jack} · Tipo de pedal |

**Changed text.**

| Key | English, new | Spanish, new |
| --- | --- | --- |
| `pedalSetupClearKeeps` | MODE keeps its mode assignments and BANK keeps switching banks. Record and Mute settings, FX mode controls and external pedals stay as set. | MODE conserva sus modos y BANK sigue cambiando bancos. Los ajustes de grabación y silencio, los controles del modo FX y los pedales externos no cambian. |

**Removed keys**, each with its Spanish entry.

| Group | Keys |
| --- | --- |
| Tabs of the old Pedals page | `pedalSetupContextTracks`, `pedalSetupContextCustom`, `pedalSetupTrackPress` |
| External pedals page | `externalPedalsTitle`, `externalPanelActions`, `externalPanelControls` (its one use is `ExternalControlsEditor`) |
| Effects > Pedal assignments | `fxPedalAssignmentsTitle`, `fxPedalAssignmentsCrumb`, `fxPedalAssignments`, `controlTransportGroup`, `controlTrackGroup`, `controlBankLabel`, `controlAssignGroup`, `controlAssignGroupPlain`, `controlUnassigned`, `controlTargetMissing`, `controlEffectIn`, `controlShowEffects`, `controlHideEffects`, `pedalAssignNoTargets` |
| Unused today | `controlFxHoldRow`, `controlFxHoldSub`, `externalPedalsSub`, `controlModeSwitchGroup` |

<!-- cspell:enable -->

**Kept and reused on the new screen**, with their current text: the tab
"Pedals" uses `pedalSetupTitle`; `pedalSetupContextLeds`,
`pedalSetupClearCustom`, `pedalSetupRestoreCustom`, `pedalSetupUseDefault`,
`pedalSetupClearTitle`, `pedalSetupClearScope`, `pedalSetupClearDefault`,
`pedalSetupClearDraft`, `pedalSetupClearConfirm`, `pedalSetupFixedNote`,
`pedalSetupCancel`, `pedalSetupSave`, `pedalSetupSaving`, `pedalSetupSaved`,
`pedalSetupSaveFailed`, `pedalSetupSaveUncertain`, `pedalSetupUnavailable`,
`pedalSetupLoading`, `pedalSetupLoadFailed`, `pedalSetupPress`,
`pedalSetupHold`, `pedalSetupChooser`, `pedalSetupTrackGroup`,
`pedalSetupCrumb`, `externalContact`, `pedalLedStateLit`,
`pedalLedStatePressed`,
`externalActivationChain`, `externalButton`, `externalSwitchType`,
`externalHardwareMomentary`, `externalHardwareLatching`, `externalOnChange`,
`externalChangeNote`, `externalPressNote`, `externalHoldNote`,
`externalTypeExpression`, `externalTypeSingle`, `externalTypeDual`,
`externalControlsEmpty`, `externalActiveWhen`, `externalButtonValues`,
`externalValueOnOff`, `externalValueHeldReleased`, the `externalCondition*`
keys and their notes, the `expression*` keys, `fxBindOverBudget`, `done`,
and the action names.

Each part ends with a check that no key in the arb files is left without a
use (`grep` of the generated getter name in `lib/`), because the table
above was made by reading and a key may have a use it missed.

## Open points, answered 2026-12-09

The owner approved all six recommendations as written. Each point keeps its
reasoning and the alternatives that were not chosen.

### O1. Who owns an assignment

The demo drops the session's own FX pedal map. The study's B4 and SEG-65
go the other way in the end: the session owns what every control does, the
console owns the hardware facts.

**Recommendation: in SEG-197 the console owns the whole pedal setup. The
session's `pedalBindings` field is removed. SEG-65 is then done next, on
top of one model, and is widened to "what every control does": the Custom
map, the FX mode controls, the colours, the jacks' assignments and MIDI.**

Why:

- SEG-197 then has one store and one Save. The study's conflict 15 (a
  session copy that replaces the console's set whole, and an edit that
  silently drops it) is gone and not rebuilt.
- SEG-65 becomes one question (does a session carry a copy of the setup?)
  asked of one model, in place of a special case for FX assignments alone.
- The default control, "TRACK n · Every effect", works in every session.

What it costs until SEG-65:

- A session no longer brings its own FX map.
- A control that names one effect ("TRACK 2 · Overdrive") reads
  "Unavailable" in a session whose chain does not have that effect. A jack
  control already behaves this way today.

Alternatives:

- **Keep today's rule.** The session keeps a copy of `fxControls` and it
  replaces the console's on load. One Save then writes two stores, and
  conflict 15 stays. Not recommended.
- **The session owns everything now.** SEG-65 inside SEG-197. It adds
  "Saved with this session", "Use default assignments" and "Save as
  default" to a screen that is already a rewrite. Not recommended: it is a
  second feature.

### O2. The states the demo does not draw

**Recommendation: keep what the app does today in each state, placed in the
new layout.**

| State | What the screen shows |
| --- | --- |
| Loading | The top bar and the centred text `pedalSetupLoading`, as today |
| The setup could not be loaded | The centred text `pedalSetupLoadFailed`, as today |
| The saved setup cannot be read | `pedalSetupUnavailable` in the title row's message place, in the warning colour. The draft shows the replacement setup. Save enables it. As today |
| Saving | Save reads "Saving". Input is absorbed. Back and Stage are blocked (`PopScope(canPop: !_saving)`). As today |
| Save failed, or its result is not known | `pedalSetupSaveFailed` or `pedalSetupSaveUncertain` in the message place. The draft is kept. As today |
| Saved | `pedalSetupSaved` in the message place, as the demo draws |
| A pedal's LED | The LED bars on the map stay live from `PedalCubit`, as today |
| A foot on a built-in pedal | No highlight on the cap. There is none today |
| A foot on a jack switch | One contact dot per switch on the jack tile, green while the contact is closed |
| The expression pedal moving | The position meter, which the demo draws and the app has |

Why the contact dot: the External pedals page shows it today on the large
drawing, and it is the only way on the console to check that a switch is
wired and of the type chosen. The large drawing goes; the check should not.
It is the one item in this table that is new drawing work. Without it the
jack tile is static and Part 2 is slightly smaller.

### O3. Sizes

The demo's value fields are 72 px high and its chips and small buttons 56
px. The app's are 96 and 64. On the console's screen a pixel is about
0.18 mm, so 56 px is about 10 mm, 64 px about 11.5 mm, 72 px about 13 mm,
and 96 px about 17 mm.

**Recommendation: build the editor under the map and the control dialog at
the demo's sizes, as constants that belong to this screen. Keep the app's
sizes everywhere else: the top bar, the title row's buttons, the Calibrate
page, and the pickers that Settings > MIDI also uses (the action sheet, the
destination page and the control page stay at 96 px rows).**

Why:

- The accepted layout does not fit at 96 and 64. The map, one row of
  fields and three rows of control tiles need the height the demo gives
  them.
- The pickers are shared with MIDI. Changing their row height changes a
  screen this issue does not own. So the pickers on the new screen have 96
  px rows where the demo draws 72. That is a stated departure from the
  demo, and the design round draws it that way.
- 56 px is the size to check by hand. The check on the console (see Device
  checks) happens before the first view part merges. If 56 px is too small
  for a finger, chips and small buttons go to 64 px; the layout has about
  28 px of spare height for that.

One more thing the smaller fields need: a test that every action name, in
English and in Spanish, fits the 497 px Press and Hold fields without
clipping.

### O4. Overlaps with open work

**Recommendation for each:**

| Issue | Overlap | What to do |
| --- | --- | --- |
| SEG-173 Hold time | Its stepper was placed in the header of the old Pedals page | Build SEG-173 after the first view part. Its placement is redrawn on the new screen in its own design round |
| SEG-150, SEG-155 default Custom map | Both change `PedalSetup.defaultCustom`, the default-map frame on Penpot page 08, and accepted behaviour 4.2 | No conflict in meaning. Whichever merges second rebases and renders its goldens again |
| SEG-65 session-owned mappings | See O1 | Do it after SEG-197, widened as O1 says. Comment on SEG-65 when O1 is answered |
| SEG-39 assignable actions | Accepted behaviour 4.8 says external assignments are edited in External pedals only. Its remaining parts add actions to the catalogue the pickers read | Amend 4.8 in the closing part. No change to SEG-39's parts |
| SEG-140 ask before dropping a draft | One page with a draft where there were two | Its guard goes on the one Pedals draft. Comment on SEG-140 |
| SEG-125 Effects page | The Pedal assignments button leaves the Effects page | Comment on SEG-125 so its frames drop the button |

### O5. Whether a built-in pedal's list has a stored on/off state

**Recommendation: no stored state. The list reads the rig, as described
under "Whether a list is on".**

Why: it is exactly today's behaviour for the default control, the LED stays
true after the player switches an effect by touch, and nothing new is
stored.

Alternative: a stored on/off flag per pedal, as a jack has. Then a press
after a touch edit can do nothing visible (the flag says off, the effect is
already off), and the LED can disagree with the effect.

### O6. What the FX face shows for a pedal with several controls

The FX face (Penpot page 10, frame 03) shows one target per pedal today.

**Recommendation: the first control's name, and "+N" when there are more,
lit by the list's reading. An empty list shows the pedal as inactive.**

Why: the face is read from standing height and has room for one name per
pedal. The whole list is one tap away on the Pedals screen. The string
`externalFeedbackMoreTargets` ("+{count} more") exists.

## Technical review, 2026-12-09

Three reviews read this plan against the code: one for simplicity, one for
the repo's layering and test conventions, one for the split. None found a
layering problem, and none reopened an owner decision. What they changed:

| Finding | What the plan did |
| --- | --- |
| A sealed `SwitchSource` type was not needed: the holder maps are already keyed by an `Object` | Dropped. The write path is keyed by the holder key a jack already has; a built-in pedal passes its `PedalBindingKey` |
| Renaming the five `External*` classes to `Switch*` touched about 26 files for no observable change | Dropped. The classes keep their names |
| "A missing `fx` key decodes to the default" was described as an existing rule. It is the rule for scalar fields only; collection fields do the opposite | The plan now says it is a new rule for this field, and why it is needed |
| Removing the session field one part after the code stops using it left a dead field on master | The session part moved ahead of the big part. It also removes conflict 15 earlier |
| A docs-only last part left the contract on master behind the app | Each part edits the section of accepted behaviour it changes. There is no docs-only part |
| The big part cannot be cut smaller | The four cuts that were tried, and what each breaks, are listed in Part 5 |
| A touch on the FX face, an accessible activation and the digit keys read the bindings, and the plan gave them no rule | Added under "FX mode" |
| The cubit's `emit` override would not tell the looper repository about a changed reach | Added under "The effects budget" |
| `const PedalSetup()`, equality and `copyWith` were not specified | Added under "Controls on a built-in pedal" |
| A session load also cancels gestures and forgets the last Custom actions, through the function the plan removes | `SessionControls.loadBindings` becomes `sessionLoaded()`, and `follow` keeps a callback for it |
| The first-install check for the FX Stop notice reads the stored bindings | It will read the setup and the retired boot mode only |
| The over-budget message is a notice today and the plan moved it without saying so | Said, with the new branch in `_save` |
| Removing `ExternalPedalArt` and its test would leave CI's segno-design clone and pin with no reader | The drawing stays, small, on the jack tile. Its test, the clone and the pin stay |
| Test files that will break were not named | Named per part: the session tests and fixture, the three binding test files to delete, the files that name removed symbols, a new `foot_fx_test.dart` |
| Four entries in the string tables were wrong | Corrected: `externalPanelControls`' one use, `externalContact` and `pedalSetupCrumb` kept, two more unused keys removed |
| Fourteen new public widget classes, four of them one-use text rows | Six new public widgets; one-use pieces are private classes in their parent's file |

Kept against a review suggestion, with the reason in the text: the "more"
place instead of a scrolling grid, the refusal at Add (`checkPedalSetupReach`),
and removing the session field with a format step instead of leaving it
empty.

A code review of the plan's PR, after the owner's approval, corrected four
facts against master at `d0ce0af71`: the session format step is 20 to 21,
not 19 to 20; the method that replaces `loadBindings` is named; and the
lists of who uses `PedalBindingKey.unbindable` and `BindingScope` are
complete.

Rechecked on 2026-12-15 against master at `613519d54`, after the
instruments work (SEG-57, SEG-109) merged. Nothing new uses the binding
types this plan removes. Three facts changed: the session format is now 22,
so the step is 22 to 23; the instrument controls dialog links to the
External pedals page; and the External pedals page refuses a While held
Press with a Hold beside it. The last two are in Part 2.

## Parts

One stack of five parts. Each merges on its own and leaves an app that
works. A part that removes a place to edit something adds its replacement
in the same part. Branches: `feat/one-pedals-screen-p1` to `-p5`. Each part
PR says `Refs SEG-197`; Part 5 says `Closes SEG-197`. Each part edits the
section of `docs/handoff/segno-app/accepted-behavior.md` whose behaviour it
changes, so the contract on master is never behind the app.

| Part | What | Needs |
| --- | --- | --- |
| 1 | One editor for the built-in pedals | Design round 1 |
| 2 | The jacks on the map; External pedals page removed | Part 1 |
| 3 | The console owns the FX pedal map; session field removed | nothing |
| 4 | The Controls write path takes a key and a list | nothing |
| 5 | The Controls list on the built-in pedals; old model and page removed | Parts 2, 3, 4 |

The order is view first, because the model change cannot merge before the
screen that edits it: FX mode would run lists that no screen can change.

### Design round 1 (before Part 1)

Penpot page "08 Pedal setup & LEDs": the new screen and its states. A
built-in pedal with the default control; a track pedal in bank B; a pedal
with eleven controls (the "more" place); a control that is unavailable;
MODE; BANK; a jack with a momentary switch, a latching switch, a dual
switch, an expression pedal, and no pedal plugged in; the control dialog
for an activation, a value and an expression range; the clear dialog; the
states under O2. `c/` notes on: what the screen replaces, the FX mode rule
(decision 4), the sizes (O3), and that the Controls list on a built-in
pedal ships with Part 5. Frames 01 and 02 of page 08 are replaced; 03, 04
and 05 (LED colors) stay.

Then a PR in segno-design that refreshes the snapshot
(`tool/penpot-snapshot`, commit `penpot/`), linked to Part 1's PR. The pin
in `.github/segno-design.sha` does not move in this stack: the one thing CI
reads from segno-design is the external switch study, and no part changes
it.

### Part 1: one editor for the built-in pedals

`feat/one-pedals-screen-p1`

- The Track controls and Custom controls tabs become the one Pedals tab:
  the map at three quarters, the editor heading, the gesture row, the
  Record and Mute field, MODE's editor, BANK's note, the title row.
- A built-in pedal shows no Controls heading and no grid until Part 5. The
  space is left empty, not filled with an empty heading.
- The External pedals button stays in the title row until Part 2, and the
  External pedals page works as before.
- No model or cubit change.
- Strings: the sub lines, the notes, `pedalSetupHoldValue`,
  `pedalSetupRecordMuteTracks`; the two tab keys and `pedalSetupTrackPress`
  go.
- Contract: accepted behaviour 4.1 and 4.2 (where each pedal setting is
  edited).

Tests:

- `test/control/pedal_setup_page_test.dart` rewritten for the one tab:
  selecting each kind of pedal shows its editor; Press, Hold, colours, the
  Record and Mute fields and MODE's fields each change the draft; BANK
  tapped twice shows bank B; Save sends one setup; Cancel restores; the
  load, unavailable, saving and failure states of O2.
- A fit test: every action name in `en` and `es` inside a 497 px field.
- Goldens (`test/screenshots/pedal_setup_screenshots_test.dart`):
  `pedal_setup_track`, `pedal_setup_track_bank_b`, `pedal_setup_rec_play`,
  `pedal_setup_stop`, `pedal_setup_mode`, `pedal_setup_bank`,
  `pedal_setup_unavailable`, `pedal_setup_saving`, `pedal_setup_track_es`.
  They replace `pedal_setup_tracks`, `pedal_setup_tracks_group`,
  `pedal_setup_custom_bank_b` and `pedal_setup_custom_default`. The LED,
  picker, clear and colour goldens stay.

### Part 2: the jacks on the map

`feat/one-pedals-screen-p2`

- The jack tiles on the map; the jack editor, the expression row, the
  Controls heading, grid and tiles, the control dialog. Add control and
  Change control go to the existing destination and control pages;
  Calibrate goes to the existing page.
- A jack's heading reads "Controls · N". "FX mode" appears in a heading
  only on a built-in pedal, from Part 5.
- The page's draft now owns `external`. One Save.
- The budget refusal at Save stays as it is (`fxBindOverBudget`), shown in
  the message place.
- The refusal of a While held Press with a Hold beside it stays for a jack's
  switch (`ExternalPedalSetup.heldPressConflict`,
  `pedalHeldPressConflict`): the message shows in the message place and Save
  stays off, as the page already does for a built-in pedal.
- `instrument_controls_dialog.dart` loses its External pedals button
  (`instruments_open_external`). Its built-in pedals button opens the Pedals
  page, which now holds both jacks.
- Removed: `ExternalPedalPage`, its route and navigator method, the
  External pedals button, `ExternalControlsEditor`, and `ExternalPedalArt`'s
  switch selection.
- Design: Penpot pages "09 External pedals" and "24 External pedals ·
  Function assignments". Frames the new screen replaces are deleted;
  frames still built (Calibrate, the destination page, the control page)
  stay, with a `c/` note that they are reached from page 08. The design PR
  lists them by name. Snapshot PR in segno-design, linked to this part's
  PR.
- Strings: `pedalControlsHeading`, the "more" strings, `externalPedalType`
  and its title; `externalPedalsTitle`, `externalPanelActions` and
  `externalPanelControls` go.
- Contract: accepted behaviour 4.6 and 4.8 (external assignments are edited
  on the Pedals screen).

Tests:

- The cases of `external_pedal_page_test.dart`,
  `external_controls_page_test.dart` and
  `external_expression_page_test.dart` move to the Pedals page: jack type,
  switch type, dual buttons, Press, Hold, On change, adding, changing and
  removing a control, conditions and values, calibration, the budget
  refusal, the not-connected state.
- New: the "more" place with 9, 10 and 17 controls; a contact dot follows
  `PedalState.ctrl`; one Save writes a change to a built-in pedal and a
  change to a jack together; an over-budget Save shows the message and
  keeps the draft.
- Also edited, because they open the External pedals page or its goldens:
  `test/control/mixer_catalogue_ui_test.dart`,
  `test/screenshots/external_pedal_screenshots_test.dart`,
  `test/settings/view/settings_home_page_test.dart`.
- Goldens: `pedal_setup_jack_single`, `_jack_latching`, `_jack_dual`,
  `_jack_expression`, `_jack_expression_empty`, `_jack_not_connected`,
  `_controls_more`, `_control_unavailable`, `_control_dialog_activation`,
  `_control_dialog_value`, `_control_dialog_range`, and `_jack_single_es`.
  The `external_pedals_*` goldens for the main page are removed; the ones
  for the Calibrate, destination and control pages stay under their names.

### Part 3: the console owns the FX pedal map

`feat/one-pedals-screen-p3`

This part does not depend on Parts 1 and 2. It comes before Part 5 so that
Part 5 does not leave a session field that nothing reads.

- A session stops carrying its own pedal map. `Session.pedalBindings` is
  removed; format 23 and its step; `SessionControls` loses
  `bindingsInForce` and `setBindingsInForce`, and `loadBindings` becomes
  `sessionLoaded()`; `SessionRepository`'s save functions and
  `SessionCubit` lose the argument.
- In the cubit and state: `sessionBindings`, `applySessionBindings` and the
  `promote` argument of `setGlobalBindings` go. `PedalBindingSet` is still
  the one model, and the console's set is the only one.
- Effects > Pedal assignments keeps working and now edits the only set.
  The study's conflict 15 is gone from this part on.
- `SessionControls.follow` takes `loaded:` in place of `loadedBindings:`,
  and `SessionCubit` calls `sessionLoaded()` where it calls `loadBindings`
  (see "The session file").
- Contract: accepted behaviour 6.9 (what a session recalls).

Tests:

- `packages/session_repository/test/`: `session_migration_test.dart` (a
  `v23_*` fixture and its generator are added as the current-schema
  fixture, and `v22_button_notes` joins the older fixtures as a file that
  must migrate; the assertions on `session.pedalBindings` go; a version 22 file
  with a non-empty `pedalBindings` loads and its map is not applied),
  `session_controls_test.dart`, `session_fingerprint_test.dart`,
  `session_repository_test.dart`, `session_test.dart`.
- `test/session/cubit/session_cubit_test.dart`,
  `test/session/session_mapping_test.dart`,
  `test/session/session_conversion_test.dart`,
  `test/app/application/app_runtime_test.dart`.
- `test/control/control_cubit_test.dart`: the session-set groups go; a new
  case that a session load still cancels a gesture in flight and forgets
  the last Custom action.
- `test/control/control_face_test.dart`: the `FxPedalAssignmentsPage` cases
  that promote or drop a session set go.

### Part 4: the Controls write path takes a key and a list

`feat/one-pedals-screen-p4`

- `_queueExternalControls` takes an `ExternalControls` list.
  `_queueExternalControls`, `_queueExternalWrite`, `_retireExternal` and
  their per-switch state are keyed by the holder key (see "One write path
  for a Controls list").
- No behaviour changes. No string changes. No goldens change.

Tests: `test/control/external_dispatch_test.dart` passes without edits. New
cases: two keys that hold the same target do not share a holder, and
retiring one leaves the other's hold in place.

### Part 5: the Controls list on the built-in pedals

`feat/one-pedals-screen-p5`

This part is larger than the others because the editor, the run time and
the removal of the old page cannot merge apart. Each cut that was
considered breaks a rule:

| Cut | What breaks |
| --- | --- |
| The field and the grid first, bindings kept | Two models for one thing: the grid edits a field FX mode does not read |
| The run time first, the old page kept | The old page edits a store nothing reads |
| The old page removed first | No way to edit FX assignments |
| The field alone first | A stored field nothing reads |

- Model: `PedalSetup.fxControls`, its stored form, the default, the
  helpers.
- Cubit: FX mode runs the lists; the on/off reading (O5);
  `checkPedalSetupReach`; reach; `removeFxAssignments`; `fxSwitches`.
- FX face: `projectFootFx` and `foot_fx_view.dart` (O6).
- View: the Controls heading and grid on the eight built-in pedals, with
  "Controls · FX mode · N" and the FX empty text; the refusal at Add.
- Removed: `PedalBinding`, `PedalBindingSet`, `BindingScope`, the cubit and
  state members and the tests listed under "What is removed",
  `pedal.bindings`, `FxPedalAssignmentsPage` and its body, route, navigator
  method, button, strings, tests and goldens.
- Design round 2: Penpot page "04 FX activation & pedal banks" (the frames
  for Effects > Pedal assignments are deleted, and the Effects page frame
  loses the button) and page 10 frame 03 (the FX face with a list). `c/`
  notes on both. Snapshot PR in segno-design, linked to this part's PR.
- Contract: the FX row of the function table in accepted behaviour
  section 4.
- Closing: the status entry in `docs/PROGRESS.md`, the Active threads row
  removed, the device checks recorded in the PR body, `Closes SEG-197`.

Tests:

- Model (`test/control/binding/pedal_setup_test.dart`): a missing `fx` key
  gives the default; an empty list stays empty; round trip; a malformed
  value throws; MODE and BANK keys are refused; Clear and Use default leave
  `fxControls` alone.
- Reach (`fx_assignments_test.dart`): both banks are counted; the default
  adds nothing.
- Cubit (`control_cubit_test.dart`, bloc tests): in FX mode a press runs
  the list; **in Custom mode the same press runs the Press action and does
  not touch the list's targets**; an empty list does nothing; the default
  control matches `toggleTrackChain`; Held and Released rows; a press after
  the effect was switched by touch (O5); bank changed while a pedal is
  down; leaving FX mode with a pedal down; a save over budget throws and
  stores nothing; `checkPedalSetupReach` throws and changes nothing; an
  effect removed clears its rows.
- FX face: a new `test/control/model/foot_fx_test.dart` (there is none
  today) for the role and label with no, one and several controls;
  `test/looper/view/foot_fx_view_test.dart` for a touch, a cancelled touch
  and an accessible activation; `test/looper/view/tracks_view_test.dart`
  for the digit key.
- Deleted with their subject: `test/control/binding/binding_scope_test.dart`,
  `pedal_binding_hold_test.dart`, `pedal_binding_set_test.dart`.
- Edited because they name removed symbols:
  `test/control/control_face_test.dart`, `external_dispatch_test.dart`,
  `rack_activation_dispatch_test.dart`,
  `test/looper/view/fx/fx_page_test.dart`,
  `test/screenshots/fx_screenshots_test.dart`,
  `settings_states_screenshots_test.dart`, `tracks_screenshots_test.dart`,
  `test/app/application/app_runtime_test.dart`.
- Widget: adding the first control to Stop; the over-budget message at Add;
  the default tile on a new console.
- Goldens: `pedal_setup_track` and the other built-in goldens rendered
  again with their Controls; `pedal_setup_track_controls_more`,
  `pedal_setup_stop_empty_controls`, `pedal_setup_over_budget`, and the
  FX face goldens. `fx_pedal_assignments` and `fx_pedal_assignments_bank_b`
  are removed.

### Rough size of each part

Changed lines with tests, goldens not counted.

| Part | Lines | Note |
| --- | --- | --- |
| 1 | about 2,000 | Rewrite of `pedal_setup_page.dart` (1,200 lines) and its tests |
| 2 | 3,500 to 4,000 | `external_pedal_page.dart` (1,800 lines) deleted, about 1,200 added, about 800 lines of tests moved |
| 3 | about 600 | |
| 4 | about 300 | |
| 5 | about 3,000 | About 1,400 deleted, about 1,200 added |

Part 2 has no smaller cut that works: the jack editor without the Controls
grid would leave a jack's controls with no screen to edit them.

## Device checks (on the console)

By hand, on the appliance, before the part named merges.

1. **Part 1.** A finger hits a 56 px chip and a 72 px field without
   touching its neighbour. If not, O3's fallback applies.
2. **Part 2.** A jack switch's contact dot follows the foot. An expression
   pedal moves the meter. One Save stores a pedal change and a jack change.
3. **Part 5.** With the default setup, FX mode behaves as before: each
   track pedal switches its track's effects. A control added to Stop runs
   in FX mode. The same pedal in Custom mode runs its Press and leaves the
   control's target alone. After switching an effect by touch, the pedal's
   LED follows and the next press inverts it.

## Risks

| Risk | What limits it |
| --- | --- |
| Part 5 is large | Parts 2, 3 and 4 take the widgets, the session field and the write-path change out of it. What is left is the model field, the FX mode branch and deletions |
| The 72 and 56 px sizes are too small on the console | Device check 1 runs before Part 1 merges, with a fallback that fits |
| A string key in the removal table is still used | The per-part check for unused and missing keys; `dart analyze` fails on a missing getter |
| `ControlCubit` grows | It shrinks: the binding path and its restore bookkeeping are larger than the FX mode branch that replaces them |
| A player loses FX assignments on update | Stated under "What goes away" and in the release note of Part 5 |

## Not in this plan

- The LED colors tab and Settings > MIDI. Both stay as they are.
- Hold time (SEG-173) and the default Custom map (SEG-150, SEG-155).
- Session-owned mappings (SEG-65), beyond what O1 decides.
- A feedback notice or card for a built-in pedal's press in FX mode. There
  is none today.
- The list running in every mode, and a Custom action "This pedal's
  controls". The owner did not choose them.
- Any change to the firmware, the pedal link or the engine.

## References

- SEG-197, SEG-196.
- `docs/brainstorm/2026-12-09-pedal-assignment-structure-brainstorm-doc.md`
  and `docs/brainstorm/ux-flow-audit-designs/pedal-mapping-demo.src.html`
  with its renders, on `docs/ux-flow-audit`.
- `docs/handoff/segno-app/accepted-behavior.md`, section 4.
- `.claude/rules/cubit-ownership.md`, `.claude/rules/layered-dependencies.md`.
