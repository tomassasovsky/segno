---
title: "feat: every Sound and Loop option, and pairing by QR code, in the companion app"
type: feat
date: 2027-01-01
issue: SEG-329
---

# Every Sound and Loop option in the companion app, and pairing by QR code

## Overview

The companion app gets the options of the console's Sound and Loop pages that it
lacks, and pairs by scanning a code. The owner approved the drawn screens on
1 January 2027: <https://claude.ai/artifact/Hi2P4jAj31NN2ThWUTMotD>. The screens
are built as drawn, with the app's current sliders, colours and components. The
examples are on SEG-329.

The work ships as 17 parts. Each is one PR, one behaviour or one screen, under
about 1,000 changed lines, and leaves `master` working.

## Problem

From the app a player can set levels, pans, mutes, pedals, sounds, the tempo and
the click. Where something plays, how a loop records, and everything about the
outputs still need the console's own screen. Pairing needs six typed digits.

## How it is built

The link, the mirror and undo stay as they are
(`docs/plan/2026-12-26-feat-companion-app-plan.md`).

- **New state has new keys, and new commands have new kinds.** The app ignores a
  key it does not know, and the console answers `unsupported` to a command it
  does not know. The fields of today's values do not change, so an app and a
  console that were not updated on the same day keep working, and
  `kCompanionProtocolVersion` stays 2.
- **A command carries the value, not a toggle**, so that a repeated or late one
  does no harm. The app's undo sends the old value, or the console's own step
  back (`EditUndo`) where one value cannot put everything back.
- **The console runs each command through the owner that its own screen uses.**
  No rule is written twice. A rule that only a widget has today moves into that
  owner or a pure function, and both callers use it.
- **A command is refused before it writes** while a session loads or saves, when
  a recording locks the setting, when its target is not on the rig, and, for an
  input, when its saved settings could not be read.
  Commands go through `WaitingEdits` where the mix owner is the writer, and
  through `BeatArea._set` where a `SettingsOwner` is. An owner that refuses in
  silence returns its outcome from then on, so the app never hears "ok" for
  nothing.
- **A key is complete when it ships.** The app ends the link when a field it needs
  is missing, so a later part adds a key and never a field.
- **The try-out console** (`PretendConsole`) learns each new key and command in
  the same part as the real one.
- **A wire value has a fixture** in `packages/companion_protocol/test/fixtures`,
  checked by both sides.

### New keys

| Key | Value | Part |
|-----|-------|------|
| `routing` | The outputs (bus, name, jacks) and, for each input, track, backing and click, the outputs it plays in | 1 |
| `outputs` | Level, balance, mute and mono of each output | 5 |
| `players` | Level and pan of backing and click | 5 |
| `listen` | Monitor through and solo of each track | 7 |
| `board/all`, `board/output:N`, and their `knobs/…` | The shared boards, in the value that other boards have | 8 |
| `spots` | Trails, fade time and direction of each spot | 10 |
| `footswitches` | The switch of each board and pedal, and which switches are plugged in | 11 |
| `recording` | How loops record: the defaults, what each track overrides, and what is locked | 14 |
| `playing` | How loops start, stop and play, in the same way | 16 |
| `loopMode` | The mode, the timing source and the rhythm tracks | 17 |

### New commands

| Commands | Console owner |
|----------|---------------|
| `playsIn(source, output, on)` | `MonitorCubit` rules, `MixSettingsCoordinator`, `BackingSettings`, `TempoSettings` |
| `outputLevel`, `outputBalance`, `outputMute`, `outputMono` | `MixSettingsCoordinator` |
| `backingLevel`, `backingPan`, `clickPan` | `BackingSettings` |
| `hearLive`, `monitorThrough`, `solo` | the input monitor rules, `FxEdits`, `MixSettingsCoordinator` |
| `name`, `trails`, `fadeTime`, `fadeUnit`, `direction`, `footswitch` | `InputsCubit`, `TracksCubit`, `FxEdits`, `FadeSettings`, `LooperRepository`, `ControlCubit` |
| `pedalSwap`, `pedalCopy`, `pedalReset`, `pedalTime` | `FxEdits` |
| `soundSave(name, replacing)`, `soundRename`, `soundDelete` | `FxPresetsCubit`, which refuses a taken name itself from then on |
| one per Loop setting that has none yet, with a track or none | `TempoSettings`, `RecordSettings`, `RecordTimingSettings`, `PlaybackSettings`, `TrackTransportSettings` |
| `loopMode(mode, gate, tracks)`, `timingSource(track, stops)` | `RecordSettings`, `LooperRepository` |

