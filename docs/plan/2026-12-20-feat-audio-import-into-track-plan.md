# Import an audio file into a loop track

<!-- cspell:ignore Signalsmith retimed retimes reclock reclocks -->

Date: 2026-12-20, updated 2026-12-22 for the redesign (SEG-227). Tracking:
SEG-225 (`needs-plan-approval`). Base: `master` at `17a119556`. Engine
`file:line` references are from `01fd3bdd5` and may have moved a few lines;
the functions are the same. App references are on `17a119556`.

Status: written for the owner's approval. Nothing is built. Section 3 lists
the decisions the owner approves; the parts in section 5 follow only after
that approval.

## 1. What the player gets

In Library › Audio (the stage menu's **Sessions** tile, then the **Audio**
title), a player selects a file and taps **Use in loop** in its foot. A sheet
opens over the Library: choose an empty track and a timing, then **Load into
BOOM** (the track's name). The sheet closes and the file's foot shows the
load, then that it is done, as it does for a copy to USB. The track then holds
the file as an ordinary take, stopped, and the other tracks keep playing. The
three timing choices are the accepted ones (accepted behaviour §6.5,
`docs/handoff/segno-app/accepted-behavior.md`):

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
- **USB.** `StorageRepository.acquire` with `WritePurpose.update` already
  holds a drive for reading: eject is refused and shutdown waits
  (`copyUpdatePackage`, `storage_repository.dart:1076`).
  `beginYieldingRead` (`:383`) is a read that gives way to eject, used to
  scan for presets. `listUpdatePackages` (`:1031`) is the precedent for
  listing files on a drive. The `withReadHold` of the SEG-60 plan's D8 is
  not built.
- **Library › Audio** (`lib/library/view/library_audio_tab.dart`, SEG-244,
  #2166) is the redesign's list with one file beside it. Two chips,
  **Performances** and **Session exports** (`LibraryAudioChips`), choose the
  list. The file's side has its name, facts, Listen, waveform and a foot
  (`LibraryAudioFoot`): **Copy to USB**, then **Make DAW project** and
  **Delete…** for a recording or **Copy stems** for a session export. A
  running copy and its end show in that foot (`LibraryCopyProgress`,
  `LibraryCopyDone`), and a failure on the line above it
  (`LibraryAudioLine`). There is no Use in loop and no Use as backing.
- **The Internal / USB drive segment is gone** (#2166). That was the first
  half of SEG-171. Two texts still promise what the app cannot do: Setup ›
  Storage with no drive says "Plug one in to bring audio in or to copy
  sessions, takes and sounds out." (`setupStorageNoDriveBody`), and the
  backing panel says "Add files from Library › Audio."
  (`stageBackingAddHint`). Part 5 makes the first one true. The second needs
  Use as backing, which is SEG-60's.
- **Sheets.** `LibrarySheetRoute` opens a sheet over the Library below its
  header; `LibraryAudioSheet` is its 1100-wide frame, and
  `LibraryCopyOption` its choice rows. New session
  (`lib/library/view/new_loop_sheet.dart`) is the precedent for a sheet with
  its own cubit and one constant size.
- **Notices (SEG-230).** A passing message takes the top band's centre; one
  a track caused shows on that track's column, or in the band after the
  track's name when the column is not on screen. `BackupNotices`
  (`lib/app/backup_notices.dart`) turns `StorageRepository.exports` into a
  band message that outlives the Library, and the Library's own band leaves
  it out so it is not said twice.
- **MIDI clock.** The engine has `le_clock_state` (INTERNAL, WAITING,
  SYNCED, LOST; `segno_engine_api.h:203-214`). Dart sees only
  `TempoSource.external`, which already locks the tempo controls
  (`lib/looper/model/tempo_lock.dart:10`), and not the clock's state.
  SEG-66 is in build.
- **Sessions** save each lane image as `track{i}_lane{l}_L{ordinal}.wav`
  (`session_repository.dart:2438-2442`), schema 23 (`session.dart:1137`).

### Design

**The redesign canvas draws the import since 2026-12-22.** The boards
were added for this plan, on the owner's yes, to the Library and Stage
notices pages of the canvas ("Segno redesign designs"). Section 6 lists them.
Before that no redesign board had it, and SEG-246 does not mention it.

The live Penpot file has no redesign pages yet. Its page `01 CURRENT UX
/ 18 Audio library, backing & import` still has the four older import
boards: `12 / Track import / Choose destination`, `13 / Ready to load`,
`14 / No empty tracks` and `15 / USB source`. They are full pages in the
old look (the Sessions, Audio and Stage tabs, the Internal / USB drive
segment), which the app no longer has.

The four old boards and the study `docs/design/audio-library-study.js`
(`importPlan` `:105-121`, `timingBody` `:128-131`, `trackImportBody`
`:132-135`, the commit `:192-209`) still settle **what** the flow asks and
its wording. The new boards settle how it looks.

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

- **The source.** An Internal file (a performance or a session export) is
  decoded where it is. A performance saved as several files is over the Max
  loop length, and is refused with that reason. A USB file is first copied into Internal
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

### Q6 The import is a sheet over the Library

The old boards drew a full page. The redesign keeps sheets for questions and
tasks and puts messages in the top band or beside the setting. An import is a
task, so the recommendation is:

| Moment | Where it shows | Follows |
|---|---|---|
| Start | **Use in loop** in the selected file's foot | `LibAudio` |
| Track, timing and bars | One sheet over the Library, one size whatever is chosen | `LibAudioCopy`, `LibNewSong` |
| A choice that is not available, no empty track | A line beside that choice, in the sheet | the redesign's rule |
| Loading, with Cancel | The file's foot; the list stays usable | `LibAudioCopying` |
| Loaded, with Done | The file's foot: "On BOOM, stopped" | `LibAudioCopied` |
| Load failed | The line above the foot | `LibraryAudioLine` |
| Loaded or failed after the player left the Library | The track's column, or the band after the track's name | Stage notices: a track's message |

There is no "Audio loaded" page and no pop-up for the outcome. The boards
are drawn (section 6). Nothing is built before the owner agrees them. The
sheet fits in one step at one size: 1560 wide, the tracks on the left, the
timing on the right, and the bar count below both.

### Q7 A USB file is copied to Internal first, as accepted

Accepted behaviour §6.5 and frame `15 / Track import / USB source`
("Copies from USB into Internal.") say a USB import makes a managed internal
copy. The plan keeps that: the copy goes into the backing player's
content-addressed store (`BackingAssetStore.import`), under a read hold so
eject waits for it, and later imports of the same bytes reuse it. The
copies are listed under a new chip, **Imported**.

The Audio section has no Internal / USB drive choice any more, so the drive's
files need a place. Recommended: a chip with the drive's name (**SEGNO
USB**), shown only while a drive can be read, as the My sounds card on
Backups does. A chip keeps one row of lists; bringing the old segment back
would add a second control.

The review raised a smaller alternative: decode straight from the drive.
The decode reads the whole file, so the drive can come out once it ends, and
Part 5 would shrink to the drive's chip. The player then cannot use the
file again without the drive. This changes accepted design, so it is the
owner's call; the recommendation is the accepted copy.

## 4. Architecture

Layer rules from `.claude/rules/layered-dependencies.md`. Nothing below
copies a listed skip.

```
lib/library/view/track_import_sheet.dart  TrackImportSheet, opened by Use in loop
lib/library/cubit/track_import_cubit.dart TrackImportCubit, TrackImportState
lib/app/track_import_notices.dart         TrackImportNotices, the outcome on the track's column
        │ reads
        ├── LooperRepository      probeImport, checkImport, importIntoTrack, imports, rig facts
        ├── BackingRepository     store.import and the Imported list (Part 5 only)
        └── StorageRepository     withReadHold, listAudioFiles (Part 5 only)
                │
segno_engine (data client)        le_engine_bounce with a buffer source, AudioDecoder.probe/decode/adapt
```

- **`TrackImportCubit`** lives in `lib/library/cubit/`, next to
  `library_audio_cubit.dart`. `LibraryPage` creates it in its
  `BlocProvider(create:)` list beside `LibraryAudioCubit`, because the foot
  shows the load after the sheet has closed; the sheet gets it with
  `BlocProvider.value`. It composes the repositories, as cubits may, and
  does not import a client package, Flutter or another cubit. It decides
  "No empty tracks"; the **Use in loop** button only opens the sheet, so no
  view reads a repository outside `BlocProvider(create:)`.
- **Leaving the Library.** A footswitch press returns to the stage from
  anywhere in the Library. With the sheet open, it closes the sheet and
  nothing is loaded. After Load, the load goes on: `importIntoTrack` belongs
  to `LooperRepository`, which reports it on an `imports` stream, the shape
  of `StorageRepository.exports`. `TrackImportNotices` in `lib/app/` listens
  and raises a success or warning notice on the destination's column. The
  Library's band leaves that notice out, as it does for a backup.
- **`BackingRepository` is not provided to the widget tree today** (`App`
  only passes it on, `lib/app/view/app.dart:265`, `:846`). Part 5
  adds `RepositoryProvider.value` for it in `App`.
- **`LooperRepository` gets the decoder through its constructor**, the shape
  `BackingRepository` already has. `lib/app/run_segno.dart` builds one
  `NativeAudioDecoder` (at `:170`, moved above the `LooperRepository`
  construction at `:147`) and passes the same instance to both. The decoded
  buffer never leaves the repository.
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
  `storage.withReadHold(drive, purpose, () => backing.store.import(path))`,
  and passes it to `importIntoTrack` as the step that gives the path. The
  copy is then part of the import: it reports on `imports`, and its failure
  reaches the track's column if the player has left the Library. No
  repository imports another.
- **Sessions and other operations.** The import registers with the existing
  `operation_guards` registry, so a session Open, a New session or a Bounce
  waits for it or is refused, and an import is refused while one of those
  runs. The refusal uses the existing `operationBusy` words. A session's
  export is not touched by an import.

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
that changes the UI follows its design step: the boards drawn on the redesign
canvas and agreed by the owner, then carried into Penpot with a segno-design
snapshot PR, linked both ways. New animations go to the owner for approval.

```
Part 1 native ── Part 2 repository ── D1 design ── Part 3 sheet ── Part 4 Adapt
                                                       └─ D2 design ── Part 5 USB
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

### D1. Design: the import sheet and the foot (before Part 3)

Drawn: section 6, items 1-7, Adapt included, so Part 4 needs no design step of
its own. Left: the owner agrees them, then they go into Penpot.

### Part 3. The import sheet for Internal files (about 650 lines)

`TrackImportCubit` and `TrackImportSheet` in `LibrarySheetRoute`: the
destination tracks by name, the timing choices, Bars in the file, Listen (the
Audio section's own audition) and **Load into {track}**. The sheet keeps one
size for every choice and every language. **Use in loop** in
`LibraryAudioFoot` for a performance and a session export. The foot's loading
state with Cancel, and its done state with Done, from the same parts the copy
uses. `LooperRepository.imports` and `TrackImportNotices`.

Adapt shows disabled with its reason until Part 4. Any tempo source other
than the rig's own (`TempoSource.external`) refuses the import with "Wait for
a stable MIDI clock before importing.", beside the timing choices, tested
with a fake, so the console fails safe before Part 6.

Tests: `test/library/cubit/track_import_cubit_test.dart` (`blocTest` with
mocktail repositories: a decode refusal, a track filled between the check and
Load, a session Open during an import, the Library closed during a load);
widget tests for the sheet's constant size, the foot's states and a
footswitch press with the sheet open; a test that the outcome shows on the
track's column and not twice; a new
`test/screenshots/library_track_import_screenshots_test.dart` against the D1
boards; ARB strings in every locale.

If it passes the ceiling, Bars in the file and Use file tempo move to a 3b,
and 3a ships Leave unchanged only.

### Part 4. Adapt to loop tempo (about 400 lines)

`le_backing_buffer_adapt`, `AudioDecoder.adapt` and its fake,
`importIntoTrack`'s adapt path, the ½×-2× check, and the choice enabled in
the sheet. Native test: a 2-bar file at 84 BPM adapted to 120 BPM has exactly
the frames of 2 bars at 120, pitch unchanged by a spectral check (the SEG-56
Part 5 criterion).

### D2. Design: the drive's list and Imported (before Part 5)

Drawn: section 6, items 8-10. Left: as D1.

### Part 5. USB sources and Imported (about 600 lines)

It no longer waits for SEG-171: #2166 already removed the USB segment.

- **Holding the drive.** `StorageRepository.withReadHold`, as the SEG-60
  plan's D8 names it, is a thin wrapper over `acquire` with a new read-only
  purpose beside `update`: eject is refused naming the copy, and a pulled
  drive ends the copy and leaves nothing. SEG-60 Part 9 then reuses it.
- **Listing the drive.** `StorageRepository.listAudioFiles`, modelled on
  `listUpdatePackages`, under a `beginYieldingRead` with a new
  `ReadPurpose`, so looking at the list never stops an eject.
- **The Audio section.** Two more chips after Session exports: **Imported**
  (the store's copies, `BackingAssetStore.list`) and the drive's name, shown
  while a drive can be read. The drive's WAV and MP3 files are listed, and
  the unreadable ones with their reason. If the drive goes while its chip is
  chosen, the list returns to Performances.
- **Loading from the drive.** The same sheet, with the line "Copies from USB
  into Internal."; the foot shows the copy, then the load. The copy goes
  through `backing.store.import` under the hold.
- `RepositoryProvider.value` for `BackingRepository`.

Tests: `blocTest` for eject refused and a drive pulled mid-copy,
`storage_repository` tests for the hold, a widget test that the chip comes
and goes with the drive.

If it passes the ceiling, Imported moves to a 5b.

### Part 6. Under an external MIDI clock (about 250 lines, after SEG-66)

Waits for SEG-66 to expose the clock state (WAITING, SYNCED, LOST) in Dart.
Only Adapt is offered, with the line "MIDI clock owns the loop tempo.", and
Load waits for SYNCED. This replaces Part 3's blanket refusal. Its
boards are drawn (section 6, item 11). Closes SEG-225.

### Later, separate issue: Import into Track N from a track

The study reaches the flow from a track (`destination`), titled "Import into
<track>". In the redesign an empty track's column shows only "Empty"
(`TrackEmptyHint`), and no board offers an import there. It is a new entry
point on the stage, so it is proposed as its own issue after Part 3, not part
of this plan.

## 6. The boards

Drawn on 2026-12-22 on the redesign canvas ("Segno redesign designs"), in the
look of `LibAudio`, `LibAudioCopy`, `NoticePassing` and `NoticeTrim`. The
generator is `gen_import.py`, beside the canvas's other generators. The owner
has not agreed them yet. After that they go into Penpot as `Redesign /
Library`, each with a `c/` note, and Penpot boards 12-15 on page 18 move to a
superseded page.

**D1, before Part 3**

| # | What | Boards |
|---|---|---|
| 1 | **Use in loop** in the foot of a performance and of a session export | `LibUse`, `LibUseExport` |
| 2 | The sheet with no track chosen, and with one | `LibImport`, `LibImportTrack` |
| 3 | Use file tempo: the bars not confirmed, and confirmed | `LibImportBars`, `LibImportBarsSet` |
| 4 | Adapt, and too far from the loop tempo | `LibImportAdapt`, `LibImportFar` |
| 5 | The other reasons: no empty track, a tempo outside 30-300, longer than the loop, over the maximum loop length | `LibImportFull`, `LibImportRange`, `LibImportLong`, `LibImportMax` |
| 6 | The foot: loading, loaded, failed | `LibUseLoading`, `LibUseLoaded`, `LibUseFailed` |
| 7 | The stage: on the track's column, and in the band for a track in the other bank | `NoticeLoaded`, `NoticeLoadFailed`, `NoticeLoadedBand`, `NoticeLoadFailedBand` |

"The other tracks keep their timing" is on `LibImport`, and "Set a tempo
first" is on `LibImportBars`.

**D2, before Part 5**

| # | What | Boards |
|---|---|---|
| 8 | The drive's list, with files that cannot be used and why | `LibUsb` |
| 9 | Imported, and a drive with no audio | `LibImported`, `LibUsbEmpty` |
| 10 | The sheet for a USB file, the copy, then the load | `LibImportUsb`, `LibUsbCopying`, `LibUsbLoading` |

**Before Part 6**

| # | What | Boards |
|---|---|---|
| 11 | Under a MIDI clock: Adapt only, and waiting for the clock | `LibImportClock`, `LibImportClockWait` |

Choices the boards make that no earlier board settled, for the owner to
agree with them:

- A performance's foot has two rows, because its buttons and **Use in loop**
  do not fit in one. Copy to USB stays the main button. For a USB or
  Imported file, Use in loop is the main button.
- The bar count keeps its place, dimmed, while Leave unchanged is chosen, so
  the sheet never changes size.
- A choice that is not available keeps its row, dimmed, with its reason in
  it. A chosen one that is refused stays chosen, and Load is off.
- **Imported** shows once it holds a file or a drive is in. It has no Delete:
  a session may use the same file as a backing track, so removing files from
  the store is SEG-60's to settle.

Not drawn: motion. The sheet, the foot's changes and the chips use the
redesign's existing animations.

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
- **Long translations in the sheet.** The boards are in English. A reason has
  room for two lines in its row, and Part 3's size test runs in Spanish too.
- **SEG-60 Part 9 touches the same files** (`library_audio_tab.dart`,
  `storage_repository.dart`). It builds on Part 5's read hold.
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
- The import sheet offers only the choices the rig allows, shows each reason beside its choice, keeps one size, and loads into the chosen track; the foot shows the load and its end; Use in loop appears on Performances, Session exports, Imported and drive files. | verify: /Users/Tomas/development/flutter-3.50/bin/flutter test test/library
- A USB import copies the file into Internal under a read hold: eject is refused during the copy, a pulled drive leaves nothing behind. | verify: (cd packages/storage_repository && /Users/Tomas/development/flutter-3.50/bin/flutter test)
- A load that ends after the player left the Library says so on the track's column, once. | verify: /Users/Tomas/development/flutter-3.50/bin/flutter test test/app test/library
- The new FFI symbols are in the shipped library. | verify: manual 1. Run the appliance-profile workflow on the part's branch. 2. Its check_ffi_symbols.sh step passes.
- The import sheet, the foot and the lists match the agreed redesign boards. | verify: manual 1. Delete test/screenshots/goldens/. 2. Run /Users/Tomas/development/flutter-3.50/bin/flutter test --tags screenshots --update-goldens test/screenshots. 3. Compare the library_track_import_* PNGs with the D1 and D2 boards.
- On the console, a 10-minute import at 96 kHz while eight tracks play logs no xrun. | verify: manual 1. Load eight tracks. 2. Import a 10-minute 96 kHz WAV from USB with Adapt. 3. Read the xrun count on the stage.
- Static gates clean, as CI runs them (run `bloc lint .` from a copy outside `.claude/worktrees/`, where it finds no files). | verify: /Users/Tomas/development/flutter-3.50/bin/flutter analyze lib test packages/*/lib packages/*/test packages/*/hook && bloc lint . && /Users/Tomas/development/flutter-3.50/bin/dart run tool/check_no_widget_methods.dart

NON-GOALS:
- AIFF, CAF, FLAC and M4A.
- Trim, pitch shift or a start offset at import.
- Reading tempo metadata from files.
- Import into Track N from the stage (its own issue).
- Use as backing in Library › Audio (SEG-60).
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

The review predates the redesign. Where it names the import page, SEG-171 or
the USB segment, sections 2 to 6 now replace it.

**Redesign update (2026-12-22).** The import page became a sheet over the
Library with its progress and end in the file's foot; the outcome after
leaving the Library goes to the track's column; the USB segment became a chip
with the drive's name; the read hold reuses the lease update packages take;
Part 5 no longer waits for SEG-171. The native parts, the timing rules and
the other decisions are unchanged. The same day the boards were drawn on the
redesign canvas (section 6), and Q6 stopped asking for a drawing.

Not applied: decoding a USB file straight from the drive instead of copying
it. That changes accepted behaviour §6.5, so it is left to the owner as Q7.

## 10. References

- Issue SEG-225; related SEG-56 (pitch/time), SEG-60 (backing), SEG-53 (USB
  storage), SEG-66 (MIDI clock), SEG-171 (the Audio tab's USB segment, removed by
  #2166), SEG-227 (the redesign), SEG-230 (notices), SEG-235 and SEG-244 (the
  Library), SEG-246 (what the edit panel left out).
- `docs/plan/2026-10-06-feat-backing-player-plan.md` D1, D2, D2a, D7, D8,
  D11.
- `docs/plan/2026-10-06-feat-pitch-time-core-plan.md` §5 (import Adapt).
- `docs/handoff/segno-app/accepted-behavior.md` §6.4, §6.5, §2 item 7.
- `docs/plan/2026-12-20-feat-redesign-plan.md`; the redesign canvas boards
  `LibAudio`, `LibAudioCopy`, `LibAudioCopying`, `LibAudioCopied`,
  `LibNewSong` and `NoticeRules`.
- segno-design `docs/design/audio-library-study.js` and the live Penpot page
  `18 Audio library, backing & import`, boards 12 to 15 (old look).
