---
title: "feat: Segno companion app for tablets and phones"
type: feat
date: 2026-12-26
issue: SEG-295
---

<!-- cspell:words soloud bonsoir wakelock xruns xrun AOT usbmuxd Avahi avahi dropbear coalesces Coalesce mixdown resampled Harmonizer MagicPad Honor Equatable equatable mocktail prefaulter unawaited arb ecell retime retimed deinterlace unarmed keystore unmutes unmute backpressure apksigner unpaced -->

# Segno companion app: implementation plan

Every `file:line` below was read at master `a0c206761`. Paths are relative to the repo root. Shorthand: `LR` =
`packages/looper_repository/lib/src/looper_repository.dart`, `MSC` = `lib/app/mix_settings_coordinator.dart`, `CC` = `lib/control/cubit/control_cubit.dart`, `PR` =
`packages/performance_repository/lib/src/performance_repository.dart`, `FX` = `lib/looper/cubit/fx_cubit.dart`, `TS` = `lib/looper/application/tempo_settings.dart`,
`SC` = `lib/session/cubit/session_cubit.dart`.

## Overview
A Flutter app for Android and iOS that controls a real Segno over the local network: levels, pans, mutes, pedals, tempo, pads, the words of the song, the set, and
the recorded takes, which it can edit and export. The console gains a small server, off by default, and one setup page. Thirty-seven phases, each one
commit, ship as eight stacked draft PRs; phase 36 (the image change) is a PR of its own, 37 (USB cable) waits for a hardware try.

- Approved drawing: <https://claude.ai/artifact/SHHXF1pWNG2NYztVTMMMbj>. Its source is in `/tmp/claude-0/s/085193240932/scratchpad/demo`, its screenshots in
  `/tmp/claude-0/s/085193240932/scratchpad/spec/shots`.
- Reasons and direction: `docs/brainstorm/2026-12-25-companion-app-brainstorm-doc.md`.
- Research notes: `/tmp/claude-0/s/085193240932/scratchpad/notes/`. Each phase names the ones its agent reads. They are session files; what a later reader needs is
  in this plan.

## Problem Statement
The console stands on the floor. Changing a level, a pedal's knob or the song means bending down in the middle of a set. The words of a song are on paper. A finished
take can only be listened to on the console or copied to a computer. A tablet at chest height solves all three, if it talks to the real console and never disturbs
its sound.

## Proposed Solution
- `packages/companion_protocol`: the wire contract, pure Dart, used by both sides.
- Console: `companion_server_client` (dart:io), `companion_repository`, a bridge under `lib/companion/`, a cubit and a "Phones and tablets" page.
- App: `apps/companion`, with its own packages under `apps/companion/packages`.
- Every remote write ends in the owner the console's own screen uses, so saving, gating and undo on the console hold.

### Not in this version
Drum patterns, fills, rolls, snap to beat (engine work, own follow-up issue). Re-rendering pedals in Edit. Findings about late loops or stray hits. "As a song on
Segno". Rename and delete of takes from the app, solo, output levels, recording from the app: none is drawn. Downloading only a stretch of a take. Web. A control
with nothing behind it is not shown.

## Technical Approach

### Packages and layers
| Package | Layer | Depends on | Exists for |
|---|---|---|---|
| `packages/companion_protocol` | contract | `equatable`, `audio_values` | messages, state models, codec, `ClockSync` |
| `packages/companion_server_client` | data client | protocol | HTTP and WebSocket server over `dart:io` |
| `packages/companion_repository` | repository | protocol, server client, `crypto` | pairing, sessions, diffing, limits |
| `packages/pedal_art` | UI | Flutter | the drawn pedals, moved out of `lib/looper/view/fx/stomp/` |
| `lib/companion/` | bridge, cubit, page | AppRuntime's owners, the repository | the console side |
| `apps/companion/packages/companion_ui` | UI | Flutter | tokens as `ThemeExtension`s, widgets of the demo |
| `.../console_link_client` | data client | protocol | WebSocket, HTTP, downloads; also the pretend console |
| `.../discovery_client` | data client | `bonsoir` | finds `_segno._tcp` |
| `.../token_store_client` | data client | `flutter_secure_storage` | one token per console, this device's install id |
| `.../document_store_client` | data client | `path_provider` | JSON documents and folders in app support |
| `.../screen_client` | data client | `wakelock_plus` | keeps the screen on |
| `.../share_client` | data client | `share_plus` | the system's share sheet |
| `.../take_player_client` | data client | `flutter_soloud` | plays files on a shared clock |
| `.../console_repository` | repository | link, discovery, token, document clients | connection, mirror of the console, commands, undo |
| `.../songs_repository` | repository | document client | songs, set, parts, words, the current song |
| `.../takes_repository` | repository | link, document, player, share clients | download, listen, trim, balance, send |
| `.../edit_repository` | repository | document, player clients, `daw_export`, `wav_codec` | edit model, playback schedule, mixdown |
| `.../screen_repository` | repository | screen client | who needs the screen on |

The protocol is a contract package like `audio_values`: values and codecs, no source of data, so a data client may depend on it. `companion_repository` may not
import `settings_repository`; it takes a `CompanionDeviceStore` port that `lib/companion/application/` implements over `SettingsRepository`. No app repository
imports another: where a feature needs two, its cubit joins them. A repository re-exports with `show` the client's value types that its callers need
(`ServedFile`, `ConsoleAddress`, `ConsoleAccess`, `FoundConsole`), as `packages/wifi_repository/lib/wifi_repository.dart` does, and never a client class. Nothing in
`apps/companion` may reach `segno_engine`: the companion CI job installs no ALSA headers, so a leak fails the build.

**Console composition.** `lib/app/run_segno.dart` constructs `CompanionServerClient` through `package:companion_repository/system.dart` (the shape of
`packages/wifi_repository/lib/system.dart`), after the readout branch has returned. `App` takes a nullable `CompanionRepository` like its other optional
repositories. `AppRuntime` builds the bridge. The root pubspec has the repository and the protocol under `dependencies`. The client goes under `dev_dependencies`,
and only when a root test imports it.

**App composition.** `apps/companion/lib/app/run_companion.dart`, called by both flavor mains, is the one file that constructs clients. It builds one
`RoutingConsoleLinkClient`, which sends each call to the socket client or to the pretend console by its address, so repositories hold one link client and never
choose. `App` provides the five repositories above the router, and the two cubits that outlive a page: `PlayingCubit` (which song, following the console) and
`DownloadCubit` (the running download). Every other cubit is created in its page's `BlocProvider(create:)`.