### Owners that move

`OutputsCubit` and `FxPresetsCubit` are built in the widget tree, where the
bridge cannot reach them. Each moves into `AppRuntime`, as `InputsCubit` is, in
the part that first needs it. A second instance is not an option: each keeps its
own copy of what is saved.

`MonitorCubit` stays. It follows the repository, and what the bridge needs from
it is one rule: an input that is off is heard once it gets an output, and a pair
moves together. That rule becomes `lib/app/monitor_routing.dart`,
beside `monitor_mute.dart`, which already has this shape and both callers.

A mode change that waits for a take to end is held by `RecordOptionsCubit`, which
lives in the widget tree. That hold moves into `RecordSettings`, used by the cubit
and by `LoopArea`.

### Decisions

| Situation | Decision |
|-----------|----------|
| An input that is off | Shown as playing nowhere. Tapping an output turns it on in that output alone, and Undo turns it off again, as on the console. |
| A source that plays nowhere | Allowed. The dialog says "Nobody hears … now." |
| An output that the interface lacks | Refused with `notFound`. A bit that a session kept can still be removed. |
| An interface with one pair, or with eight | One card or column for each output. The table scrolls sideways when the columns do not fit, and the names stay. |
| Names | The console's own: what the player called them, or "Outputs 1–2". "Main" and "Monitor" in the drawing are names a player gave. |
| A setting locked by a recording | Dimmed, as in the app today. The console refuses it too. |
| No console, or the link drops | The pages and dialogs behave as today: dialogs of a board that is gone close. |
| Solo | Not saved, as on the console. Every view that shows tracks marks one the way the console does. |
| Fade unit | One for all tracks, as on the console. Changing it on one track changes all. |
| Direction | The command says forward or reverse. The console compares, then uses its own toggle. |
| Footswitch | One target for a switch and one switch for a target, as on the console. Only plugged-in switches are offered. "None" is offered where the console offers it. Undo is the console's own step back. |
| Trails | Only for a board that has pedals. |
| Copy to | To the end of the target's board. |
| Loop mode while something plays | The app shows the drawn question. The command carries what the player agreed to, and the console refuses it when that is no longer what would happen. A switch that waits for a take to end is dropped when the question closes or the link ends. Undo brings back the mode and the cleared loops. |
| Tap tempo | Timed in the app and sent as a tempo, so the network's delay does not change it. |
| The Loop tab | It watches no page of its own. An older console ends the link when it is sent a page name it does not know. |
| Saving a sound on a track with several inputs | The chain that the console saves (`_soundHome`). Delete asks first, as on the console. |
| An output that is off in Audio setup | Shown as on the console's own menu. |
| Mute for backing and click | The console has no such setting, and the drawing has the button. Ask the owner before part 6. |

### Pairing by QR code

The console shows a code that holds what the app needs to reach it and to know
that it is the right one:

`segno:pair?v=1&id=<console id>&code=<six digits>&at=<host:port>[&at=…]`

- `id` is the SHA-256 of the console's certificate, which is its id today.
- The app says hello at all addresses at once, keeps the first whose certificate
  has that id, and runs the SPAKE2 exchange it has now with the code. Nothing about
  the exchange changes.
- The code in the picture is the one in digits. It changes with them every two
  minutes and after use, and is shown only while the page is open. Neither side
  logs it.
- The format is in `companion_protocol` (`PairingLink`), used by both sides. What
  is not such a link is ignored while the camera looks on. A link whose version
  is newer says to update the app.
- While the console has no address, it shows the digits and says that it is not on a
  network, in place of the picture.
