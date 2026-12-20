# Import an audio file into a loop track

<!-- cspell:ignore Signalsmith retimed retimes reclock reclocks -->

Date: 2026-12-20. Tracking: SEG-225 (`needs-plan-approval`). Base: `master`
at `01fd3bdd5`. Every `file:line` below is on that head.

Status: written for the owner's approval. Nothing is built. Section 3 lists
the decisions the owner approves; the parts in section 5 follow only after
that approval.

## 1. What the player gets

From Library > Audio, a player picks a file, taps **Use in loop**, chooses an
empty track and a timing, and taps **Load into Track N**. The track then
holds the file as an ordinary take, stopped, and the other tracks keep
playing. The three timing choices are the accepted ones (accepted behaviour
§6.5, `docs/handoff/segno-app/accepted-behavior.md:502-508`):

- **Use file tempo:** the loop takes the file's tempo. Only offered while no
  other track holds audio at another tempo.
- **Adapt to loop tempo:** the file is time-stretched to the rig's tempo,
  pitch unchanged.
- **Leave unchanged:** the file keeps its length and pitch.

The tempo-dependent choices need a confirmed **Bars in the file** count. A
file on a USB drive is copied to Internal first, so the drive can come out.
Under an external MIDI clock only Adapt is offered, and only once the clock
is synced.

Why: a player cannot bring a prepared groove or chord part into a track
today. The Looper X has this dialog (`docs/reference/looperx-feature-ux-reference.md`
§10: an Import Audio dialog with a Number of Bars step and a progress
screen). The Sheeran Looper app imports onto a track, follows the tempo, and
sets it in an empty rig.

## 2. What is on master (verified)

### Engine

- **Session recall is the only way audio gets into a track today.**
  `le_engine_import_track_lane` (`segno_engine_api.h:4636`,
  `engine_session.c:66-158`) fills an EMPTY track's lane with mono PCM, and
  `le_engine_commit_session` (`segno_engine_api.h:4798`,
  `engine_process.c:7195-7290`) then sets the master length, resets
  `loop_iteration` and the grid, and parks the tracks STOPPED. That commit
  resets the shared clock, so it is safe only on an empty, stopped rig.
  `LooperRepository.applySession` (`looper_repository.dart:5174`) also
  clears every track destructively first. It cannot load one track while
  others play.
- **Bounce installs a stereo image on one track in one callback drain.**
  `le_engine_bounce` (`segno_engine_api.h:5236-5268`) puts an image on lanes 0
  and 1 with lane pans -1 and +1, sets its length and clock, parks it
  STOPPED, and files one `LE_HIST_BOUNCE` entry. It refuses a length that
  does not fit the loop mode (`LE_ERR_MODE_MISMATCH`). It needs a finished
  memory render as its source and an existing loop. No Dart code calls it
  yet.
- **Undo and Clear.** A first take is a base image with undo depth 0; Undo
  past it is undo-to-empty, and Redo brings it back with its clock
  (`engine_process.c:5966`, `:5977`). `le_engine_clear_undoable`
  (`segno_engine_api.h:2744`) is the Clear the app uses
  (`LooperRepository.clear`, `looper_repository.dart:4455`). When the last
  track clears, `handle_clear` resets the clock and calls
  `le_forget_derived_tempo` (`engine_process.c:4568-4592`): a tempo a take
  derived is dropped, a tempo the player set is kept (SEG-117).
- **Loop modes.** `le_mode_span_fits` (`engine_private.h:4237`): in Multi a
  take's span equals the loop; in Sync and Band it is ½, 1, 2 or 4 loops; in
  Free and Song any length, on its own clock. The first take in Multi, Sync
  or Band derives a whole-bar tempo between 30 and 300 BPM, nearest 120,
  unless a tempo is set (`finalize_master`, `engine_process.c:1662`;
  `sync_grid_to_loop` `:1106-1123`). A take shorter than its span keeps its
  position with silence after it (accepted behaviour §2, item 7).
- **Length limit.** A take is at most `max_loop_frames`, set from the
  player's Max loop length (`lib/app/audio_bootstrap.dart:153`), ceiling
  `LE_MAX_LOOP_SECONDS` 600 (`engine_private.h:117`).