### Rules both sides keep
1. The server never takes the app down: every listener, handler and unawaited future catches. A failed bind is a state.
2. It starts after the first frame, unawaited, so `BootReadiness` never waits for it.
3. It allocates little: nothing is sent while nothing changes, one frame per 33 ms at most, no whole-state JSON per tick.
4. Memory traffic, not CPU, slows the audio callback (`docs/PROGRESS.md`, #1914). Downloads read 64 KiB at a time, paced, one per device, and stop while a take is
   armed. A take's picture is computed only while nothing plays, and kept.
5. The console never calls `LR.state` (:2580) on a timer: it walks the FFI. It uses `lastState` (:2598).
6. The app ignores the console's value for a control while a finger holds it. A held control's text is the console's newest.
7. A pairing code or a token never reaches a log, an error text or a crash report.

## Protocol, version 1
`kCompanionProtocolVersion = 1`, `kCompanionPort = 7346`, service type `_segno._tcp`. The protocol is HTTP/1.1 plus one WebSocket over any two-way byte stream. Over
Wi-Fi the app dials the console. Over USB the console may dial the app: the app then returns the accepted socket from `HttpClient.connectionFactory`
(`ConnectionTask.fromSocket`), and nothing below changes.

### HTTP routes
Bodies are JSON in UTF-8. Every route but the first two needs `Authorization: Bearer <token>`. Errors carry `{"reason": "<name>"}`.

| Route | Reply | Errors |
|---|---|---|
| `GET /hello` | `{protocol, consoleId, consoleName, pairing}`; `pairing` = the code page is open | |
| `POST /pair` `{code, deviceName, installId}` | `{consoleId, consoleName, deviceId, token}` | 403 `pairingClosed`, 403 `wrongCode`, 429 `slowDown`, 400 `badMessage` |
| `GET /ws` upgrade, compression off | the WebSocket | 401 `unknownDevice`, 429 `tooManyDevices` |
| `GET /takes/<id>/files` | `{files: [{name, bytes, etag, frames?}], sampleRate}` | 404 `notFound` |
| `GET /takes/<id>/files/<name>` | the bytes; `Accept-Ranges`, `ETag`, `Content-Length`; honours one `Range` and `If-Range` | 404, 416, 503 `takeRunning` with `Retry-After: 5` |
| `GET /takes/<id>/peaks` | 512 bytes, 0..255, of the stereo mix | 404, 503 `takeRunning` or `playing` with `Retry-After: 5` |

- A request with an `Origin` header gets 403: no web page may talk to the console. No CORS headers, ever.
- Other methods 405, other paths 404, a body over 4 KiB 413, headers not done in 5 s: the socket closes.
- `<id>` and `<name>` are looked up in a list the console made. They are never joined to a path. The list holds `performance.json`, `events.log`, `stems/stems.json`,
  `stems/{wet,dry}/*.wav` and the manifest's master and heard input parts. The app runs as root (no `User=` in the unit), so this rule has its own tests: `..`,
  `%2e%2e`, absolute paths, symlinks.
- `ETag` = `"<bytes>-<mtime in µs>"`. A stem rendered again gets a new one, so `If-Range` restarts the download.
- One download per device, the newest wins: a new file request ends that device's older one. After a Wi-Fi drop the console may still hold the old, half-open one,
  and it must not refuse the resume.
- The console takes no guard for a download. The id is looked up on each request, so a renamed take goes on, a deleted one answers 404 and the app says so. A file
  already open reads to its end.
- 401 means "pair again", on any route and on the upgrade.

### Pairing
1. The console page opens: the repository makes a 6-digit code from `Random.secure()`. It lasts 2 minutes. While the page is open a new one replaces it at once when it
   expires, when it was used, and after five wrong tries. Closing the page ends it. So the tablet and the phone pair in one visit.
2. More than one try a second answers `slowDown`.
3. A right code makes a 32-byte token, base64url, sent once. The console stores its SHA-256 with `deviceId`, `installId`, name and pairing day, and the page says
   "<name> connected".
4. A device is its `installId`, random and made once by the app. Pairing again with the same one replaces its record. If the reply was lost, the same `installId` may
   use the same code again for 30 s and gets a fresh token.
5. Forget on the console drops the record and closes the device's socket with `forgotten`.
6. `consoleId` is 16 random bytes in hex, made once and kept in settings. The console's serial is not sent. A `deviceName` has at most 40 characters.

Pairing keeps strangers' apps out. It is not security: the link is plain text, the image has no firewall, and root SSH login has an empty password. The page and the
README say what it does, not more.

### Frames
One JSON object per text frame, with its type in `t`. Limits: 64 KiB from the app, 1 MiB from the console. A frame that is too long, is binary, is not JSON or lacks
a required field closes the link with `badMessage`. Unknown fields are ignored. An unknown `t` is ignored by the app. An unknown command answers `unsupported`.

| From | `t` | Fields | Meaning |
|---|---|---|---|
| app | `hello` | `protocol`, `app` (version), `language` (`en`, `es`) | first frame, within 3 s |
| console | `welcome` | `protocol`, `consoleId`, `consoleName`, `boot` | `boot` = random per console start |
| console | `snapshot` | `rev`, `state` | the whole state, once, right after `welcome` |
| console | `patch` | `rev`, `state` | changed keys only; `null` removes a key |
| app | `watch` | `page`, `board?` | what is on screen: `mix`, `sounds`, `beat`, `words`, `songs`, `takes`, `edit`, `none` |
| app | `do` | `id`, `rev`, `at`, `kind`, fields of the kind | a command |
| console | `result` | `id`, `status` (`ok`, `refused`, `failed`), `reason?`, `undo?` | exactly one per command |
| console | `meters` | `tracks` [0..255], `inputs` {id: 0..255} | highest peak since the last one |
| console | `anchors` | `at`, `loop?`, `tracks` {ch: anchor} | where the playheads are, below |
| console | `wave` | `ch`, `peaks` | base64 of 0..512 bytes, the whole picture of that track |
| both | `clock` | app `{t1}`, console `{t1, t2, t3}` | clock sync and heartbeat |
| both | `bye` | `reason` | said just before closing |

`bye` reasons: `wrongVersion` (with the console's `protocol`), `forgotten`, `turnedOff`, `shuttingDown`, `badMessage`, `replaced` (the same device connected again),
`closing` (the app).

Versions: equal numbers talk. Different numbers get `bye wrongVersion` in place of `welcome`, and the app shows which side to update. A field may be added within a
version. A field never changes meaning within one.

### State keys
The state is a flat map from key to value. A patch carries the whole new value of each changed key, so the app never merges inside a value.

| Key | Fields (unit, range) | Read from |
|---|---|---|
| `rig` | `running`, `starting`, `mode` (`multi`, `sync`, `song`, `band`, `free`), `takeArmed`, `busy` (a session is loading), `trackCount` | `LooperState.status`, `transport.looperMode`, `PR.captureStatus` :360, `fxPersistence.sessionTransitionActive` |
| `transport` | `playing`, `canPlay`, `canStop`, `bpm` (0 = none), `loopBpm?`, `num`, `den`, `loopBars` (0 = no bars), `countingIn`, `tempoLocked`, `externalClock`, `signatureLocked` | `LooperState.transport`, phase 3's rules, `lib/looper/model/tempo_lock.dart:16,30` |
| `click` | `mode` (`off`, `rec`, `recFirst`, `playRec`), `gain` 0..2, `timing` (`immediately`, `loopStart`, `bar`, `half`, `quarter`, `eighth`, `sixteenth`) | `TS` owners :52, :55; `RecordTimingSettings` |
| `track/<ch>` | `name`, `state` (`empty`, `recording`, `overdubbing`, `playing`, `stopped`), `gain` 0..2, `pan` −1..1, `muted`, `parked` (muted by Stop), `inputs` [id], `locked` (its inputs cannot change now), `looks` | `LooperState.tracks`, `Lane.mutedByStop`, `recordingInputLocks`, `TracksCubit` names |
| `input/<id>` | `name`, `kind` (`mic`, `guitar`, `keys`, `synth`, `drum`, `pads`, `unknown`, `instrument`), `pair`, `gain` 0..1, `pan` −1..1, `muted`, `heard` (`off`, `auto`, `on`), `looks` | `LR.allMonitors` :7033, `inputSetup`, `InputsCubit` names, `inputKindOf` |
| `board/<spot>` | `sound` {`id?`, `name?`, `changed`}, `runs` [{`input?`, `chains`, `pedals`}] | `lib/looper/model/sound_board.dart:80,134,171` |
| `knobs/<spot>` | {slot: {`on`, `values`: {i: [setting 0..1, text]}}} | `boardControls`, moved to `lib/looper/model/` by phase 1 |
| `shelf` | `groups` [{`name`, `looks` [{`look`, `name`}]}], `families` [{`name`, `sounds` [{`id`, `name`, `looks`}]}], `saved` [{`id`, `name`, `looks`}] | `PedalKind`, `FxCatalogueRepository.catalogue()`, `SettingsRepository.loadFxUserPresets` |
| `instruments` | `kits` [{`id`, `input`, `name`, `sound`, `pads` [{`note`, `kind`}]}], `sounds` [{`id`, `name`}], `canAdd` | `InstrumentRepository.state`, `.sounds`; absent when the console has no instruments |
| `sessions` | `current?`, `currentName?`, `status` (`idle`, `working`, `failed`), `error?`, `failed?`, `items` [{`id`, `name`, `tracks`, `bpm`, `num`, `den`}] | `SessionCubit` state |
| `takes` | `items` [{`id`, `name`, `at` ISO 8601, `seconds`, `stems` (`ready`, `coming`, `none`), `bytes`}] newest first | `PR.listCaptures` :1818 and phase 2 |

- `playing` = any track runs or captures, or a count-in or a launch waits. So the button says Stop during a count-in, and Stop ends it.
- `canPlay` is phase 3's `canResume`. `canStop` = a count-in, a waiting launch or any running track. `parkAll` skips a track that records its first take
  (CC:1791, CC:2717 to :2723), so when nothing but such a take goes on a Stop would change nothing and must not answer `ok`.
- Inputs are numbered from 0. An instrument is input `32 + slot`. A stereo pair is one `input` record under its left member, with `pair: true`.
- `looks` = [{`look`, `on`}], enough for the small pictures. `on` already joins the pedal's, the rack's and the chain's switch.
- `spot` is `track:<ch>` or `input:<id>`. A chain is `track:<ch>`, `input:<id>` or `loop:<ch>:<lane>` (`FxStage.track`, `.input`, `.loop`;
  `packages/looper_repository/lib/src/models/fx_address.dart`).
- A pedal: `{slot, chain, look, name, plugin, controls: [{i, label, rest, face, choices?}]}`. `face` = drawn on the pedal. `choices` = the text of each position of a
  stepped control. Any other control's text comes with its value in `knobs`, so during a drag the number follows one round trip behind the finger and the knob does
  not. The formatting stays in one place, on the console.
- `board/…` and `knobs/…` are sent only for the `board` in the app's `watch`. `shelf` is sent once, on the first `watch` of `sounds`. Pedal, control, family and
  sound texts are in the `language` of `hello` (`lookupAppLocalizations`). Names the player gave are sent as they are.
- `kind` of a pad: `kick`, `snare`, `clap`, `hat`, or `pad1`..`pad8`. The two built-in kits play only notes 36, 38, 39 and 42; an Impulse kit plays 60, 62, 64, 65,
  67, 69, 71 and 72. The console sends the list, the app knows no notes.
- Text for people never travels as an error. The app has its own words for each `reason`.

### Commands
`id` counts up from 1 per link. `rev` is the last `rev` received (`LR.sessionRevision` :2179). `at` is when the player acted, in console time (µs). All values are
absolute. A gain is linear. The fader's travel is the app's matter, through `mixerGainAt` and `mixerTravelFor`, so both screens print the same decibels.

| Class, `kind` | Fields | Ends in |
|---|---|---|
| `SetTrackLevel` `trackLevel` | `ch`, `gain` | `MixSettingsCoordinator.setTrackVolume(gain, channel: ch)` MSC:1222 |
| `SetTrackPan` `trackPan` | `ch`, `pan` | `setTrackPan(pan, channel: ch)` MSC:1281 |
| `SetTrackMute` `trackMute` | `ch`, `muted` | `applyTrackMute(...)` `lib/app/track_mute.dart:14`; a mute of a capturing track is `wouldInterrupt` |
| `SetInputLevel` `inputLevel` | `input`, `gain` | `setMonitorVolumes({member: gain})` MSC:1456 for `inputSetup.membersOf` |
| `SetInputPan` `inputPan` | `input`, `pan` | `setInputPan` MSC:1346, or `setPairBalance` MSC:1430 for a pair |
| `SetInputMute` `inputMute` | `input`, `muted` | `applyMonitorMute(...)` `lib/app/monitor_mute.dart:8`, both members in one turn |
| `SetInputRecords` `inputRecords` | `input`, `ch`, `on` | `setRecordingInput(channel:, input:, selected:)` MSC:1375 |
| `SetTempo` `tempo` | `bpm` 30..300, or 0 to clear it (the undo of a first tempo) | `tempoLocked(state)` first, then `TempoSettings.setTempo` TS:198 |
| `SetSignature` `signature` | `num`, `den` | `signatureLocked(state)` first, then `setTimeSignature` TS:233; only `kValidTimeSignatures` (`lib/looper/model/tempo_state.dart:17`) |
| `SetClickMode` `clickMode` | `mode` | `clickModeOwner.set(mode)` TS:55 (`SettingsOwner.set`, `settings_owner.dart:221`) |
| `SetClickLevel` `clickLevel` | `gain` 0..2 | `clickVolumeOwner.set(gain)` TS:52 |
| `SetRecordTiming` `recordTiming` | `timing` | `RecordTimingSettings.setTiming` `lib/looper/application/record_timing_settings.dart:109` |
| `Play` `play` | | new `ControlCubit.resumeAll()` (phase 3) |
| `Stop` `stop` | | `ControlCubit.parkAll()` CC:2713 |
| `SetPedalOn` `pedalOn` | `chain`, `slot`, `on` | new `FxEdits.setPedalOn`, from `BoardEdits.toggle` `lib/looper/view/sound/board/board_edits.dart:291` |
| `SetKnob` `knob` | `chain`, `slot`, `i`, `setting` 0..1 | `BoardControl.written(setting)`, then `FxEdits.setParameter` (today FX:1096) |
| `AddPedal` `pedalAdd` | `chain`, `at`, `look` | `shelfPedal(look)`, moved by phase 1, then `FxEdits.insertChoice` (FX:685) |
| `RemovePedal` `pedalRemove` | `chain`, `slot` | `FxEdits.removeEntry` (FX:768) |
| `MovePedal` `pedalMove` | `chain`, `slot`, `to` (a chain of the same board), `index` (how many pedals stand before it there) | `FxEdits.moveEntry`, or `FxEdits.carryEntry` into another chain |
| `LoadSound` `soundLoad` | `spot`, `sound` (id, or null for none) | `FxEdits.replaceSound` (FX:815), or new `FxEdits.clear` |
| `SetEffectsOn` `effectsOn` | `spot`, `on` | new `FxEdits.setAllOn`, from `BoardEdits.allEffects` `board_edits.dart:389` |
| `UndoEdit` `undoEdit` | `undo` | the steps back that `FxEdits` returned; a changed chain goes back with `restoreChain` (FX:865) |
| `HitPad` `hit` | `kit`, `note`, `velocity` 1..127 | `InstrumentRepository.notes.press` then `.release`, `packages/instrument_repository/lib/src/note_dispatcher.dart:58,91` |
| `AddKit` `kitAdd` | `sound` | `InstrumentSettings.add` `lib/instruments/application/instrument_settings.dart:200` |
| `SetKitSound` `kitSound` | `kit`, `sound` | `chooseSound` same file :440 |
| `OpenSession` `sessionOpen` | `session`, `interrupt` | `SessionControls.command(OpenSessionCommand(id))` `packages/session_repository/lib/src/session_controls.dart:100` |

A kit's level is `inputLevel` on its `input`. The remote never sends a toggle, never calls `recPlay`, `stop`, `selectTrack` or `tapTempo` (the app times the taps and
sends `tempo`).

**Play** brings back what the console's own Play would, but unmutes only what Stop muted. The console's `_muteRecPlay` (CC:2492) unmutes its whole set: after a foot
Stop in Record mode that is every recorded track, also one the player muted by hand. Record mode's own Rec/Play unmutes one track only (CC:2424). So `resumeAll()`
keeps every hand mute, which `Lane.mutedByStop` tells apart (`packages/looper_repository/lib/src/models/lane.dart:70`). If every track was muted by hand, they run
silent and the app shows them as muted.

**Opening a session** ends takes and a running performance recording (SC:616, SC:1061). Without `interrupt: true` the console refuses it with `wouldInterrupt` while
`playing` or `takeArmed` is true or a record is armed. The app always asks without it first, and puts the question only when the console refuses: "Segno is recording. Opening X ends this
recording.", or "Opening X stops the music.". One rule, on the console, so no race. Opening the current session does nothing there (SC:755) and answers `ok`.

`play`, `sessionOpen` and `kitAdd` also check `AppRuntime.takeLocked` (:329): closing, the power dialog, a session change, audio starting.

### Results
| `reason` | From |
|---|---|
| `staleRevision` | the command's `rev` is not `sessionRevision`; nothing was tried |
| `tooLate` | `at` is over 250 ms ago for `hit`, over 1 s for all else; nothing was tried |
| `wouldInterrupt` | it would end a recording or the music: `sessionOpen`, a mute of a capturing track, Stop when nothing but a first take goes on |
| `sessionBusy` | `sessionTransitionActive`, or `inputRestoreFailed` for inputs |
| `locked` | tempo, signature or recording-input lock; `EngineResult.syncLocked`, `modeMismatch`, `wouldClear` |
| `externalClock` | `clockOwnsTempo(state)`, `EngineResult.externalClock` |
| `notFound` | no such track, input, pedal slot, kit, session or take; `FxEditStatus.stale` |
| `invalid` | out of range; `EngineResult.invalid`, `unsupported`, `tooLong`, `noCommonCycle` |
| `noRoom` | `FxEditStatus.overBudget`, `EngineResult.capacity`, `AddRefusal.full` |
| `replaced` | a later value for the same control took its place |
| `notReady` | the console is making its last save or has said goodbye; `canResume` is false, `takeLocked`, `EngineResult.notReady`, `notRunning`, `device`, `noInstrument`, `tracksChanged`, others |
| `notSaved` | `MixSettingsStatus.storageFailed`, `recoveryRequired`; with `ok` for `FxEditStatus.unsaved`: heard, not saved |
| `unsupported`, `failed` | unknown kind; an exception, logged on the console |

`FxEditStatus.unchanged` is `ok`. `sessionOpen` answers `ok` when it starts; the outcome is in `sessions`. A `hit` that found its kit is `ok`: the dispatcher does not
report a note the engine refused.

The bridge checks ranges, locks and existence before it calls an owner. An owner's own refusal raises a notice on the console (`MSC.failures`,
`lib/app/cubit/settings_recovery_cubit.dart:166`), and a mistake made on a tablet should not. A failed save raises it, as it should.