- A device that is paired already connects, and uses the code only when the console
  has forgotten it.
- The picture is drawn with `qr` (BSD-3, pure Dart) and a painter: dark on white,
  with a margin of four modules. The app reads it with `flutter_zxing` (MIT, with
  the Apache-2.0 C++ reader it wraps), which needs no network. `mobile_scanner` is out: on
  Android it brings Google's closed ML Kit into a GPL app.
- The camera is off except on the scan page. Without permission or a camera, that
  page says so and offers the typed code. A device without a camera can install
  the app.

## Implementation Phases

Each phase below is one PR, built in order. Phase 3 depends on nothing before it,
and phase 4 only on phase 3. A phase that adds a command also adds it to the
try-out console, and to `control_values.dart` and `console_mirror.dart` when the
app undoes it by sending the old value.

### Phase 1: Routing on the link

- **Status:** Not started
- **Scope:** The console says where every source plays and changes it. `OutputsCubit` moves into `AppRuntime`. Nothing on a screen changes.
- **Files touched:** `packages/companion_protocol/lib/src/{state_keys,state_value_routing,command}.dart`, `lib/companion/application/routing_area.dart`, `lib/app/monitor_routing.dart`, `lib/audio_setup/cubit/monitor_cubit.dart`, `lib/app/application/app_runtime.dart`, `lib/app/view/app.dart`, `apps/companion/packages/console_link_client/lib/src/`
- **Acceptance criteria:** Against the native engine, one command moves an input, a stereo pair, an instrument, a track, backing and the click to another output and back. It is refused for an output or a source that is not there and while a session loads. An input that is off is heard once it gets an output, in that output alone, and Undo turns it off again. Two quick taps both count.
- **Validation:** routing_area tests, companion_protocol suite, run_companion_tests.sh; `dart analyze` and `dart run tool/check_no_widget_methods.dart` are clean

### Phase 2: Where it plays, in the app

- **Status:** Not started
- **Scope:** The Outputs table, "Where … plays", and the name under the speaker of an input's or a track's board. The Outputs button on Sounds and on Mix.
- **Files touched:** `apps/companion/lib/outputs/`, `apps/companion/lib/sounds/view/sounds_header.dart`, `apps/companion/lib/sounds/board/`, `apps/companion/lib/mix/view/mix_page.dart`, `apps/companion/lib/l10n/arb/`
- **Acceptance criteria:** A tap in the table moves the source at once, Undo puts it back, and the dialog, the table and the name under the speaker agree. Screenshots match `outputs` and `where-*` of the drawing, without "Hear it live" and "Monitor through", which come in phase 7.
- **Validation:** apps/companion tests in test/outputs, test/sounds, test/mix; `dart analyze` and `dart run tool/check_no_widget_methods.dart` are clean

### Phase 3: The QR code on the console

- **Status:** Not started
- **Scope:** Settings, Phones and tablets shows the code as a picture beside the digits.
- **Files touched:** `packages/companion_protocol/lib/src/pairing_link.dart`, `lib/companion/view/companion_settings_page.dart`, `packages/companion_repository/lib/src/companion_state.dart`, `pubspec.yaml`
- **Acceptance criteria:** The picture decodes to a link with this console's id, code and addresses. It changes with the digits, and it is gone when the page closes. The state's text still leaves the code out.
- **Validation:** pairing_link tests, companion_settings_page tests; `dart analyze` and `dart run tool/check_no_widget_methods.dart` are clean

### Phase 4: Scan in the app

- **Status:** Not started
- **Scope:** "Connect to Segno", "Scan the code" and "Type the code" as drawn. The list of consoles, the typed address, Forget, the try-out console and the license page stay reachable.
- **Decided while building:** The camera's picture is a widget, so one widget of the app, `CodeCamera`, holds `flutter_zxing`. There is no scanner package of our own. A scan always pairs, also on a device that is paired already: the console keeps one entry for each device.
- **Files touched:** `apps/companion/packages/console_repository/`, `apps/companion/lib/connect/`, `apps/companion/android/app/src/main/AndroidManifest.xml`, `apps/companion/ios/Runner/Info.plist`
- **Acceptance criteria:** Scanning pairs and connects with no typing. A code of another console at that address, an old code, no answer, no permission and no camera each say what to do. The camera is off on every other page.
- **Validation:** apps/companion tests in test/connect; manual: scan the console with the tablet; `dart analyze` and `dart run tool/check_no_widget_methods.dart` are clean