- **Decoding (SEG-60).** `le_backing_decode_file` and `le_backing_probe_file`
  (`segno_engine_api.h:3414`, `:3425`; `engine_decode.c`) read WAV (16, 24,
  32-bit PCM and 32-bit float, plain or EXTENSIBLE, mono or stereo) and MP3,
  refuse everything else before a decoder sees it, refuse files over 15
  minutes and decodes that would leave less than 512 MiB free, and return
  interleaved stereo at the engine rate in a `le_backing_buffer`. The
  decoder was fuzzed (SEG-60 plan D2a). `NativeAudioDecoder` runs it in
  `Isolate.run`.
- **Time-stretch.** `le_stretch_render_offline`
  (`src/stretch/le_stretch.h:108`, Signalsmith Stretch) renders a buffer to
  an exact output length at a given ratio and pitch. Its header already
  names the import Adapt seam. It is engine-internal: not in
  `segno_engine_api.h` and not bound in Dart.
- **Tempo follow (SEG-56 Part 4).** With Follow tempo on, a take recorded at
  one tempo is retimed when the tempo changes, pitch kept by the cache
  worker's renders. An imported take is an ordinary take for this.

### App

- **The asset store (SEG-60 Part 4).** `BackingAssetStore.import`
  (`packages/backing_repository/lib/src/backing_asset_store.dart:87`)
  digests a file, copies it to `Backing tracks/<16 hex>/<name>`, probes the
  copy, and writes `info.json` (digest, name, rate, channels, frames, 512
  peaks). It accepts `.wav` and `.mp3` (`:49`). Nothing in `lib/` calls it.
- **USB.** `StorageRepository` has no read hold. The SEG-60 plan's D8
  specifies `withReadHold` and its Part 9 is not built. `listUpdatePackages`
  (`storage_repository.dart:960`) is the precedent for listing files on a
  drive.
- **Library > Audio** (`lib/library/view/library_audio_tab.dart`) lists two
  folders, Performances and Sessions (`library_audio_state.dart:5`). Its
  Internal / USB drive segment exists, and a readable drive shows an empty
  box (`library_audio_tab.dart:146-148`). SEG-171 (To Do) removes that
  segment until the import lands. There is no Use as backing or Use in loop
  button.
- **MIDI clock.** The engine has `le_clock_state` (INTERNAL, WAITING,
  SYNCED, LOST; `segno_engine_api.h:203-214`). Dart sees only
  `TempoSource.external` (`packages/audio_values/lib/src/tempo_source.dart`,
  marked unused). SEG-66 is in build.
- **Sessions** save each lane image as `track{i}_lane{l}_L{ordinal}.wav`
  (`session_repository.dart:2438-2442`), schema 22 (`session.dart:1138`).

### Design

The segno-design snapshot at `d6f1a4f` (the commit in
`.github/segno-design.sha`), page `18 Audio library, backing & import`,
draws four import screens: `12 / Track import / Choose destination`,
`13 / Ready to load`, `14 / No empty tracks` and `15 / USB source`. All four
show Leave unchanged selected and a file with no tempo. Boards `01` and `02`
draw the **Use in loop** button on the preview card. The study
`docs/design/audio-library-study.js` (`importPlan` `:105-121`,
`timingBody` `:128-131`, `trackImportBody` `:132-135`, the commit `:192-209`)
covers the rest of the flow, which is not drawn. I read the snapshot, not
the live file: no Penpot tab was connected to the MCP plugin in this
session. Section 6 lists what needs drawing.

## 3. Decisions for the owner

Each has a recommendation. The parts in section 5 assume it.

### Q1 Formats: WAV and MP3, the backing player's set

Import reads through `le_backing_decode_file`, so it accepts what the
backing player accepts: WAV 16/24/32-bit PCM and 32-bit float, mono or
stereo, and MP3. Anything else is listed with its reason and cannot be
chosen, as the backing list does.