**What the player sees**, one rule for every page: the control goes back to the console's value and one toast says why, at most one per gesture. `replaced` is silent.

### Order and flow
1. Commands start in the order they arrive. Merging values is the owners' work: `MixSettingsCoordinator._submit` already keeps only the newest waiting edit per control
   (MSC:698).
2. **Mix edits wait for controller work.** While a MIDI knob or an expression pedal moves, `acceptingEdits` is false and every ordinary edit answers `superseded` at once
   (MSC:288, :389, :707, :1149). So `mix_area.dart` keeps the newest value per control and submits it when that work ends. It answers `replaced` only when a newer
   remote value took its place. A session change or a recovery refuses at once.
3. The app sends at most 25 values a second per control, and always the last one.
4. **The console writes at the speed the app reads.** Each socket gets one `addStream` over one `async*` generator. It builds the next frame only when the socket asks
   for it; until then changed keys gather in a set. Tried with a client that never reads: the generator stopped after about 4 MiB of system buffers and the app's
   memory stayed flat.
5. With 64 commands running or their results not yet taken, the console stops reading that socket until some are.
6. A command's `result` follows the patch with the state it caused. So the app lets go of its own value when the result of its last command for that control arrives.
7. Patches leave at most every 33 ms with a trailing edge. A key goes out only when its value differs from the last one sent on this link.
8. `meters` go out at most 30 times a second, only while `mix` or `sounds` is watched. `wave` pictures are read at 4 Hz with `LR.readTrackWaveform` :8095 while `mix`
   is watched, and sent when they differ.
9. A `patch` before the `snapshot` is a bug: the app drops the link and connects again.
10. **A new `rev`, `boot` or link ends every gesture.** After a new `rev` the console sends all changed keys in one patch. The app clears its undo list, and a control
    whose finger is still down ignores it until it lifts. Else the next movement would carry the new `rev` and write the old song's level into the new song.

Closing: the console ends the generator with `bye` and gives the socket 1 s, then calls `WebSocket.close`. While a stream is still bound that call throws a `StateError`
and the SDK cuts the connection itself 5 s later; the server catches it.

At most 4 devices at once. A second link of one device replaces the first.

### Time
Both sides use `Timeline.now` (µs, monotonic). The app sends `clock` 8 times, 50 ms apart, on connect and on resume, then every second. `t2` and `t4` are stamped in the
socket listener before decoding. `ClockSync` keeps 8 samples and uses the offset of the one with the least delay; it slides over changes under 5 ms and steps over
larger ones. The app sends no command before the first sample.

`at` keeps a stalled network from acting late. TCP delivers everything it held once Wi-Fi recovers: a Stop from 4 s ago would end the loops the player has just
started again with the foot. The console refuses it instead. A `tooLate` answer also makes the app measure its clock again.

An anchor is `{p, us, run, rev}`: position 0..1 at console time `at`, the length of one round in µs, whether it moves, and whether it runs backwards. The app draws
`p ± (now − at) / us`. For a track `us = lengthFrames / sampleRate / headRate`; `headRate` holds Speed and tempo follow and is new on the repository's `Track` (the
engine's snapshot has it, `packages/segno_engine/lib/src/engine_snapshot.dart:925`). The shared loop runs at `masterLengthFrames / sampleRate`, which Speed leaves
alone. Positions come from `LR.playheads` :310, stamped on arrival: up to one 16 ms poll late. Anchors go out on start, stop, a new length, rate or direction, a
finished take, a session, when the drawn and the real place differ by over 30 ms, and every 2 s.

### Undo
The app keeps up to 40 steps per link, shared by Mix, Sounds and Beat. A step holds the old value of the touched control: one per gesture. A value step is dropped when
the control no longer has the value this app set: someone else moved it since. Pedal switches, added and removed pedals, loaded sounds and a kit's sound cannot be put back with a
value, so their `result` carries `undo`, a key for the steps back. The console keeps 40 per link and refuses with `notFound` once other hands changed that chain. A new
link, `rev` or `boot` clears the list. The app never restores whole state: that would undo what the feet did.

### Losing the link
| Silence | What happens |
|---|---|
| 2.5 s without a frame (a clock reply is due every second) | the playing pages dim and send nothing; a tap says "Segno isn't answering" |
| 6 s | either side closes the link; the console also closes one whose socket took no frame for 6 s |
| 5 s after the link closed | Mix, Sounds and Beat show the drawn "Segno is off" page |

**Words never gives way to that page.** The words are on the tablet, and the singer needs them most when Wi-Fi fails. It shows a small "Segno is off" line, runs on from
the last anchor with "Not following Segno", and Next part works by hand. It works the same with no console at all.

| The link ended with | The app |
|---|---|
| nothing, `shuttingDown`, `turnedOff` | tries after 0.25, 0.5, 1 and then every 2 s, at once on resume or when discovery reports the console |
| `forgotten`, 401 | stops; offers to pair again |
| `wrongVersion` | stops; says which side to update |
| `replaced` | stops, with "Connect here". Two copies of one device must not take the link from each other for ever |
| `badMessage` | tries every 2 s, five times, then stops |
| 429 `tooManyDevices` | tries every 10 s and says that four devices are connected |

Nothing is queued while the link is down and nothing is sent again after it: a fresh `snapshot` always wins. Songs, Takes and Edit work without a link. Every control
is absolute, so a cut drag leaves the last value and the console has nothing to release. A console that restarted has no session open (nothing in `AppRuntime` opens
the last one): the header then offers "Open <session>" for the current song.

## Public interfaces
Agents of parallel phases code against these. Phases 5 and 7 create them as abstract classes and models, so every later phase fills a file that already compiles. A
phase that must change one says so in its PR and changes both sides.

### `companion_protocol`
```dart
const int kCompanionProtocolVersion = 1;
const int kCompanionPort = 7346;

sealed class ClientMessage { Map<String, Object?> toJson(); }  // ClientHello, Watch, Do, ClockAsk, ClientBye
sealed class ServerMessage { Map<String, Object?> toJson(); }  // Welcome, Snapshot, Patch, Result, Meters, Anchors, Wave, ClockReply, ServerBye
sealed class Command { String get kind; Object get control; }  // the classes of the command table; control = what it turns, for holds and undo
sealed class StateValue {}  // RigInfo, TransportInfo, ClickInfo, TrackInfo, InputInfo, BoardInfo, KnobsInfo, ShelfInfo, InstrumentsInfo, SessionsInfo, TakesInfo
abstract final class StateKeys { static const rig = 'rig'; static String track(int ch); static String input(int id); /* one per key */ }
enum ResultStatus { ok, refused, failed }
enum CommandReason { staleRevision, tooLate, wouldInterrupt, sessionBusy, locked, externalClock, notFound, invalid, noRoom, replaced, notReady, notSaved, unsupported, failed }
abstract final class CompanionCodec {
  static String encode(Object message);                 // ClientMessage or ServerMessage
  static ClientMessage decodeClient(String frame);      // throws CompanionFormatException
  static ServerMessage? decodeServer(String frame);     // null for an unknown type
}
class ClockSync { void add({required int t1, required int t2, required int t3, required int t4}); int? get offsetMicros; int? get delayMicros; }
class LoopAnchor { double positionAt(int consoleMicros); }
```

All models are `const`, extend `Equatable` and have `fromJson` and `toJson`. `test/fixtures/v1/*.json` holds one file per message, command and state value. Both
sides test against these files, so a change of shape breaks a test, not a set.

### Console
```dart
// packages/companion_server_client
abstract interface class CompanionServerClient {
  Future<CompanionServer> bind({required int port, required CompanionRequests requests});  // throws CompanionBindException
}
abstract interface class CompanionServer { int get port; List<String> get addresses; Future<void> close(); }
abstract interface class CompanionRequests {
  HelloReply hello();
  Future<PairReply> pair(PairAsk ask);                          // PairAsk {code, deviceName, installId}
  Future<String?> deviceOf(String token);                       // null: 401
  void connected(CompanionConnection connection);
  Future<List<ServedFile>?> files(String takeId);
  Future<PeaksReply> peaks(String takeId);                      // the bytes, notFound or playing
  Stream<bool> get downloadsPaused;
}
abstract interface class CompanionConnection {
  String get deviceId;
  Stream<ClientMessage> get messages;                           // clock already answered; paused by the listener when it is full
  Future<void> sendAll(Stream<ServerMessage> messages);         // once; asks for the next message only when the socket takes it
  Future<void> close();                                         // after the stream ended; cuts a socket that does not drain in 1 s
}
class ServedFile { final String name; final String path; final int bytes; final String etag; final int? frames; }

// packages/companion_repository
class CompanionRepository {
  CompanionRepository({required CompanionServerClient server, required CompanionDeviceStore store, Random? random});
  CompanionState get state;                                     // status off|starting|on|failed, addresses, code, devices, connected ids
  Stream<CompanionState> get states;
  Future<void> load();
  Future<void> setEnabled({required bool enabled});
  void openPairing();
  void closePairing();
  Future<void> forget(String deviceId);
  void attach(CompanionConsole console);                        // starts the server when enabled
  Future<void> close();                                         // refuses new commands first, says bye, frees the port
}
abstract interface class CompanionConsole {                     // the bridge
  int get revision;
  Stream<void> get changes;
  Map<String, StateValue> view({required Set<String> boards, required String language, required bool shelf});
  LiveLevels levels();                                          // peaks since the last call
  Anchors? anchors();                                           // null: nothing new to say
  Wave? wave(int channel);
  Future<CommandAnswer> run(Command command, {required String deviceId});  // rev and at are already checked
  Future<List<ServedFile>?> takeFiles(String takeId);
  Future<PeaksReply> takePeaks(String takeId);
  Stream<bool> get takeArmed;
}
abstract interface class CompanionDeviceStore { Future<CompanionSettings> load(); Future<void> save(CompanionSettings settings); }

// lib/looper/application/fx_edits.dart
class FxEdits { FxEdits({required LooperRepository looper, required SettingsRepository settings, required FxChainPersistence persistence}); }

// lib/companion/application/
class CompanionBridge implements CompanionConsole {
  CompanionBridge({looper, mix, settings, fxPersistence, fxEdits, fxCatalogue, tempo, timing, control, tracks, inputs,
      instruments, session, sessionControls, performance, takeLocked, log});               // all named; only instruments is nullable
  void start();
  Future<void> close();
}
```

`run` is one exhaustive `switch` over the sealed `Command`, so the compiler finds a forgotten one. It calls five plain classes, one per file: `MixArea`, `FxArea`,
`BeatArea`, `SessionsArea`, `TakesArea`. Each has a method per command it owns and adds its keys to the view. The bridge constructs each with its full list of
owners from the first day.

`CompanionCubit(repository)` drives the page: `setEnabled`, `pageOpened`, `pageClosed`, `forget`, all void or `Future<void>`.