### Phase 5: Outputs, backing and click on the link

- **Status:** Not started
- **Scope:** Level, balance, mute and mono of each output; level and pan of backing; pan of the click.
- **Files touched:** `packages/companion_protocol/lib/src/{command,state_value_routing}.dart`, `lib/companion/application/routing_area.dart`, `apps/companion/packages/console_link_client/lib/src/pretend_rig.dart`
- **Acceptance criteria:** Each value is set, saved and read back against the native engine, and refused outside its range or for an output that is not there.
- **Validation:** routing_area tests, run_companion_tests.sh; `dart analyze` and `dart run tool/check_no_widget_methods.dart` are clean

### Phase 6: Mix: inputs and outputs

- **Status:** Not started
- **Scope:** The second view of Mix, with inputs, backing, click and outputs.
- **Files touched:** `apps/companion/lib/mix/`
- **Acceptance criteria:** Every fader, pan and mute of the view works and can be undone. Screenshots match `mix-all`. The owner has answered what the mute of backing and click does.
- **Validation:** apps/companion tests in test/mix; `dart analyze` and `dart run tool/check_no_widget_methods.dart` are clean

### Phase 7: Hear live, Monitor through and Solo

- **Status:** Not started
- **Scope:** The link and the app: the rows in "Where … plays", and Solo in a track's header.
- **Files touched:** `lib/companion/application/routing_area.dart`, `lib/app/monitor_routing.dart`, `apps/companion/lib/outputs/`, `apps/companion/lib/sounds/`
- **Acceptance criteria:** Each is set from the app and follows the console. Solo ends when it is tapped again. Screenshots match `where-input`, `where-track` and `fx-track`.
- **Validation:** routing_area tests, apps/companion tests in test/outputs and test/sounds; `dart analyze` and `dart run tool/check_no_widget_methods.dart` are clean

### Phase 8: All tracks and the output boards on the link

- **Status:** Not started
- **Scope:** Two new kinds of board, with pedals and sounds, on the console side and in the try-out console.
- **Files touched:** `packages/companion_protocol/lib/src/board_place.dart`, `lib/companion/application/{effect_boards,board_infos,fx_area}.dart`, `apps/companion/packages/console_link_client/lib/src/`
- **Acceptance criteria:** Against the native engine, every pedal edit and its undo works on both kinds of board, and survives a restart.
- **Validation:** fx_area tests, companion_protocol suite, run_companion_tests.sh; `dart analyze` and `dart run tool/check_no_widget_methods.dart` are clean

### Phase 9: All tracks and the output boards in the app

- **Status:** Not started
- **Scope:** The boards at the end of the strip, with level, Mute, Stereo or Mono, and "What plays in …".
- **Files touched:** `apps/companion/lib/sounds/`, `apps/companion/lib/outputs/`
- **Acceptance criteria:** Each board opens, is edited and is undone. Screenshots match `fx-all`, `fx-main` and `plays`.
- **Validation:** apps/companion tests in test/sounds and test/outputs; `dart analyze` and `dart run tool/check_no_widget_methods.dart` are clean

### Phase 10: More for a spot

- **Status:** Not started
- **Scope:** The "…" sheet: what is plugged in, name, Records from, fade time, direction and trails. On a phone also Solo, Mute and Outputs.
- **Files touched:** `packages/companion_protocol/lib/src/state_value_spots.dart`, `lib/companion/application/spot_area.dart`, `apps/companion/lib/sounds/dialogs/`
- **Acceptance criteria:** Each option is set from the app and refused with a reason when the console would. Screenshots match `spot-*`, without the footswitch row.
- **Validation:** spot_area tests, apps/companion tests in test/sounds; `dart analyze` and `dart run tool/check_no_widget_methods.dart` are clean