Not now: AIFF and CAF would need our own header parser extended and fuzzed;
FLAC waits for the miniaudio update the SEG-60 plan names (CVE-2024-41147);
M4A needs an AAC decoder, which the console does not ship. Each is a
separate change to the one decoder, and every user of the decoder gets it
at once.

### Q2 Storage, Undo and Clear: an imported take is an ordinary take

- **The source.** An Internal file (a recording's audio or a session
  mixdown) is decoded where it is. A USB file is first copied into Internal
  (Q7). The original is never changed.
- **In the session.** The take is two lane images, the file's left and right
  on lanes 0 and 1 with pans hard left and right, exactly as Bounce lays out
  a stereo image. A mono file is copied to both lanes, so there is one
  layout. Save writes them like any lane images (lane pans are already
  saved, `session.dart:76`), so there is **no session schema change** and no
  link from the session back to the file.
- **Undo.** The import goes through the Bounce install, so it is one
  `LE_HIST_BOUNCE` entry whose earlier state is the empty track. Undo right
  after an import empties the track and puts back the lane count and pans it
  had; Redo puts the take back. The player sees the same thing as Undo of a
  first recorded take. Plain `le_engine_undo` refuses a Bounce entry on top,
  so `LooperRepository.undo` and `redo` send a Bounce entry on top to
  `le_engine_bounce_recover`. No Dart code does that yet; SEG-64 needs the
  same routing when it wires Bounce, and Part 2 builds it once for both.
- **Overdubs** on an imported take are ordinary layers.
- **Clear** is the undoable Clear, as for any take. When an import set the
  loop's tempo (Q3), Clear All forgets that tempo the way it forgets a
  tempo a first take derived (SEG-117).
- **After Save and reopen,** the take is plain recorded audio.

### Q3 Empty rig: the import sets the loop, in every mode

Recommended: yes. The Sheeran app does it, and the study's `tempoChange`
assumes it.

| Mode | Use file tempo | Adapt | Leave unchanged |
|---|---|---|---|
| Multi, Sync, Band, empty rig | Loop length = the file; tempo = bars × beats per bar × 60 / seconds; latched as a derived tempo | Needs a tempo set on the rig: the length is the confirmed bars at that tempo. With no tempo set it is disabled: "Set a tempo first, or use the file tempo." | Loop length = the file; tempo derived as a first take's (whole bars, nearest 120, 30-300) |
| Multi, a loop exists | Only when the file tempo equals the rig's | Length = bars at the rig tempo; span = the loop | Span = the loop |
| Sync, Band, a loop exists | As Multi | Span = the smallest of ½, 1, 2, 4 loops that holds it | As Adapt |
| Free, Song | Sets the tempo if no track holds audio; the take keeps its own clock | Length = bars at the rig tempo, own clock | Own clock, the file's length |