### App
```dart
// console_link_client
class ConsoleAddress { const ConsoleAddress(this.host, this.port); static const pretend = ...; }
class ConsoleAccess { final ConsoleAddress address; final String token; }   // toString hides the token
abstract interface class ConsoleLinkClient {
  Future<ConsoleHello> hello(ConsoleAddress address);
  Future<PairedConsole> pair(ConsoleAddress address, {required String code, required String deviceName, required String installId});
  Future<ConsoleLink> open(ConsoleAccess access, {required ClientHello hello});
  Future<List<TakeFile>> takeFiles(ConsoleAccess access, String takeId);
  Future<Uint8List> takePeaks(ConsoleAccess access, String takeId);
  Stream<int> download(ConsoleAccess access, TakeFile file, {required String to});  // bytes so far; goes on from a .part
}
abstract interface class ConsoleLink { Stream<ServerMessage> get messages; void send(ClientMessage message); Future<LinkEnd> get done; Future<void> close(); }
class SocketConsoleLinkClient implements ConsoleLinkClient { SocketConsoleLinkClient({HttpClient? http}); }
class PretendConsoleLinkClient implements ConsoleLinkClient { PretendConsoleLinkClient({Duration delay, int Function()? now}); }
class RoutingConsoleLinkClient implements ConsoleLinkClient { RoutingConsoleLinkClient({required ConsoleLinkClient socket, required ConsoleLinkClient pretend}); }
Future<void> writePretendTake(Directory to, PretendTake take);  // a whole take folder: manifest, log, stems, parts
sealed class LinkException { }  // NoConsole, UnknownDevice, WrongCode, PairingClosed, SlowDown, TooManyDevices, NotFound, TakeRunning, StillPlaying, NoSpace, BadReply

// the small clients
abstract interface class DiscoveryClient { Stream<List<FoundConsole>> find(); }   // stops when nobody listens
abstract interface class TokenStore { Future<String?> read(String consoleId); Future<void> write(String consoleId, String token); Future<void> delete(String consoleId); Future<String> installId(); }
abstract interface class DocumentStore { Future<Map<String, Object?>?> read(String name); Future<void> write(String name, Map<String, Object?> json); Future<void> setAside(String name); Future<String> folder(String name); }
abstract interface class ScreenClient { Future<void> keepAwake({required bool on}); }
abstract interface class ShareClient { Future<void> share(List<String> paths); }
abstract interface class TakePlayer { Future<PlayerSource> load(String path); void schedule(PlayerSource source, VoicePlan plan); Future<void> stopAll(); Stream<Duration> get position; }

// console_repository
class ConsoleRepository {
  ConsoleRepository({required ConsoleLinkClient link, required DiscoveryClient discovery, required TokenStore tokens, required DocumentStore documents, int Function()? now});
  ConsoleState get state;                                       // searching|connecting|online|quiet|lost|refused(reason)|none, plus the known consoles
  Stream<ConsoleState> get states;
  Stream<List<FoundConsole>> get found;
  ConsoleAccess? get access;                                    // for downloads; null when not paired
  T? value<T extends StateValue>(String key);
  Stream<T?> watchValue<T extends StateValue>(String key);
  Stream<LiveLevels> get levels;
  ConsoleClock get clock;                                       // anchors and pictures on the app's own time
  Future<CommandAnswer> send(Command command);                  // stamps id, rev and at
  Future<CommandAnswer> edit(Command command, {required Command back});  // a tap: one undo step
  ControlHold hold({required Command back});                    // a finger down: one undo step, the console's values for it wait
  Stream<int> get undoDepth;
  Future<void> undo();
  void show(CompanionPage page, {String? board});
  Future<void> connect(ConsoleAddress address);                 // ConsoleAddress.pretend: "Try it without a console"
  Future<void> pair(ConsoleAddress address, {required String code});
  Future<void> forget(String consoleId);
  Future<void> resumed();
}
class ControlHold {
  void turn(Command command);                                   // 25 a second and always the last; nothing once ended
  Future<CommandAnswer?> release();
  bool get ended;                                               // true after a new rev, boot or link, until the finger lifts
}

// songs_repository
class SongsRepository {
  SongsRepository({required DocumentStore documents});
  Stream<SongBook> get book;  Future<void> load();  Future<void> change(SongBook Function(SongBook) edit);  Future<void> undo();
  Stream<PlayingPlace> get place;  Future<void> setPlace(PlayingPlace place);   // {songId?, part, page}: kept, so a killed app opens where it was
}
// models: SongBook {setName, order, songs}, Song {id, name, bpm?, parts, sessionId?, sessionName?}, SongPart {name, bars 1..32, tracks, words}

// takes_repository
class TakesRepository {
  TakesRepository({required ConsoleLinkClient link, required DocumentStore documents, required TakePlayer player, required ShareClient sharing});
  Stream<List<LocalTake>> get local;                            // takes on this device; the cubit joins them with the console's list
  Stream<TakeDownload?> get download;
  Future<void> get(String takeId, {required ConsoleAccess access, required TakeFiles files});  // whole files; files: mix or everyTrack
  Future<void> resume(ConsoleAccess access);  Future<void> stopDownload();
  Future<Uint8List?> peaks(String takeId, {required ConsoleAccess access});    // kept on this device
  Future<void> listen(String takeId, {Duration from});  Future<void> pause();  Stream<Duration> get position;
  Future<void> setTrim(String takeId, TakeStretch stretch);  Future<void> setBalance(String takeId, Map<int, double> gains);
  Future<void> setKept(String takeId, {required bool kept});    // on this device only
  Future<void> share(List<String> paths);
}

// edit_repository
class EditSource { final String takeId; final String folder; }  // its own input model; the cubit fills it from a LocalTake
class EditRepository {
  EditRepository({required DocumentStore documents, required TakePlayer player});
  Future<TakeEdit> open(EditSource source);  Future<void> save(TakeEdit edit);
  Future<void> play(TakeEdit edit, {required double fromColumn, EditLoop? loop});  Future<void> stop();  Stream<double> get column;
  Stream<double> render(TakeEdit edit, {required String to, required MixdownKind kind});  // progress 0..1
}
TakeEdit asPlayed(EditSource source, TakeTimeline timeline, {TakeStretch? trim, Map<int, double> gains});  // what "Send" of an unedited take renders
List<EditRun> runsOf(TakeEdit edit, int track);                 // pure; the demo's runs(), used by play and render

// screen_repository
class ScreenRepository { ScreenRepository({required ScreenClient screen}); void hold(Object owner); void release(Object owner); }
```

## File ownership
One owner per shared file and wave. An agent that needs a line in a file it does not own writes it in its PR text; the owner of the next wave adds it.

| Shared file | Made by | Later owner |
|---|---|---|
| `packages/companion_protocol/**` | 5 | nobody, except by the change rule above |
| root `pubspec.yaml`, `pubspec.lock` | 5 (protocol, repository) | 8 (`pedal_art`, fonts) |
| `tool/run_package_tests.sh` | 5 (one line per new package) | 8, 9 and 10, each its own line |
| `apps/companion/packages/<name>/coverage_floor` | 7, at 100 | the phase that fills the package |
| `tool/run_companion_tests.sh`, `.github/workflows/*` | 6 | 35 |
| `lib/app/application/app_runtime.dart`, `lib/app/view/app.dart` | 1 (`fxEdits` and its provider) | 18 |
| `lib/app/run_segno.dart` | 8 (tiles import, :125) | 18 |
| `lib/app/segno_navigator.dart`, `lib/l10n/arb/*` | 18, with every string of the page | nobody |
| `lib/control/cubit/control_cubit.dart`, `MSC`, `packages/looper_repository/**` | 3 | nobody |
| `lib/companion/application/**` | 11, with `MixArea` done and the other areas answering `unsupported` | 19 fills `fx_area.dart`; 20 fills `beat_area.dart`, `sessions_area.dart`, `takes_area.dart`; 18 adds the device store |
| `apps/companion/pubspec.yaml`, `pubspec.lock` | 6; 7 with every package, outside dependency and dev dependency | 8 (`pedal_art` and its fonts), the only phase of its wave that may |
| `apps/companion/lib/app/**`, the router | 7, with every route, repository, app-wide cubit stub and a stub `Page` per feature | 22 |
| `apps/companion/lib/playing/cubit/playing_cubit.dart` | 7 (stub) | 23 |
| `apps/companion/lib/takes/cubit/download_cubit.dart` | 7 (stub) | 29 |
| `apps/companion/lib/l10n/arb/app_{en,es}.arb` | 7, with the demo's strings in both languages | each feature inside its own block |
| `apps/companion/test/helpers/**` | 7 | nobody |
| `docs/PROGRESS.md` | 5 | 35 |

ARB blocks: a marker key such as `"@@mix": "Mix"` opens each feature's block. `gen-l10n` skips keys that start with `@`. An agent adds keys only at the end of its
own block, so two blocks never share a changed line. A test keeps `en` and `es` complete.

A cubit lives in `lib/<feature>/cubit/`. `bloc/` is only for a real `Bloc`.

## Waves
| Wave | Phases, in parallel |
|---|---|
| A | 1, 2, 3, 4 (console and packages), 5 (protocol), 6 (scaffold); 36 beside the stack |
| B | 7 |
| C | 8, 9, 10, 11 (console), 12, 13, 14, 15, 16, 17 (app) |
| D | 18, 19, 20 (console), 21 (both ends), 22, 23 (app) |
| E | 24, 25, 26, 27, 28, 29, 30 |
| F | 31, 32, 33 |
| G | 34 |
| H | 35 |
| later | 37, after the hardware try |

**A wave is a barrier.** Each phase is built on its own local branch in its own worktree. When all of a wave are done, the orchestrator puts their commits on one
line, runs the checks on the result, and only then starts the next wave from the end of that line. Files of one wave are disjoint, so nothing conflicts, except on
neighbouring lines of `tool/run_package_tests.sh`. A phase may only depend on phases of earlier waves.

### Pull requests
Thirty-six PRs would be a day of merging, so phases ship in groups, one commit each. At the end the commits are put in the order below; every PR compiles and passes
on its own, and the tree at the top equals the tree that was built. The branch line in a phase names its local branch.

| PR | Branch | Phases | What it is |
|---|---|---|---|
| 1 | `feat/companion-groundwork-p1` | 1, 2, 3, 4 | console changes that stand without the app |
| 2 | `feat/companion-contracts-p2` | 5, 6, 7 | protocol, app scaffold, CI, contracts |
| 3 | `feat/companion-pedal-art-p3` | 8 | the pedal drawings as a package |
| 4 | `feat/companion-console-link-p4` | 9, 10, 11, 18, 19, 20 | server, bridge and page on the console |
| 5 | `feat/companion-app-base-p5` | 12 to 17, 21, 22, 23 | look, stores, player, both ends together, connecting, header |
| 6 | `feat/companion-playing-pages-p6` | 24, 25, 26, 27, 28, 31 | Mix, Sounds, Beat, Words, Songs |
| 7 | `feat/companion-takes-edit-p7` | 29, 30, 32, 33, 34 | Takes and Edit |
| 8 | `feat/companion-documents-p8` | 35 | documents and the last pass; closes the issue's build |
| 9 | `feat/companion-announce`, from `master` | 36 | the image announces the console |

Phases 1 to 4 are console work that stands without the app, at the bottom of the stack, so the owner can merge them early. The app side runs against the pretend
console, so no app phase waits for the console side. The real client meets the real server in phase 21, before any page is built.

Every PR is a draft, titled `<type>: … (SEG-295)`, with `Refs SEG-295` in its body. Nobody merges but the owner.

## Implementation Phases
Common to every phase, not repeated below:

- **Skills:** `vgv-wingspan:build` with the `vgv-ai-flutter-plugin` skills that fit (`layered-architecture`, `bloc`, `testing`, `ui-package`, `navigation`,
  `accessibility`, `static-security`), then `/code-review` once at the end.
- **Gate:** format, `flutter analyze`, `bloc lint .`, `dart run tool/check_no_widget_methods.dart`, and the touched packages' tests at their floor pass. In this
  container tests run through the very_good MCP `test` tool with an absolute `directory`; it cuts off at 60 s, so a cold first call is repeated. `T(<dir>)` below
  means that call. CI runs the rest.
- **Floors:** pure Dart packages and `companion_ui` 100, `apps/companion` 90, root app 90 as today. A client whose platform branch no test can reach gets its
  measured value and a comment, set by the phase that fills it: in the package's own `coverage_floor` file for the app, in its line of `tool/run_package_tests.sh` for
  the console.
- **Screens:** a UI phase adds a suite under `test/screenshots/` at 1194x834, 1500x960, 1280x800, 1024x768, 768x1024, 440x956 and 390x844, with the real fonts, and
  compares each picture with the drawing's. It lists every state the demo does not draw in its PR, under "For the owner's look".
- **Cubits:** each app phase names its cubits in its PR and tests each with `bloc_test`.
- **Text:** `en` and `es`. **Access:** each slider has a label, a value and increase and decrease; targets are 44 px; reduced motion is honoured.

### Phase 1: `FxEdits`
- **Status:** Not started
- **Branch:** `feat/companion-fx-edits-p1`. **Depends on:** nothing. **Notes:** `effects.md` §1 to §4, §9
- **Scope:** `lib/looper/application/fx_edits.dart` takes the bodies of `FxCubit`'s edits (FX:175 to :1131). `AppRuntime` builds one beside `fxPersistence`
  (`app_runtime.dart:257`) and `App` provides it. `FxCubit` takes it, delegates and keeps route state, trials and `expectedDestination`. The rules of
  `BoardEdits.toggle` and `allEffects` move in as `setPedalOn` and `setAllOn`, which return the steps back; `BoardEdits` keeps its undo list. New: `clear`. The bridge
  may not import a view, so `ShelfPedal`, `shelfPedal`, `BoardControl`, `boardControls` and `fxParamIsChoice` move to `lib/looper/model/`.