### Phase 11: Footswitches

- **Status:** Not started
- **Scope:** "Footswitch in FX mode" for a board and for a pedal. The rule that writes the two stores moves out of `board_footswitch.dart`, and so does the one that says which switches are plugged in.
- **Files touched:** `lib/control/binding/`, `lib/looper/view/sound/board/board_footswitch.dart`, `lib/companion/application/spot_area.dart`, `apps/companion/lib/sounds/dialogs/`
- **Acceptance criteria:** Choosing a switch takes it from what had it, on the console too. The console's own page behaves as before.
- **Validation:** board_footswitch tests, spot_area tests; `dart analyze` and `dart run tool/check_no_widget_methods.dart` are clean

### Phase 12: Swap, copy, reset and time of a pedal

- **Status:** Not started
- **Scope:** The actions in the knobs dialog, and Free or Follows the beat.
- **Files touched:** `lib/companion/application/fx_area.dart`, `lib/looper/application/fx_edits.dart`, `lib/looper/view/sound/board/board_closeup.dart`, `apps/companion/lib/pedals/dialogs/knobs_dialog.dart`
- **Acceptance criteria:** Each action works on every kind of board and can be undone. Screenshots match `knobs`, `swap` and the copy picture.
- **Validation:** fx_area tests, apps/companion tests in test/sounds; `dart analyze` and `dart run tool/check_no_widget_methods.dart` are clean

### Phase 13: Saved sounds

- **Status:** Not started
- **Scope:** Save this sound, Rename and Delete in the sound picker. `FxPresetsCubit` moves into `AppRuntime`.
- **Files touched:** `lib/looper/cubit/fx_presets_cubit.dart`, `lib/companion/application/{fx_area,effect_sounds}.dart`, `apps/companion/lib/sounds/dialogs/pick_sound_dialog.dart`
- **Acceptance criteria:** A sound saved in the app is in the console's list at once, and the other way round. A name that exists asks before it replaces. Screenshots match `sounds`.
- **Validation:** fx_area tests, fx_presets_cubit tests, apps/companion tests in test/sounds; `dart analyze` and `dart run tool/check_no_widget_methods.dart` are clean

### Phase 14: Recording settings on the link

- **Status:** Not started
- **Scope:** What decides how a loop records, for all tracks and for one track, in a new `LoopArea`: when a take starts, Count-in, First sound, the second press, the first loop length, and older layers. The lock that only the second-press widget has moves into `RecordSettings`, and the setters that return nothing return an outcome.
- **Files touched:** `packages/companion_protocol/lib/src/{command,state_value_loop}.dart`, `lib/companion/application/loop_area.dart`, `lib/looper/application/record_settings.dart`, `lib/looper/view/loop_settings/`, `apps/companion/packages/{console_link_client,console_repository}/lib/src/`
- **Acceptance criteria:** Each setting is set, cleared to the default on one track, saved and read back against the native engine, and refused when a recording locks it. A track length is refused with `locked` in Multi. Only one of Count-in and First sound is on.
- **Validation:** loop_area tests, record_settings tests, run_companion_tests.sh; `dart analyze` and `dart run tool/check_no_widget_methods.dart` are clean

### Phase 15: The Loop tab, with tempo and recording

- **Status:** Not started
- **Scope:** The page for all tracks and for one track, with the cards "Tempo and click" and "Recording". Tempo, signature, click and take start use the commands that exist.
- **Files touched:** `apps/companion/lib/loop/`, `apps/companion/lib/app/{app_tab.dart,router/routes.dart,view/app_tab_look.dart}`
- **Acceptance criteria:** Every setting of the two cards can be changed and undone. "Use default" and "N of its own" are right. In Multi, a track's length is dimmed and says that Multi shares one length. Screenshots match `loop`, `loop-track` and `loop-sig` for these cards.
- **Validation:** apps/companion tests in test/loop; `dart analyze` and `dart run tool/check_no_widget_methods.dart` are clean

### Phase 16: Starting, stopping and playing