A file longer than its span is refused with the reason ("This file is longer
than the loop. Adapt it to fewer bars, or record instead."), never cut. A
file shorter than its span plays at the start of the span with silence
after it, as a short recorded take does. A file over the Max loop length is
refused naming the limit. A file tempo outside 30-300 BPM is refused, as the
study does.

### Q4 Bars in the file: prefilled, never assumed

There is no tempo metadata reader in the decoder, and the accepted text
forbids an invented BPM. So File tempo reads **Unknown** until the player
confirms a bar count. The count starts at the whole-bar count nearest 120
BPM (the same rule a first take uses) and is marked unconfirmed until the
player taps **Use bar count**. The study's draft starts at 4; the
recommendation is the nearest-120 count, because 4 is wrong for most files
longer than eight seconds.

### Q5 Adapt is baked, within ½× to 2×

**Baked, not live.** Follow tempo (SEG-56 Part 4) already retimes a take
recorded at another tempo, pitch kept. It cannot stand in for Adapt: Follow
is a per-track setting the player can turn off, and with it off a take plays
at its own speed, which is Leave unchanged. In Multi a take's span must
equal the loop when it lands. So Adapt renders the file once, at import, to
exactly the confirmed bars at the loop tempo, with `le_stretch_render_offline`
as the pitch/time plan §5 designates. After that the take is ordinary and
Follow treats it like any other.

**Range.** Adapt refuses a stretch beyond half or double the file's length
("Too far from the loop tempo to adapt. Leave it unchanged or choose another
bar count."). Signalsmith accepts up to 16×, but beyond 2× a drum groove
smears audibly. This is a taste call; any limit is a one-line constant.

### Q6 Drawing

The Penpot page draws the four Leave-unchanged screens. Section 6 lists the
states that need drawing before the part that ships them.

### Q7 A USB file is copied to Internal first, as accepted

Accepted behaviour §6.5 and frame `15 / Track import / USB source`
("Copies from USB into Internal.") say a USB import makes a managed internal
copy. The plan keeps that: the copy goes into the backing player's
content-addressed store (`BackingAssetStore.import`), under a read hold so
eject waits for it, and later imports of the same bytes reuse it. The
copies are listed as **Imported audio**.

The review raised a smaller alternative: decode straight from the drive.
The decode reads the whole file, so the drive can come out once it ends, and
Part 5 would shrink to listing the drive. The player then cannot use the
file again without the drive. This changes accepted design, so it is the
owner's call; the recommendation is the accepted copy.

## 4. Architecture

Layer rules from `.claude/rules/layered-dependencies.md`. Nothing below
copies a listed skip.

```
lib/library/view/track_import_page.dart  TrackImportPage (BlocProvider(create:)) and its view
lib/library/cubit/track_import_cubit.dart TrackImportCubit, TrackImportState
        │ reads
        ├── LooperRepository      probeImport, checkImport, importIntoTrack, rig facts
        ├── BackingRepository     store.import (Part 5 only), the Imported audio list
        └── StorageRepository     withReadHold, listAudioFiles (Part 5 only)
                │
segno_engine (data client)        le_engine_bounce with a buffer source, AudioDecoder.probe/decode/adapt
```

- **`TrackImportCubit`** lives in `lib/library/cubit/`, next to
  `new_loop_cubit.dart`, and the page in `lib/library/view/`. It composes the
  repositories, as cubits may. It does not import a client package, Flutter
  or another cubit, and it is created in `BlocProvider(create:)` on the
  page. It decides "No empty tracks"; the **Use in loop** button only
  navigates, so no view reads a repository outside `BlocProvider(create:)`
  (views under `lib/library/` doing so is a listed skip).
- **`BackingRepository` is not provided to the widget tree today** (it is
  passed only into `AppRuntime`, `lib/app/view/app.dart:550-586`). Part 5
  adds `RepositoryProvider.value` for it in `App`.
- **`LooperRepository` gets the decoder through its constructor**, the shape
  `BackingRepository` already has. `lib/app/run_segno.dart` builds one
  `NativeAudioDecoder` (moved above the `LooperRepository` construction at
  `:149`) and passes the same instance to both. The decoded buffer never
  leaves the repository.
- **Its public model is its own:** `TrackImportFile` (frames, rate,
  channels, duration, or the reason it cannot be read; built from
  `AudioDecoder.probe`), `TrackImportTiming` (sealed: `fileTempo(bars)`,
  `adapt(bars)`, `unchanged()`), `TrackImportCheck` (the study's
  `importPlan` reasons) and `TrackImportOutcome`. No `segno_engine` type is
  re-exported (the audio repositories' re-exports are a listed skip).
- **Calls:** `probeImport(path) → TrackImportFile`;
  `checkImport(track, file, timing) → TrackImportCheck`, pure, against the
  rig's current facts; `importIntoTrack(track, path, timing) →
  TrackImportOutcome`, which re-checks, decodes, adapts when asked and
  installs.
- **The cubit composes the USB copy:**
  `storage.withReadHold(drive, purpose, () => backing.store.import(path))`.
  No repository imports another.
- **Sessions and other operations.** The import registers with the existing
  `operation_guards` registry, so a session Open, a New session or a Bounce
  waits for it or is refused, and an import is refused while one of those
  runs. The Library's session mixdowns are not touched by an import.

### Native contract

The install reuses the Bounce path: `le_bounce_install`
(`engine_process.c:5330`) already parks a track STOPPED with its lap,
reclocks the master through `reclock_to` when asked, takes the empty track
as its earlier state, and files the history entry. Part 1 gives
`le_bounce_request` a second source, a decoded buffer, next to the render
job:

```c
typedef struct le_bounce_request {
  uint32_t job;                /* a DONE memory render, or 0 with `buffer` */
  le_backing_buffer* buffer;   /* an import: stereo at the engine rate; ownership passes on LE_OK */
  int32_t destination;
  int32_t loop_frames;         /* an import on an empty rig: the loop's length; else 0 */
  /* ... the existing fields: keep_sources, topology, lane_fx, track_fx ... */
} le_bounce_request;
```

For an import, Dart has already computed and checked the span, the bars and
the tempo, so the native side only checks what it owns: the destination is
EMPTY and not busy (`le_bounce_blocked`), the length fits `max_loop_frames`
and `le_mode_span_fits` (`LE_ERR_MODE_MISMATCH`), and `loop_frames` is 0
unless every track is empty. With `loop_frames` it sets the master length
and the grid and latches the tempo Dart set as derived, so
`le_forget_derived_tempo` drops it on Clear All. An import keeps the
destination's chains, volume and mutes, where a Bounce resets them. The
transforms reset as `le_engine_import_track_lane` resets them.

```c
LE_EXPORT int32_t le_backing_buffer_adapt(const le_backing_buffer* in,
                                          double ratio, int32_t out_frames,
                                          le_backing_buffer** out);
```

A non-cyclic `le_stretch_render_offline` at unchanged pitch to exactly
`out_frames`, with the same 512 MiB floor check the decoder makes. Dart
reaches it as `AudioDecoder.adapt(DecodedAudio, ratio, outFrames)`, so it
runs in `NativeAudioDecoder`'s `Isolate.run`, never on the UI isolate, with
the existing `DecodedAudioOwnership` rules for both buffers.

## 5. Parts

Stacked PRs in dependency order. Each part ships something that works and
is tested, and stays under the 700-production-line review ceiling. Every
part's PR title ends `(SEG-225)` and says `Refs SEG-225`; the last says
`Closes SEG-225`. Branches: `feat/audio-import-into-track-p<K>`. A part
that changes the UI follows its design PR (Penpot edit and segno-design
snapshot), linked both ways.

```
Part 1 native ── Part 2 repository ── D1 design ── Part 3 page ── Part 4 Adapt
                                                       └─ D2 design ── Part 5 USB (after SEG-171)
                                                       └─ Part 6 clock (after SEG-66)
```

### Part 1. Native: the Bounce install takes a decoded buffer (about 450 lines)

`le_bounce_request.buffer` and `loop_frames`, the admission checks, the
chains kept for an import, the mono-to-both-lanes copy. Files:
`segno_engine_api.h`, `engine_commands.c` (`le_bounce_prepare`,
`le_bounce_post`), `engine_process.c` (`le_bounce_install`),
`engine_private.h`. Native tests in a new `test_engine_import_take.h`:
installs while another track plays without moving its position; refuses a
busy track, a too-long take and a misfit span; `le_engine_bounce_recover`
empties the track and restores its lane count and pans, and redoes it;
Clear All after a defined loop forgets the tempo; a reopen keeps the take.
Plain, ASan and telemetry-off runs.

If the diff passes the ceiling, it splits here, decided in advance: **1a**
installs on a rig with a loop and in Free/Song; **1b** adds `loop_frames`,
the empty-rig loop and its tempo.

### Part 2. Dart seam, `LooperRepository` import, and Undo of a Bounce entry (about 500 lines)

`segno_engine`: the binding, `AudioEngine.bounce` with a buffer source,
`bounceRecover`, the fakes in `mock_audio_engine.dart`, and
`packages/segno_engine/tool/check_ffi_symbols.sh`'s list. `looper_repository`:
the constructor's `AudioDecoder`, `probeImport`, `checkImport`,
`importIntoTrack` for Leave unchanged and Use file tempo, the models in
section 4, and `undo`/`redo` routing a Bounce entry on top to
`bounceRecover`. `lib/app/run_segno.dart`: one decoder for both
repositories. Tests: unit tests of `checkImport` for every cell of the Q3
table; against the native library, an Internal WAV lands stopped in each
mode; Use file tempo on an empty rig sets the tempo; a refused import
changes nothing; Undo and Redo after an import; a session saved after an
import reopens with the take. The method has no caller outside tests until
Part 3, and the PR says so.

### D1. Design: the import page states (before Part 3)

Section 6, items 1-5, Adapt included, so Part 4 needs no design PR of its own.

### Part 3. The import page for Internal files (about 600 lines)

`TrackImportCubit` and `TrackImportPage`: the timing choices, Bars in the
file, Preview file (the Library's existing audition), the destination list,
Load, the progress state and Audio loaded. **Use in loop** on the preview
card for Performances and Sessions items. Adapt shows disabled with its
reason until Part 4. Any tempo source other than the rig's own (a future
`TempoSource.external`) refuses the import with "Wait for a stable MIDI
clock before importing.", tested with a fake, so the console fails safe
before Part 6. Tests: `test/library/cubit/track_import_cubit_test.dart`
(`blocTest` with mocktail repositories: a decode refusal, a track filled
between the check and Load, a session Open during an import), widget tests,
the `library_track_import_*` screenshot suite against the Penpot frames, ARB
strings in every locale.

If it passes the ceiling, Bars in the file and Preview file move to a 3b, and
3a ships Leave unchanged only.

### Part 4. Adapt to loop tempo (about 400 lines)

`le_backing_buffer_adapt`, `AudioDecoder.adapt` and its fake,
`importIntoTrack`'s adapt path, the ½×-2× check, and the choice enabled on
the page. Native test: a 2-bar file at 84 BPM adapted to 120 BPM has exactly
the frames of 2 bars at 120, pitch unchanged by a spectral check (the SEG-56
Part 5 criterion).

### D2. Design: the USB list and Imported audio (before Part 5)

Section 6, item 6.

### Part 5. USB sources and Imported audio (about 600 lines, after SEG-171)

SEG-171 lands first: it is a small removal of the empty USB box, and this
part then brings the segment back with files instead of having two possible
bases. `StorageRepository.withReadHold` as the SEG-60 plan's D8 specifies it
(one lease registry; eject is refused naming the copy; a pulled drive aborts
the copy and leaves nothing); SEG-60 Part 9 then reuses it.
`StorageRepository.listAudioFiles(drive)`, modelled on `listUpdatePackages`.
The Audio tab's USB segment lists the drive's WAV and MP3 files, the
unreadable ones with their reason. `RepositoryProvider.value` for
`BackingRepository`. A USB import copies through `backing.store.import`
under the read hold, then imports the copy. A third folder, **Imported
audio**, lists the store's copies (`BackingAssetStore.list`). **Use in loop**
on USB and Imported audio items. Tests: `blocTest` for eject refused and a
drive pulled mid-copy, `storage_repository` tests for the hold.

If it passes the ceiling, the Imported audio folder moves to a 5b.

### Part 6. Under an external MIDI clock (about 250 lines, after SEG-66)

Waits for SEG-66 to expose the clock state (WAITING, SYNCED, LOST) in Dart.
Only Adapt is offered, with the line "MIDI clock owns the loop tempo.", and
Load waits for SYNCED. This replaces Part 3's blanket refusal. Its drawing
(section 6, item 7) is a small design PR of its own. Closes SEG-225.

### Later, separate issue: Import into Track N from a track

The study reaches the flow from a track (`destination`), titled
"Import into <track>". Nothing on the Tracks page offers it and no screen
draws where. It is a new entry point on the performance surface, so it is
proposed as its own issue after Part 3, not part of this plan.

## 6. What needs drawing (Penpot page 18)

The four drawn screens stay. Missing, each with a `c/` note:

1. Use file tempo selected: Bars in the file, unconfirmed and confirmed, File
   tempo "From your bar count", and Preview file (Part 3).
2. The reason lines: tempo outside 30-300, existing tracks keep their timing,
   longer than the loop, over the Max loop length, set a tempo first (Part 3).
3. The progress state while the file decodes, and Audio loaded with Choose
   more audio and Tracks (the study's `importedBody`) (Part 3).
4. Use in loop on a Performances and a Sessions item (Part 3).
5. Adapt selected, and the out-of-range reason (Part 4).
6. The USB list with real files and an unreadable one, the copy progress,
   and the Imported audio folder (Part 5).
7. The MIDI clock variants: Adapt only, waiting for the clock (Part 6).

## 7. Risks

- **Setting the loop from an import is new engine code.** It touches the
  master clock outside `finalize_master` and the recall commit, through the
  Bounce install's `reclock_to`. Part 1's tests pin it, and its 1a/1b split
  is decided in advance.
- **Memory.** A take is decoded whole: 60 s of stereo at 48 kHz is 23 MB, the
  600 s ceiling 230 MB, plus the same again for an Adapt output. The
  decoder's floor check covers both. Hardware check: a 10-minute import at
  96 kHz while eight tracks play logs no xrun.
- **The decoder reads untrusted files in the app's process.** It was fuzzed
  for SEG-60, and import reads only files that passed its probe.
- **SEG-171 and SEG-60 Part 9 touch the same files** (`library_audio_tab.dart`,
  `storage_repository.dart`). Part 5 waits for SEG-171, and SEG-60 Part 9
  builds on Part 5's read hold.
- **SEG-64 wires Bounce in Dart.** Part 2's Undo routing for a Bounce entry
  is shared; whichever lands second reuses it.
- **SEG-66 must bind the clock state in Dart** before Part 6.

## 8. Success criteria

```success-criteria
GOAL: A player imports a WAV or MP3 from Internal or a USB drive into an empty loop track, using the file tempo, adapted to the loop tempo, or unchanged, and the take lands stopped, saves with the session, and undoes like a recorded take.

SUCCESS CRITERIA:
- A take installs on an empty track while another track plays, without moving its position; Undo empties the track and Redo restores it; a busy, too-long or misfit import changes nothing. | verify: bash packages/segno_engine/src/test/run_native_tests.sh && EXTRA_CFLAGS='-fsanitize=address -g' bash packages/segno_engine/src/test/run_native_tests.sh && EXTRA_CFLAGS='-DLE_CALLBACK_TELEMETRY=0' bash packages/segno_engine/src/test/run_native_tests.sh
- An import into an empty Multi, Sync or Band rig sets the loop length and tempo, and Clear All forgets that tempo. | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- importIntoTrack loads an Internal WAV in each mode and timing, and a session saved afterwards reopens with the take. | verify: (cd packages/looper_repository && /Users/Tomas/development/flutter-3.50/bin/flutter test)
- Adapt returns exactly the confirmed bars at the loop tempo with pitch unchanged, and refuses beyond ½× and 2×. | verify: (cd packages/segno_engine && /Users/Tomas/development/flutter-3.50/bin/flutter test)
- The import page offers only the choices the rig allows, shows each reason, and loads into the chosen track; Use in loop appears on Performances, Sessions, USB and Imported audio items. | verify: /Users/Tomas/development/flutter-3.50/bin/flutter test test/library
- A USB import copies the file into Internal under a read hold: eject is refused during the copy, a pulled drive leaves nothing behind. | verify: (cd packages/storage_repository && /Users/Tomas/development/flutter-3.50/bin/flutter test)
- The new FFI symbols are in the shipped library. | verify: manual 1. Run the appliance-profile workflow on the part's branch. 2. Its check_ffi_symbols.sh step passes.
- The import screens match the Penpot frames. | verify: manual 1. Delete test/screenshots/goldens/. 2. Run /Users/Tomas/development/flutter-3.50/bin/flutter test --tags screenshots --update-goldens test/screenshots. 3. Compare the library_track_import_* PNGs with page 18.
- On the console, a 10-minute import at 96 kHz while eight tracks play logs no xrun. | verify: manual 1. Load eight tracks. 2. Import a 10-minute 96 kHz WAV from USB with Adapt. 3. Read the xrun count on the stage.
- Static gates clean, as CI runs them (run `bloc lint .` from a copy outside `.claude/worktrees/`, where it finds no files). | verify: /Users/Tomas/development/flutter-3.50/bin/flutter analyze lib test packages/*/lib packages/*/test packages/*/hook && bloc lint . && /Users/Tomas/development/flutter-3.50/bin/dart run tool/check_no_widget_methods.dart

NON-GOALS:
- AIFF, CAF, FLAC and M4A.
- Trim, pitch shift or a start offset at import.
- Reading tempo metadata from files.
- Import into Track N from the Tracks page (its own issue).
- Importing over a track that holds audio.

VERIFICATION COMMAND: bash packages/segno_engine/src/test/run_native_tests.sh && EXTRA_CFLAGS='-fsanitize=address -g' bash packages/segno_engine/src/test/run_native_tests.sh && EXTRA_CFLAGS='-DLE_CALLBACK_TELEMETRY=0' bash packages/segno_engine/src/test/run_native_tests.sh && (cd packages/segno_engine && /Users/Tomas/development/flutter-3.50/bin/flutter test) && (cd packages/looper_repository && /Users/Tomas/development/flutter-3.50/bin/flutter test) && (cd packages/storage_repository && /Users/Tomas/development/flutter-3.50/bin/flutter test) && /Users/Tomas/development/flutter-3.50/bin/flutter test test/library && /Users/Tomas/development/flutter-3.50/bin/flutter analyze lib test packages/*/lib packages/*/test packages/*/hook && bloc lint . && /Users/Tomas/development/flutter-3.50/bin/dart run tool/check_no_widget_methods.dart
```

## 9. Technical review (2026-12-20)

Three independent reviews (simplicity, conventions, splitting) read the
first draft against the code. What changed:

- **The install reuses Bounce.** The draft added `le_engine_import_take`
  and a new history kind, `LE_HIST_IMPORT`. `le_bounce_install` already
  does the one-drain install, the reclock and the empty earlier state, so
  Part 1 gives it a buffer source and the import files a Bounce entry. Part 2
  routes Undo of a Bounce entry to `le_engine_bounce_recover`, which SEG-64
  needs too.
- **The native request is narrower.** Dart computes and checks the bars,
  tempo and span; the engine takes `loop_frames` and checks only what it
  owns. A mono file is copied to both lanes, so there is one layout.
- **Why Adapt is baked** is now stated (Q5): Follow tempo can be turned off,
  and a Multi span must fit when the take lands.
- **Placement and seams:** the cubit in `lib/library/cubit/`, the page in
  `lib/library/view/`; `probeImport` and `TrackImportFile` as the
  repository's own model; the stretch on `AudioDecoder.adapt` so it runs in
  the decode isolate; one decoder instance for both repositories;
  `BackingRepository` provided to the tree in Part 5.
- **Sequencing:** design PRs D1 and D2 placed before the parts that need
  them; Part 5 waits for SEG-171; split points decided in advance for Parts
  1, 3 and 5; Part 3 refuses an external tempo source so it fails safe
  before Part 6; `blocTest` coverage named per part; operation guards for a
  session Open during an import.
- **Verify commands** use the Flutter 3.50 SDK, CI's analyze paths, the
  telemetry-off native run, and the appliance workflow for the FFI symbol
  check.

Not applied: decoding a USB file straight from the drive instead of copying
it. That changes accepted behaviour §6.5, so it is left to the owner as Q7.

## 10. References

- Issue SEG-225; related SEG-56 (pitch/time), SEG-60 (backing), SEG-53 (USB
  storage), SEG-66 (MIDI clock), SEG-171 (the Audio tab's USB segment).
- `docs/plan/2026-10-06-feat-backing-player-plan.md` D1, D2, D2a, D7, D8,
  D11.
- `docs/plan/2026-10-06-feat-pitch-time-core-plan.md` §5 (import Adapt).
- `docs/handoff/segno-app/accepted-behavior.md` §6.4, §6.5, §2 item 7.
- segno-design `docs/design/audio-library-study.js` and the Penpot snapshot
  page `18 Audio library, backing & import` at `d6f1a4f`.