- **Files touched:** `lib/looper/application/fx_edits.dart`, `lib/looper/cubit/fx_cubit.dart`, `lib/looper/model/{shelf_pedal,board_control}.dart`,
  `lib/looper/view/sound/board/{board_edits,board_shelf,board_controls,board_menus,board_closeup,board_ahead}.dart`, `lib/looper/view/fx/fx_editor_parts.dart`,
  `lib/app/application/app_runtime.dart`, `lib/app/view/app.dart`, the three places that construct `FxCubit` (`lib/looper/view/sound/sound_page.dart:70`,
  `lib/looper/view/edit_panel/stage_edit_layer.dart:73`, `lib/settings/view/sound_place_sheets.dart:45`), their tests and `test/helpers/sound_harness.dart`
- **Acceptance criteria:** the existing `FxCubit` and board tests pass unchanged but for construction and imports; two owners editing one chain do not lose an edit;
  an edit during a session change is refused; no file under `lib/looper/{model,application}` imports a view.
- **Validation:** root `T` on `test/looper`; root screenshots unchanged

### Phase 2: takes the console can lend
- **Status:** Not started
- **Branch:** `feat/companion-take-reads-p2`. **Depends on:** nothing. **Notes:** `takes.md` §1 to §3, §6
- **Scope:** `CaptureSummary` gains `takeId` (from the manifest; a hash of the sidecar's `slug`, which a rename keeps, for takes without one), `stemsReady` and `bytes`, all with defaults, so the
  Library's tests that construct one still compile. `Stream<void> capturesChanged` after finalize, recovery, rename, delete and stems done. `companionFiles(CaptureSummary)`
  returns the allow-list. `takePicture(CaptureSummary)` gives 512 peak bytes: `readPeaks` (PR:2208) reads the whole master each time, about 1.4 GB for an hour, so the
  result is kept in the take's folder through `writeTakeFile` (PR:2936), and one is computed at a time.
- **Files touched:** `packages/performance_repository/**`
- **Acceptance criteria:** the list is read only after a change event; a second `takePicture` reads no audio; the picture's file is in no export and not in the
  allow-list; `takeId` survives a rename.
- **Validation:** `T(packages/performance_repository)`; root `T` on `test/library`

### Phase 3: Play, rates and a wait for the remote
- **Status:** Not started
- **Branch:** `feat/companion-live-path-p3`. **Depends on:** nothing. **Notes:** `live-state.md` §3, §4, §7
- **Scope:** the three changes to the code that runs a live set, alone in one commit.
  1. `ControlCubit.resumeAll()`, void as bloc lint asks, and a pure `canResume` in `lib/control/control_projection.dart`: a take exists, `isParked` (:41), no pending
     launch, no count-in, not `takeLocked`. It starts the set of `_muteRecPlay` (CC:2492): the latch, else every track with a take, one section in Song and Band. It
     silences what the console would silence, but unmutes only lanes with `mutedByStop`.
  2. `headRate` on the repository's `Track` (LR:3295).
  3. `Future<void> get exclusiveSettled` on `MixSettingsCoordinator`: completes when no exclusive work is left (MSC:1149).
- **Files touched:** `lib/control/cubit/control_cubit.dart`, `lib/control/control_projection.dart`, `lib/app/mix_settings_coordinator.dart`,
  `packages/looper_repository/**`, their tests
- **Acceptance criteria:** with the native engine, in Multi, Sync, Band, Free and Song: Play after a foot Stop is heard; a track muted by hand before a foot Stop stays
  muted; one muted after a Stop from the app stays muted; so does one when the console enters Mute mode between Stop and Play; with every track muted by hand, all run
  silent; a second Play during a count-in changes nothing; under the power dialog Play does nothing. The pedal's own Play behaves as before.
- **Validation:** root `T` on `test/control`, `test/app`; `T(packages/looper_repository)`

### Phase 4: take timeline
- **Status:** Not started
- **Branch:** `feat/companion-take-timeline-p4`. **Depends on:** nothing. **Notes:** `takes.md` §2 to §5, §12
- **Scope:** `TakeTimelineReader` in `packages/daw_export`: manifest and `events.log` give `{sampleRate, loops [{start, length, num, den, bpm?}], tracks [{channel,
  name, lanes, pan, sounding}], inputs}`. A loop top is an `FX_TEMPO` entry (332) whose beat is near 0. No such entry, or Free or Song mode: no columns, with the
  reason. The reader exposes the log's version.
- **Files touched:** `packages/daw_export/**`
- **Acceptance criteria:** logs built in the test for one loop, a held transport, a retime, a track of two base loops and a take armed before the first loop give the
  right columns; a log of an unknown newer version or one before 14 gives no columns and says why.
- **Validation:** `T(packages/daw_export)`

### Phase 5: protocol
- **Status:** Not started
- **Branch:** `feat/companion-protocol-p5`. **Depends on:** nothing. **Notes:** `live-state.md`, `effects.md`, `app-and-ci.md` §9, §10
- **Scope:** `companion_protocol` complete, with fixtures. `mixerGainAt` and `mixerTravelFor` move from `lib/control/binding/mix_value_scale.dart` to
  `packages/audio_values`, with their test. Interfaces, models and one test each for `companion_server_client` and `companion_repository`. The protocol and the
  repository join the root's `dependencies`; the client is reached only through the repository. All three join the package test list. The SEG-295 row of
  `docs/PROGRESS.md` moves to the build stage.
- **Files touched:** `packages/{companion_protocol,companion_server_client,companion_repository}/**`, `packages/audio_values/**`, the six files that import the
  scale, `pubspec.yaml`, `pubspec.lock`, `tool/run_package_tests.sh`, `docs/PROGRESS.md`
- **Acceptance criteria:** every message, command and state value of this plan round-trips and has a fixture; a random mutation of a fixture throws
  `CompanionFormatException` or decodes, and never throws anything else; `ClockSync` finds the offset within `delay / 2` with one-sided spikes; the console's faders
  print the same decibels as before.
- **Validation:** `T(packages/companion_protocol)`, `T(packages/audio_values)`, root `T` on `test/control`

### Phase 6: app scaffold and CI
- **Status:** Not started
- **Branch:** `feat/companion-scaffold-p6`. **Depends on:** nothing. **Notes:** `app-and-ci.md` §8 to §11, `packages.md` §2, §3, `demo-spec.md` §1, §4
- **Scope:** `apps/companion` from the very_good template: Android and iOS, `main_production.dart` and `main_development.dart`, id `dev.aquiles.segno.companion`. Router:
  `go_router`, `StatefulShellRoute` with the six tabs, plus connect and edit; a stub `Page` and `View` per feature. Fonts, `appLocalizationsDelegates`. Platform files:
  `targetSdk = 36`, `INTERNET`, `allowBackup="false"`; `NSLocalNetworkUsageDescription`, `NSBonjourServices`, the `AVAudioSession` category `playback` in
  `AppDelegate.swift`; phones portrait only.
- **CI:** format, analyze and widget-method globs learn `apps/companion` and `apps/companion/packages/*`, also while there are none; `test/tool/bloc_imports_test.dart`
  scans both too. Job `companion`: no ALSA packages; app tests at 90; every package with `tool/run_companion_tests.sh`, which reads the package's `coverage_floor` and
  fails for a package without tests or floor; screenshots uploaded as `companion-screenshots`. Job `companion-apk`: a release APK signed with one committed test key,
  uploaded. A runner's own debug key is new each time, and an APK signed with it installs only after an uninstall that deletes the songs, takes and pairing.
  `license_check.yaml` drops its `branches: master` filter for pull requests, since stacked ones have another base, and gets a second call for `/apps/companion`. A
  dependabot entry.
- **Files touched:** `apps/companion/**`, `.github/workflows/{main,license_check}.yaml`, `.github/dependabot.yaml`,
  `tool/{run_companion_tests.sh,check_no_widget_methods.dart}`, `test/tool/*`, `AGENTS.md` verify loop (one line)
- **Acceptance criteria:** the APK artifact installs and shows six empty tabs in both layouts; two CI runs sign with the same certificate (`apksigner verify
  --print-certs` in the job); `dart pub deps` of the app names no `segno_engine`; the root suites are untouched.
- **Validation:** `T(apps/companion)`; CI green; manual: 1. install the APK artifact on the MagicPad2, 2. each tab opens, 3. install a later one over it

### Phase 7: app contracts
- **Status:** Not started
- **Branch:** `feat/companion-app-contracts-p7`. **Depends on:** 4, 5, 6. **Notes:** `packages.md`, `takes.md` §2 to §5, `demo-spec.md` §1, §2, §9
- **Scope:** the thirteen packages under `apps/companion/packages` with the interfaces and models of "Public interfaces" and one test each. Every outside dependency
  and dev dependency, once, those of phase 21 too (`console_repository` tests against the console's packages by path). `run_companion.dart` builds the clients and
  `App` provides the repositories and the two app-wide cubits, as stubs. All strings of the demo in `en` and `es`. The theme hook. The soloud define `no_xiph_libs` in
  the app's pubspec and in the player's. `writePretendTake`: a take of a few loops with a manifest, a log, stems and parts, the same each time, that phases 13, 16
  and 17 share. Test helpers: `pumpApp`, fonts for screenshots, `clippedTexts`, a console that answers from the pretend client.
- **Files touched:** `apps/companion/**`
- **Acceptance criteria:** the app starts in both flavors with stubs; every interface has a fake that implements it; phase 4's reader finds the pretend take's columns.
- **Validation:** `T(apps/companion)`; `bash tool/run_companion_tests.sh` in CI

### Phase 8: pedal art package
- **Status:** Not started
- **Branch:** `feat/companion-pedal-art-p8`. **Depends on:** 7. **Notes:** `effects.md` §6, §7
- **Scope:** `packages/pedal_art` takes `fx_stomp_spec`, `fx_stomp_graphics`, `fx_stomp_pedal`, `fx_stomp_textures`, `lib/common/still_picture.dart`, five tiles,
  thirteen fonts and their licenses. The line runs through `fx_stomp_face.dart`: the plain data (`FxStompFace`, `FxStompLed`, `FxStompKnob`, `fxStompKnobs`,
  `kFxStompKnobKeys`) moves; `fxStompFace()`, which reads `looper_repository`, `l10n` and `fx_art`, stays in the app as the adapter, with `fx_art.dart`. The two uses of
  `SurfaceTheme.displayFont` (`fx_stomp_spec.dart:438`, `fx_stomp_pedal.dart:1308`) become a constant of the package, equal to the theme's by a root test. `AppLog` in
  the tile loader becomes a callback. Font files live in the package's `lib/`; each app's pubspec declares the families from `packages/pedal_art/...`, so no
  `TextStyle` changes.
- **Files touched:** `packages/pedal_art/**`, `lib/looper/view/fx/stomp/*`, `lib/looper/view/fx/fx_art_view.dart`, imports in
  `lib/looper/view/sound/board/{board_layout,board_motion,board_closeup,board_pedals,board_shelf,board_ahead,board_deck,board_floor}.dart`, `sound_warm_up`,
  `lib/settings/view/setup_tile_art.dart`, `lib/app/{run_segno,font_licenses}.dart`, `tool/{stomp_textures.py,run_package_tests.sh}`, both apps' pubspecs and lock
  files, the tests that name these files
- **Acceptance criteria:** the screenshots of the root suites are byte-identical before and after; the barrel does not export `material_ui`; the licenses page lists
  the same fonts.
- **Validation:** render root screenshots on both commits, then `diff -r` the two folders: no difference; `T(packages/pedal_art)`

### Phase 9: console server
- **Status:** Not started
- **Branch:** `feat/companion-server-p9`. **Depends on:** 5. **Notes:** `app-and-ci.md` §5 to §7, `packages.md` §5, §6, §8
- **Scope:** `companion_server_client`: routes, the upgrade without compression, frame limits, clock replies stamped in the listener, `sendAll` with backpressure,
  closing, paced files with `Range`, `ETag` and `If-Range`, the newest download per device. On the main isolate behind its interface. Pace: `kDownloadBytesPerSecond =
  16 MiB`, to be set by hardware check 2.
- **Files touched:** `packages/companion_server_client/**`, its line in `tool/run_package_tests.sh`
- **Acceptance criteria:** tests on loopback cover each route and error; malformed, oversize and half-closed input leaves the server answering; for a client that never
  reads, the message generator stops, and its socket is gone 6 s later; `..` and symlinks answer 404; a download stops within one chunk of a pause; a resume wins over
  the same device's stalled, still open download; a taken port throws `CompanionBindException`; no log line holds a code or a token.
- **Validation:** `T(packages/companion_server_client)`

### Phase 10: console repository
- **Status:** Not started
- **Branch:** `feat/companion-repository-p10`. **Depends on:** 5. **Notes:** `app-and-ci.md` §5 to §7, `packages.md` §7
- **Scope:** `companion_repository`: pairing, tokens, devices, the session loop of each link (snapshot, patches, results, levels, anchors, waves), the checks of `rev`
  and `at`, the limits, `undo` keys. Tested over a fake server client in fake time.
- **Files touched:** `packages/companion_repository/**`, its line in `tool/run_package_tests.sh`
- **Acceptance criteria:** a tablet and a phone pair in one visit to the page; the same install id with a lost reply pairs again and leaves one record; a new code
  follows five wrong ones; a result never comes before the state it caused; a second link gets its own snapshot; a `hit` 300 ms old and a Stop 1.1 s old are
  refused and never run; the 65th waiting command pauses the reading; nothing is sent for 10 s while nothing changes, but for clock replies.
- **Validation:** `T(packages/companion_repository)`

### Phase 11: console bridge
- **Status:** Not started
- **Branch:** `feat/companion-bridge-p11`. **Depends on:** 1, 2, 3, 5. **Notes:** `live-state.md` (all), `app-and-ci.md` §1
- **Scope:** `CompanionBridge` with the exhaustive `switch`, its constructor with every owner, and `MixArea`: rig, transport, tracks, inputs, levels, anchors, waves,
  Play, Stop, and the wait of mix edits behind controller work. It wakes on `looperState`, `mixChanges` (LR:1098), `monitorChanges` (:2440), `monitorParamChanges`
  (:2469), names and take status, through one 33 ms gate, the shape of `lib/visualizer/application/waveform_display_controller.dart`. The other areas compile, hold
  their owners and answer `unsupported`. A harness that builds the bridge over the native engine, for phases 19 and 20.
- **Files touched:** `lib/companion/application/**`, `test/companion/**`
- **Acceptance criteria:** with the native engine: a remote level is saved, shows on the Mixer and survives a restart; while a controller sweeps one track, a remote
  drag of another ends on the remote's last value; both members of a pair are muted or neither; a mute of a recording track is `wouldInterrupt` and the take goes on;
  Stop is refused when nothing but a first take goes on, stops the loops that play beside one, and ends a count-in; a refused range or lock raises no notice on the console; the bridge imports no view.
- **Validation:** root `T` on `test/companion`

### Phase 12: the app's look
- **Status:** Not started
- **Branch:** `feat/companion-ui-p12`. **Depends on:** 7. **Notes:** `demo-spec.md` §1 to §5, §12
- **Scope:** `companion_ui`: `CompanionColors` (track, input, surface), `CompanionType`, `CompanionSpacing`, `CompanionScale` (the demo's size factor) as
  `ThemeExtension`s. Widgets: button, pill, stepper, segmented, `LevelFader` with the loop picture, `LevelSlider`, `PanSlider`, `Knob`, toast, dialog, name dialog,
  nav bar and rail, waveform painters, playhead, icons from the demo's paths. A drag is relative, starts after 4 px, reports start, change and end, and draws the
  `value` it is given, so a control whose hold has ended stands still under the finger. Double tap resets through the same three calls, so it is one undo step.
- **Files touched:** `apps/companion/packages/companion_ui/**`
- **Acceptance criteria:** a gallery suite matches `spec/shots` crops; a fader and a knob work with two fingers at once, with a screen reader and with arrow keys;
  `const` constructors where possible; no text is clipped at text scale 1.3.
- **Validation:** `T(apps/companion/packages/companion_ui)` and its screenshot tag

### Phase 13: link clients and the pretend console
- **Status:** Not started
- **Branch:** `feat/companion-link-clients-p13`. **Depends on:** 7. **Notes:** `packages.md` §3 to §8, §13, `takes.md` §7
- **Scope:** `console_link_client` (socket client, download with resume, routing), `token_store_client`, `document_store_client`, `discovery_client`. The pretend console:
  the demo's Paper Lanterns set, moving meters and playheads, three takes from `writePretendTake`, delay, silence and errors on request. It obeys the ordering rules,
  so app tests are honest.
- **Files touched:** those four packages under `apps/companion/packages`
- **Acceptance criteria:** against a scripted loopback server: a download cut twice ends byte-identical; a changed `ETag` starts it again; a full disk gives `NoSpace`; a
  document whose write is cut short keeps the old one; a keychain that fails to read means "not paired"; IPv4 addresses come before IPv6; every command kind changes
  the pretend console's state.
- **Validation:** `T` on each of the four packages

### Phase 14: the app's console repository
- **Status:** Not started
- **Branch:** `feat/companion-console-repository-p14`. **Depends on:** 7. **Notes:** `packages.md` §3, §8, `live-state.md` §6, §7
- **Scope:** `console_repository`: states, mirror, `ConsoleClock`, commands, holds, undo, silence and reconnect, known consoles.
- **Files touched:** `apps/companion/packages/console_repository/{lib,test}/**`
- **Acceptance criteria:** over a scripted link in fake time: each row of both tables under "Losing the link"; a held control ignores patches until its result and shows
  the console's newest text; a finger that stays down over a new `rev`, and over a reconnect, sends nothing more until it lifts; a value step is dropped when someone
  else moved the control; a new link clears the undo list; no command leaves before the first clock sample or while `quiet`.
- **Validation:** `T(apps/companion/packages/console_repository)`

### Phase 15: songs store
- **Status:** Not started
- **Branch:** `feat/companion-songs-store-p15`. **Depends on:** 7. **Notes:** `beat-sets-words.md` §7, §8, `demo-spec.md` §8, §10
- **Scope:** `songs_repository`: models, one JSON document with a version, saves 250 ms after the last change, undo of 40, set order, parts, words. Session link by id
  with the last known name. The playing place: song, part and page.
- **Files touched:** `apps/companion/packages/songs_repository/**`
- **Acceptance criteria:** a broken file is set aside, reported and never overwritten; the place survives a restart, and one that names a deleted song opens the set's
  first; limits of the drawing hold (name 32, part 14, bars 1 to 32).
- **Validation:** `T(apps/companion/packages/songs_repository)`

### Phase 16: edit model
- **Status:** Not started
- **Branch:** `feat/companion-edit-model-p16`. **Depends on:** 4, 7. **Notes:** `takes.md` §5, §8, §10, `demo-spec.md` §10, §11.3 to §11.10, §14
- **Scope:** `edit_repository`: `TakeEdit` in sample frames, every move as a pure function returning a new edit, scopes, undo and redo of 60, `runsOf`, part letters from
  what sounds, `asPlayed`, `render` in an isolate, streaming, with 5 ms joins, pan law `near 1, far cos(|pan|·π/2)`, 24-bit WAV at the take's rate, scaled down when the
  sum passes 1.0. Playback as a schedule over `TakePlayer`.
- **Files touched:** `apps/companion/packages/edit_repository/**`
- **Acceptance criteria:** the fixtures of `demo-spec.md` §14 pass for `runsOf` and part letters; an untouched edit renders its stems sample for sample; `asPlayed` with
  a trim and gains works for a take without columns; a schedule is ready at least 100 ms ahead; peak memory of a render does not grow with the take's length.
- **Validation:** `T(apps/companion/packages/edit_repository)`

### Phase 17: take player, takes store, screen
- **Status:** Not started
- **Branch:** `feat/companion-take-player-p17`. **Depends on:** 7. **Notes:** `packages.md` §2, §6, §10, `takes.md` §8, §9
- **Scope:** `take_player_client` over soloud: `LoadMode.disk`, `playScheduled`, 64 voices, own fake. `takes_repository`: takes on this device, one download at a time,
  `.part` and etag, trim, balance, star, listen, share. `share_client`, `screen_client`, `screen_repository`.
- **Files touched:** those five packages under `apps/companion/packages`
- **Acceptance criteria:** eight files scheduled on one clock start on the same frame (measured in the mixer's output, as the notes' probe did, in a tagged test); a
  take without stems can be listened to and not edited; a deleted console take that is on this device stays; a download waits through a lost link and goes on with
  the next access; the screen stays on while anyone holds it.
- **Validation:** `T` on each of the five packages

### Phase 18: the console's page
- **Status:** Not started
- **Branch:** `feat/companion-console-page-p18`. **Depends on:** 9, 10, 11. **Notes:** `app-and-ci.md` §1 to §5
- **Scope:** `CompanionCubit` and the page: a "Phones and tablets" row in the "This console" block, which is built also without a serial
  (`lib/settings/view/network_settings_page.dart:226`); route `segno/settings/network/companion`, also in `_setupRoutes` (`lib/app/segno_navigator.dart:264`). The
  page: switch, address and name, code with its remaining time, "<name> connected", devices with "connected" and Forget, a failed bind. Settings:
  `loadCompanionSettings`, `saveCompanionSettings` beside `loadReadoutViews` (`settings_repository.dart:727`), and the device store over them. `run_segno` builds the
  repository, `AppRuntime` the bridge. `AppRuntime.close()` (:387) closes the companion before `control.retireInput()`.
- **Files touched:** `lib/companion/{cubit,view}/**`, `lib/companion/application/companion_device_store.dart`,
  `lib/app/{run_segno.dart,view/app.dart,application/app_runtime.dart,segno_navigator.dart}`, `lib/settings/view/network_settings_page.dart`, `lib/l10n/arb/*`,
  `packages/settings_repository/**`, tests
- **Acceptance criteria:** off by default, and off opens no port; the first frame does not wait for the server; a taken port shows on the page; closing the app says
  `shuttingDown` before a cubit closes; the page's screenshots are in the PR.
- **Validation:** root `T` on `test/companion`, `test/settings`, `test/app`; `T(packages/settings_repository)`; the page's screenshot suite

### Phase 19: pedals over the link
- **Status:** Not started
- **Branch:** `feat/companion-bridge-fx-p19`. **Depends on:** 11. **Notes:** `effects.md` §1 to §5, §8, §10
- **Scope:** `fx_area.dart`: `looks`, `board`, `knobs`, `shelf`, the six pedal commands and `undoEdit`, over `FxEdits`. Saved sounds are read through settings and
  read again when they change. A hosted plugin is a named box with a switch and no knobs.
- **Files touched:** `lib/companion/application/fx_area.dart`, its helpers and tests
- **Acceptance criteria:** all 159 ready sounds load by id, "Double" twice; a stepped control's choices equal the console's texts, and any other control's text does at
  ten settings; a pedal switched on inside a dark rack lights only itself; `noRoom` puts the switch back; a turned knob sends under 200 bytes; a chain that changed
  by hand refuses the old `undo`.
- **Validation:** root `T` on `test/companion/fx_area_test.dart`

### Phase 20: beat, kits, sessions and takes over the link
- **Status:** Not started
- **Branch:** `feat/companion-bridge-music-p20`. **Depends on:** 11. **Notes:** `beat-sets-words.md` §1, §2, §5, §7, `takes.md` §6, §7
- **Scope:** `beat_area.dart` (click, signature, timing, kits, pads, hits), `sessions_area.dart` with the `interrupt` rule, `takes_area.dart` (list, files, pictures: a
  take without one answers `playing` while any track plays).
- **Files touched:** those three files and their tests
- **Acceptance criteria:** a hit sounds and is let go at once; a console without instruments sends no `instruments`; opening a broken session arrives as `failed` with its
  reason; with a take armed, `sessionOpen` is `wouldInterrupt` and the take goes on, and with `interrupt` it is saved and the session opens; the same while a first
  loop records; arming a take pauses a download and nothing refuses the take;
  a take renamed during its download goes on, a deleted one is `notFound`.
- **Validation:** root `T` on `test/companion`

### Phase 21: both ends together
- **Status:** Not started
- **Branch:** `feat/companion-end-to-end-p21`. **Depends on:** 9, 10, 13, 14. **Notes:** `app-and-ci.md` §7, `packages.md` §5, §11
- **Scope:** `console_repository/test/end_to_end/`: the real `SocketConsoleLinkClient` and `ConsoleRepository` against the real server and `CompanionRepository` over
  loopback, with a scripted `CompanionConsole` and a proxy that can cut, stall and release. Plain `test()`, never `testWidgets`. Scripts: pair two devices, snapshot,
  1000 mixed commands, cut and reconnect, a stall of 4 s and its release, a finger held across a session change, two devices on one fader, forget, wrong version, the
  same device twice, a download cut and one stalled.
- **Files touched:** `apps/companion/packages/console_repository/test/end_to_end/**`; a bug found is fixed in its package, in this PR
- **Acceptance criteria:** green 50 times in a row; both ends hold equal state after each script; of the commands sent into the stall, none older than its limit ran.
- **Validation:** `T(apps/companion/packages/console_repository)`

### Phase 22: finding, pairing, connecting
- **Status:** Not started
- **Branch:** `feat/companion-connect-p22`. **Depends on:** 12, 13, 14, 15, 17. **Notes:** `demo-spec.md` §4, `packages.md` §3, §7
- **Scope:** `lib/connect/`: consoles found, typed address, code entry, connecting, "Try it without a console". States: searching, none found, local network refused
  by iOS, wrong code, page closed, busy, turned off, forgotten, connected elsewhere, four devices already, wrong version with the side to update. The development build
  prints the link's round trip on this sheet. `lib/app/`: status in the nav, "Segno is off" page (never over Words), dimmed mirror, "Segno has no sound right now" for
  `running: false`, the toast for refusals, resume, the page to open at launch, keep awake on the playing pages.
- **Files touched:** `apps/companion/lib/{connect,app}/**`, tests
- **Acceptance criteria:** each state has a picture and a next step; from a cold start with a known console the last page is live without a tap; the code field takes
  a pasted code; the pretend mode says "Not a real Segno" on each page; ten refusals of one gesture show one toast.
- **Validation:** `T(apps/companion)` on `test/connect`, `test/app`; screenshots

### Phase 23: the playing header
- **Status:** Not started
- **Branch:** `feat/companion-header-p23`. **Depends on:** 12, 14, 15. **Notes:** `demo-spec.md` §4, §5
- **Scope:** `lib/playing/`: `PlayingScaffold` with song name, back and next song, tempo stepper and tap (last 5 taps, at least 3), undo, Play or Stop, and the bar
  strip: one segment per bar for `loopBars` 1 to 16, one bar otherwise. `PlayingCubit` keeps `SongsRepository.place` right: when `sessions.current` changes, by feet or
  another device, it moves to a song linked to it, the next one of the set first; with none it stops following and says so. Next song opens the linked session, with
  the question of "Opening a session"; without a link it moves the words only. When the current song's session is not the open one, the header offers "Open <session>".
- **Files touched:** `apps/companion/lib/playing/**`, tests
- **Acceptance criteria:** Play and Stop are disabled with the reason when `canPlay` and `canStop` are false, "Segno is recording" for a first take; a locked tempo shows
  a lock and why; the strip runs from the anchor, never from frames received; two songs with one session change without waiting for a new `rev`; the question names the
  recording; a killed app opens at the same song and part.
- **Validation:** `T(apps/companion)` on `test/playing`; screenshots

### Phase 24: Mix
- **Status:** Not started
- **Branch:** `feat/companion-mix-p24`. **Depends on:** 8, 22, 23. **Notes:** `demo-spec.md` §5.1; shots `t_mix`, `p_mix`
- **Scope:** `lib/mix/`: columns on a tablet, rows on a phone, level, pan, mute, pedal looks, loop picture with playhead, empty tracks with the inputs that record
  there. A track that records cannot be muted here. With no loop at all: "Record a loop on Segno and it shows up here".
- **Files touched:** `apps/companion/lib/mix/**`, tests
- **Acceptance criteria:** the picture matches the drawing; a drag redraws one column, not the page; eight fingers move eight faders; the fader keeps the finger's
  value while the console sends others; a track parked by Stop is not drawn as muted.
- **Validation:** `T(apps/companion)` on `test/mix`; screenshots

### Phase 25: Sounds, the board
- **Status:** Not started
- **Branch:** `feat/companion-sounds-p25`. **Depends on:** 8, 22, 23. **Notes:** `demo-spec.md` §5.2, §5.3, §14; shots `t_fx`, `p_fx`
- **Scope:** `lib/sounds/`: the strip, source, cables, pedals from `pedal_art`, main knob, speaker with level and pan, "Records to track", Mute, "Effects off", sound
  name. The two dialogs' buttons are not shown until phase 31.
- **Files touched:** `apps/companion/lib/sounds/{sounds.dart,cubit,view,board}/**`, tests
- **Acceptance criteria:** the geometry fixture of `demo-spec.md` §14 passes; a track with two inputs shows its runs; a plugin shows its box; an input that is not
  heard live says so.
- **Validation:** `T(apps/companion)` on `test/sounds`; screenshots

### Phase 26: Beat
- **Status:** Not started
- **Branch:** `feat/companion-beat-p26`. **Depends on:** 22, 23. **Notes:** `beat-sets-words.md` §1 to §5, `demo-spec.md` §6
- **Scope:** `lib/beat/`: pads for the chosen kit's list, played on touch down, multi-touch, nearest pad; kit, level; time signature, click mode and level, record
  timing; "Add a drum kit". Fill, patterns, roll, "Loop my hits" and "On the beat" are not shown. One line says that hits play as they arrive.
- **Files touched:** `apps/companion/lib/beat/**`, tests
- **Acceptance criteria:** four pads for a built-in kit, eight for an Impulse kit, no silent pad; ten hits in 100 ms send ten hits; a locked signature shows why.
- **Validation:** `T(apps/companion)` on `test/beat`; screenshots

### Phase 27: Words
- **Status:** Not started
- **Branch:** `feat/companion-words-p27`. **Depends on:** 22, 23. **Notes:** `demo-spec.md` §7, `beat-sets-words.md` §6
- **Scope:** `lib/words/`: `WordsFollower` (pure) counts laps from anchors by continuity and gives part, line and bars left; part bars, lines, cue card, Stay, Next,
  Stop, size, page-turn keys. It writes the part to `SongsRepository.place`.
- **Files touched:** `apps/companion/lib/words/**`, tests
- **Acceptance criteria:** the follower holds while stopped, starts over on a new `rev`, `boot` or loop length, survives a short reconnect, and is off with "Next
  part" by hand when `loopBars` is 0 or the mode is Free or Song; without a link the words stay, run on and say "Not following Segno"; with no console ever paired
  they work by hand; 3/4 and 7/8 count right.
- **Validation:** `T(apps/companion)` on `test/words`; screenshots

### Phase 28: Songs
- **Status:** Not started
- **Branch:** `feat/companion-songs-p28`. **Depends on:** 15, 22. **Notes:** `demo-spec.md` §8, `beat-sets-words.md` §8
- **Scope:** `lib/songs/`: list with drag order, song editor with parts grid, words, link to a console session, "Not on this Segno". The demo's Play button is not
  shown: the device has no loops to play. The text says the songs live on this tablet and that the set does not change the console's own session list.
- **Files touched:** `apps/companion/lib/songs/**`, tests
- **Acceptance criteria:** works with no console ever paired; the first run shows how to begin; undo is one step per field.
- **Validation:** `T(apps/companion)` on `test/songs`; screenshots

### Phase 29: Takes, list and listening
- **Status:** Not started
- **Branch:** `feat/companion-takes-p29`. **Depends on:** 17, 22. **Notes:** `demo-spec.md` §9, `takes.md` §8, §9, §12
- **Scope:** `lib/takes/`: list, star and Kept filter, detail with the waveform, listen (fetches the stereo mix, then plays it), sizes from the listed bytes.
  `DownloadCubit` joins the running download with the console's state. A take is one entry; nothing claims to know the songs inside it. The star is on this tablet, and
  the page says so.
- **Files touched:** `apps/companion/lib/takes/{takes.dart,cubit,view}/**`, tests
- **Acceptance criteria:** "still being made ready" for `stems: coming`; "waits while Segno records" for `takeRunning`; for a picture that waits, "The picture comes when
  Segno stops playing"; a full device says the take needs N MB and did not fit; a take deleted on the console says so; leaving the page stops the sound.
- **Validation:** `T(apps/companion)` on `test/takes`; screenshots

### Phase 30: Edit, the grid and the square
- **Status:** Not started
- **Branch:** `feat/companion-edit-grid-p30`. **Depends on:** 16, 17, 22. **Notes:** `demo-spec.md` §11.1 to §11.5; shots `t_edit`, `t_ecell`
- **Scope:** `lib/edit/`: header, grid with waveforms and playhead, zoom, the square dock (volume, fades, silence, borrow, put back, bring in, scopes), undo, redo,
  play, loop. The edit is saved after each step. Bringing in a square that was muted live fetches that track's dry stem and says "without its pedals". Take without
  columns: waveforms on a time ruler with trim and balance. The docks' host and the header's buttons take their content from the phases after this.
- **Files touched:** `apps/companion/lib/edit/{edit.dart,cubit,view,grid,square}/**`, tests
- **Acceptance criteria:** only the changed squares repaint; a tap on Play hands the player a schedule in the same turn; a square with nothing recorded says so and
  changes nothing; a killed app opens the edit after its last step.
- **Validation:** `T(apps/companion)` on `test/edit`; screenshots

### Phase 31: Sounds, the dialogs
- **Status:** Not started
- **Branch:** `feat/companion-sounds-dialogs-p31`. **Depends on:** 25. **Notes:** `demo-spec.md` §5.4; shots `t_sounds`
- **Scope:** `lib/sounds/dialogs/`: all knobs, add a pedal, pick a sound with the console's families and the player's saved sounds.
- **Files touched:** `apps/companion/lib/sounds/{dialogs/**,cubit/*,view/*}`, tests
- **Acceptance criteria:** of a Harmonizer's 31 controls only the visible ones are built; a turned knob rebuilds only itself; knobs with steps snap and print their
  choice without a round trip.
- **Validation:** `T(apps/companion)` on `test/sounds`; screenshots

### Phase 32: Takes, download, trim, balance, send
- **Status:** Not started
- **Branch:** `feat/companion-takes-download-p32`. **Depends on:** 16, 29. **Notes:** `takes.md` §5, §8, §9, `demo-spec.md` §9
- **Scope:** the download sheet (every stem and heard input, whole files, the real size first), trim handles, faders per track, send: the song or every track as WAV
  through the share sheet. The cubit joins `takes_repository` (trim, balance, share) with `edit_repository` (`asPlayed`, `render`). While the sheet is open the screen
  stays on and the sheet says "Keep the app open".
- **Files touched:** `apps/companion/lib/takes/{download,send,balance}/**`, `apps/companion/lib/takes/{cubit,view}/**`, tests
- **Acceptance criteria:** a take in two parts exports without a seam; the sheet shows the real size first; cutting Wi-Fi in the middle, and locking the phone, resume
  by themselves; the exported file has the right length and rate.
- **Validation:** `T(apps/companion)` on `test/takes`; screenshots

### Phase 33: Edit, parts, tracks and mix
- **Status:** Not started
- **Branch:** `feat/companion-edit-docks-p33`. **Depends on:** 30. **Notes:** `demo-spec.md` §11.4, §11.6, §11.8
- **Scope:** the part dock (cut out, play twice, earlier, later, longer, shorter, name, fades), the track dock (mute, alone, volume, pan, nudge ±100 ms), the Mix
  view with the part strip. No Sounds view and no "Record moves".
- **Files touched:** `apps/companion/lib/edit/{part,track,mix}/**`, `apps/companion/lib/edit/{cubit,view}/**`, tests
- **Acceptance criteria:** "Play it twice" makes two parts also in a take without a song; each move is one undo step; heard = not muted and nobody else alone.
- **Validation:** `T(apps/companion)` on `test/edit`; screenshots

### Phase 34: Edit, bar lines, checks and export
- **Status:** Not started
- **Branch:** `feat/companion-edit-export-p34`. **Depends on:** 32, 33. **Notes:** `demo-spec.md` §11.7, §11.9, §11.10
- **Scope:** "The beat" sheet (bars and beats of a loop, tap along, listen with a click), the check list with its two honest entries ("Is it 52 BPM in 4/4?", "It
  stops all at once"), send: the edited song or every track as WAV, "Edited" and "As played" in Takes.
- **Files touched:** `apps/companion/lib/edit/{beat,checks,send}/**`, `apps/companion/lib/edit/{cubit,view}/**`, `apps/companion/lib/takes/{cubit,view}/**`, tests
- **Acceptance criteria:** moving bar lines changes no sound; the export equals what playback sounded, within 1 LSB at 16 bits; a second export replaces nothing
  without asking.
- **Validation:** `T(apps/companion)` on `test/edit`, `test/takes`; screenshots

### Phase 35: documents and the last pass
- **Status:** Not started
- **Branch:** `feat/companion-documents-p35`. **Depends on:** 18, 19, 20, 21, 31, 34. **Notes:** `app-and-ci.md` §9
- **Scope:** READMEs, a `docs/COMPANION.md` with setup, limits, the iOS build on a Mac and the checks below, `docs/PROGRESS.md`, the follow-up issues of this plan. All
  screenshot suites are rendered once more over the whole stack and compared with the drawing, page by page. A last look for strings and packages nobody uses.
- **Files touched:** `docs/{COMPANION,PROGRESS}.md`, `apps/companion/README.md`, the packages' READMEs, CI lists
- **Acceptance criteria:** someone who has never built the app follows the document to a paired tablet; "For the owner's look" is one list with a picture for each entry.
- **Validation:** CI green on the last branch; then the manual checks below, by the owner

### Phase 36: the console announces itself (beside the stack)
- **Status:** Not started
- **Branch:** `feat/companion-announce-p36`, from `master`. **Depends on:** nothing but the port number. **Notes:** `app-and-ci.md` §6
- **Scope:** a static Avahi service file for `_segno._tcp` on port 7346, installed by the image recipe, with the checks in `run_network_config_tests.sh` and
  `verify-network-on-device.sh` and a row in `docs/NETWORK_PARITY.md`. It announces also while the server is off; the app then shows "Phones and tablets is off on
  this Segno". Needs a full image, not an app bundle. The PR says to merge it after phase 18.
- **Files touched:** `deploy/yocto/**`, `deploy/rpi/verify-network-on-device.sh`, `docs/NETWORK_PARITY.md`
- **Acceptance criteria:** the recipe tests pass; without this phase a typed address (`segno.local` or the shown number) works.
- **Validation:** the recipe's test script; manual: 1. flash, 2. open the app, 3. the console is in the list

### Phase 37: USB cable (later, not in this run)
- **Status:** Blocked on a hardware try
- **Branch:** `feat/companion-usb-p37`. **Depends on:** 35. **Notes:** `usb-link.md`
- **Scope:** Android first (Open Accessory, or tethering if the MagicPad2 offers it), then iPhone through usbmuxd. A console data client dials the device and pipes
  the stream into the server's own port. The protocol does not change.
- **Files touched:** decided after the try
- **Acceptance criteria:** the end-to-end suite passes over a dialled socket; no added noise on the outputs.
- **Validation:** manual: 1. a script proves the byte pipe on the console, 2. then this phase is planned

## Test Strategy
- **Contract:** one fixture per message, read by both sides. **Repositories and clients:** plain Dart tests on loopback, port 0, fake time for rates and backoff.
  Sockets never run inside `testWidgets`, which fakes `HttpClient`.
- **Both ends:** phase 21, before the pages, with a proxy that stalls. A clean cut does not find late commands or a half-open download.
- **Bridge:** the real `LooperRepository` with the native engine through the device-free pump, as the root suites do, so a command is proved to end in the engine and
  in settings.
- **App:** `bloc_test` for each cubit, `mocktail` for repositories, widget tests at 1194x834 and 440x956, the pretend console for screenshots.
- **Not provable here:** no Android SDK, Xcode or console in this container. The APK comes from CI, iOS from the owner's Mac. Timings on a device are in the checks
  below, not in a phase's criteria.

### Checks on the hardware (owner, after phase 35)
1. **Delay:** the development build shows the round trip on the connection sheet. Note median and worst on 5 GHz, near and at stage distance. Expect a median under 15
   ms (estimate, not measured). Then play pads: do they feel right?
2. **Sound:** eight loops, effects on six chains, 32-frame buffer. Read the callback counters (`le_cb_timing`) for 5 minutes in each state: server off; two devices
   on Mix; a finger moving a fader; a 400 MB download; opening Takes. The count of late callbacks must not grow. If the download adds any, lower
   `kDownloadBytesPerSecond` until it does not and write the number down.
3. **Take:** start a download, then arm a take. The download stops, the take has no gaps (`overrun_count` 0).
4. **Wi-Fi off in the middle of a set:** the loops go on, the pages dim within 3 s, the off page comes after about 11 s, the words stay, and all comes back by itself
   with the right values.
5. **Two devices** on one fader. **An expression pedal** sweeping one track while a finger moves another. **Tablet asleep** for ten minutes, then a pad.
6. **Next song with a take armed:** the app asks and names the recording. **Play after Stop** with one track muted by hand: it stays muted.
7. **Restart** the console while connected; **switch the feature off** while connected; **forget** the tablet.
8. **A real take:** loop tops found, bars right, wet stems against the mix by ear, time to render the stems. An hour-long one: time and space to download it.
9. **On the MagicPad2:** play in Edit starts within 100 ms of the tap; the Harmonizer's knobs scroll at 60 frames a second.

## Choices Made for the Owner
The owner asked not to be stopped. Each of these is built with its default and listed in its PR.

| Question | Default | Phase |
|---|---|---|
| After Stop, does Play bring back a track muted by hand? | no | 3 |
| May Next song end a running recording? | only after a question that names it | 20, 23 |
| How old may a tablet press be and still count? | 250 ms for pads, 1 s for the rest | 10 |
| What does Stop do while the first loop records? | nothing; it is disabled and says why | 11, 23 |
| May a tablet tap mute a track that records? | no, it would end the take | 11, 24 |
| Does the tablet's song follow the console's session? | yes, when a linked song exists | 23 |
| Words without a link? | they stay and run on until the player stops them; the drawing shows the off page there | 22, 27 |
| In Song mode, which section does Play start? | the one Stop kept, else the one selected on the console, as there; the app does not name it | 3 |
| Where does the star live? | on the tablet, so two devices do not share it | 29 |
| Is a long take downloaded whole? | yes, with its size shown first | 32 |

## Alternative Approaches Considered
| Approach | Why not |
|---|---|
| The app as a MIDI or OSC controller | no state, names, waveforms, takes or results |
| A web page served by the console | no audio engine for Edit, no keep-awake, no USB later; the owner chose an app |
| `shelf` or gRPC | `shelf` cannot switch compression off; two routes and one socket need no framework |
| Server on its own isolate | isolates share one heap, so it saves parsing, not collection pauses; the interface allows it later if check 2 asks |
| Counting frames back to the console for flow control | TCP and one `addStream` already do it |
| Sending every knob's 101 texts, or its curve | tables to keep fresh, or a third copy of `FxParamInfo`'s maths, to save a number one round trip |
| Stamping a pad with the time of the touch | nothing uses it while hits play on arrival; it needs platform code on iOS. It comes with the drum engine |
| A guard that holds a take during its download | ids looked up per request, `ETag` and 404 cover rename, new stems and delete; a guard could refuse the player's next take |
| Tokens in a plain document | one package less, but the platform's keychain is the standard for a token, and on iOS app support is backed up |
| Pictures of the pedals from the demo | English labels baked in, wrong knobs for some variants, a second source to keep |
| Whole-state undo | would revert what the feet did since |

## Risk Analysis & Mitigation
| Risk | What the code says | Mitigation |
|---|---|---|
| Downloads disturb the audio | one thread streaming memory slowed the callback 1.8 times (#1914) | paced, one per device, stopped while armed; measured in check 2 before the feature leaves draft |
| A take's picture disturbs the audio | `readPeaks` reads the whole master, unpaced, and cannot be cancelled | computed once, one at a time, not while a track plays; a Play right after it starts overlaps it once |
| **Edit does not sound like the mix** | wet stems are mono, without pan and Track-stage effects; backing tracks are only in the mix (`takes.md` §5) | said on the Edit page when a take has either; the fix is an engine change with its own issue |
| **Takes with no grid** | Free and Song mode have no shared loop; before log version 14 there is no beat | time ruler with trim and balance, not a wrong grid |
| **Play differs from the pedal's Play** | the pedal's Mute-mode Play also unmutes hand mutes | on purpose; tested in five modes; on the owner's list |
| **Built-in kits have four sounds** | `packages/segno_engine/src/core/synth_voice.c:390` | four pads, not the drawing's six or nine |
| **Loops read from the log are inferred** | from `engine_process.c:1455`, never tried on a real take | the bars sheet corrects it; check 8 |
| **An hour-long take is several GB** | about 1.7 MB a second with five lanes and two inputs (`takes.md` §8) | the size is shown first; downloading a stretch is a follow-up if check 8 asks for it |
| A pedal swept without a pause holds up the tablet's faders | `acceptingEdits` is false meanwhile (MSC:288); the console's own faders have the same limit | the newest value lands when the sweep rests; own issue for the console's side |
| The console app is one process, root, no firewall | an uncaught error restarts it | rule 1 with tests for hostile input; routes by listed name only; off by default |
| `dart:io` reads a whole WebSocket message before we see its size | no limit in the SDK | only paired devices reach the socket; the link closes at once |
| A moved `FxCubit` body changes the console's Sound page | 25 methods, many rules | phase 1 changes no behaviour and stands alone; old tests unchanged |
| The pedal art moves fonts and tiles | a wrong family falls back silently | byte-identical screenshots as the gate of phase 8 |
| The committed test key is public | anyone can sign an update for that build | for test builds only; a store build gets the owner's own key and needs one new install |
| Many agents, one tree | | contracts first, one owner per file, waves as barriers |
| Protocol drift between console and app updates | separate installs | version in `hello`, one clear screen |
| Two apps' songs differ | songs live on the tablet, by decision | said on the page |

None of the settled decisions is impossible in the code. The bold rows are where the drawing promises more than the data holds. They ship reduced and are listed for
the owner in their PRs.

## Dependencies & Prerequisites
Flutter 3.50.x, very_good_cli 1.5.0 as CI pins it. New: `crypto` (now transitive, becomes direct); in the app `go_router`, `flutter_soloud` 5.6.1 exactly, `bonsoir`
^7.1.6, `flutter_secure_storage` ^11.2.0, `wakelock_plus` ^1.8.2, `path_provider` ^2.1.6, `share_plus` ^13.3.1. Each passes the licence check. The owner's Mac for
iOS, the MagicPad2, a console for the checks, a full image for phase 36.

## Success Criteria
```success-criteria
GOAL: A tablet or phone controls a real Segno over Wi-Fi, follows it live, and lists, downloads, edits and exports its takes, without changing the console's sound.
SUCCESS CRITERIA:
- Both sides agree on every message | verify: T(packages/companion_protocol) and the end-to-end suite of phase 21 pass
- Every command ends in the console's own owner and is saved | verify: root T on test/companion passes
- A late or stale command never acts | verify: the stall and session-change scripts of phase 21 pass
- The console is unchanged with the feature off | verify: root suites pass; root screenshots differ only on the Network page
- The app needs no engine | verify: CI job companion passes without ALSA headers
- Both layouts match the drawing | verify: manual: 1. open the companion-screenshots artifact, 2. compare with the drawing, page by page
- No late callbacks are added | verify: manual: hardware check 2
- A lost link harms nothing | verify: manual: hardware checks 4 and 7
NON-GOALS: drum patterns, pedal re-rendering in Edit, late or stray-hit findings, As a song on Segno, web, USB in this run, encryption of the link
VERIFICATION COMMAND: bash tool/run_package_tests.sh && bash tool/run_companion_tests.sh
```

## Success Metrics
Median round trip (check 1). Late callbacks per hour with two devices: no more than without (check 2). No crash of either app.

## Resources, Documents and Later Work
- **Resources:** 36 build agents over eight waves, at most ten at once, each in its own worktree. One orchestrator rebases and watches CI. The arm64 bundle job runs
  on every PR, so the branches of a wave are pushed together, not commit by commit. If ten are too many for the machine, wave C runs its console and app halves one
  after the other.
- **Documents:** `docs/COMPANION.md`, a README for the app and each package, `docs/PROGRESS.md`, `docs/NETWORK_PARITY.md`.
- **Issues to open:** a drum engine with patterns and time-stamped hits; stereo stems with the Track-stage effects, which make Edit exact; the console's own faders during
  a controller sweep; the empty root password. Later: downloading a stretch of a take, a star the console shows too, an edit rendered by the console, an edit as a
  session, TLS once the image has real accounts.

## References
- Internal: `lib/app/application/app_runtime.dart`, `lib/visualizer/application/waveform_display_controller.dart`, `docs/formats/performance-event-log-format.md`,
  `docs/formats/performance-manifest-format.md`, `docs/TRACKING.md`
- Related: `docs/brainstorm/2026-12-25-companion-app-brainstorm-doc.md`, PR #2330, SEG-90 (audio and memory traffic), #1914, #1824
- SDK: `HttpServer.listenOn`, `HttpClient.connectionFactory`, `WebSocketTransformer.upgrade`, `WebSocket.addStream` in `dart:io`