- **Status:** Not started
- **Scope:** The cards "Starting and stopping" and "Playing", on the link (key `playing`) and in the tab.
- **Files touched:** `packages/companion_protocol/lib/src/{command,state_value_loop}.dart`, `lib/companion/application/loop_area.dart`, `apps/companion/packages/{console_link_client,console_repository}/lib/src/`, `apps/companion/lib/loop/`
- **Acceptance criteria:** Each setting is set, cleared to the default on one track, saved and read back, and can be undone. Screenshots match `loop` and `loop-track`.
- **Validation:** loop_area tests, apps/companion tests in test/loop, run_companion_tests.sh; `dart analyze` and `dart run tool/check_no_widget_methods.dart` are clean

### Phase 17: Loop mode and timing source

- **Status:** Not started
- **Scope:** The five mode cards, their questions, the rhythm tracks and the timing source, on the link and in the app. Closes SEG-329.
- **Files touched:** `lib/companion/application/loop_area.dart`, `lib/looper/application/record_settings.dart`, `lib/looper/cubit/record_options_cubit.dart`, `packages/companion_protocol/lib/src/{command,state_value_loop}.dart`, `apps/companion/packages/console_link_client/lib/src/`, `apps/companion/lib/loop/`
- **Acceptance criteria:** Each answer does what the question said, and nothing is cleared or stopped that it did not name. A change on the console while the question is open updates or closes it. Screenshots match `loop-band`, `loop-mode` and `loop-mode2`.
- **Validation:** loop_area tests, apps/companion tests in test/loop; `dart analyze` and `dart run tool/check_no_widget_methods.dart` are clean

Tests run through the Very Good CLI MCP `test` tool, with the package in
`directory` and the files in `paths`. Each screen also has pictures in
`apps/companion/test/screenshots`, in the sizes and states the suite has, looked
at beside the drawing and attached to the PR.

## Success Criteria

```success-criteria
GOAL: every Sound and Loop option of the console can be set from the companion app, and a device pairs by scanning a code.

SUCCESS CRITERIA:
- The app's packages pass with their coverage floors | verify: bash tool/run_companion_tests.sh
- The app, the console's companion suites and the protocol pass | verify: gh pr checks <PR> --required
- No Dart warning, and no method returns a widget | verify: dart analyze && dart run tool/check_no_widget_methods.dart
- Every option in the table on SEG-329's drawing can be set from the app | verify: manual 1. Open each dialog and page of the drawing in the app. 2. Change each option. 3. See it on the console. 4. Undo it.
- Scanning pairs a device | verify: manual 1. Forget the device on the console. 2. Open Settings, Phones and tablets. 3. Scan in the app. 4. The app says it is connected.

NON-GOALS:
- Options that the console does not have: solo of an input or an output, a threshold for First sound
- Renaming or adding outputs, and the Audio setup pages
- Opening the app from the phone's own camera
- Editing the console's pages, other than Phones and tablets

VERIFICATION COMMAND: bash tool/run_companion_tests.sh && dart analyze && dart run tool/check_no_widget_methods.dart
```

## Risks

- **SEG-226 (open PR 2173) adds a record option.** Check it before phase 14. If it
  has merged by then, the Loop tab needs its option drawn and approved first.
- **SEG-246 works on Solo and Note or Time on the console.** Check it before
  phases 7 and 12.
- **Changing where something plays is heard on stage.** Phase 1 has the same
  order as the console: the output first, then whether it is heard.
- **The camera library** is the only new native code in the app. It sits behind
  one widget, `CodeCamera`. Its first use needs a real phone: a simulator
  has no camera.
- **The console and the tablet are shared with other sessions.** Ask the session
  that started this one before installing anything on either.

## References

- Console side: `lib/companion/application/mix_area.dart`,
  `beat_area.dart`, `fx_area.dart`
- Console rules: `lib/looper/view/sound/board/board_edits.dart`,
  `lib/looper/view/loop_settings/`, `lib/looper/view/edit_panel/edit_mix_tabs.dart`
- App side: `apps/companion/packages/console_repository/lib/src/`
- Pairing: `docs/plan/2026-12-31-feat-companion-encrypted-link-plan.md`
