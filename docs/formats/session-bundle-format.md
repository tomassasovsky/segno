# Session bundle format (`.segno`)

<!-- cspell:ignore retime retimed retimes -->

A saved session is a directory (a `.segno` **bundle**) holding a JSON manifest,
one WAV per audio layer, and a flattened mixdown. This document describes the
current **v34** schema. Decode accepts the current schema only (see
[Versioning](#versioning)).

Related: the performance-capture path stores retiring layers with its own
numbered files + sidecar (see [performance-manifest-format](performance-manifest-format.md)
and [performance-event-log-format](performance-event-log-format.md)); the session
bundle reuses the *shape* (numbered per-lane layer WAVs) but is written
synchronously on the control thread, not streamed from a live capture.

## Layout

```
sessions/
  <id>/                   # an Unfiled bundle; the directory name is the session's identity
    session.json          # the manifest (source of truth)
    mixdown.wav           # flattened preview: every unmuted lane's live buffer summed
    audio/                # every recording, named by the SHA-256 of its samples
      <hex>.wav           # a layer: mono 32-bit-float WAV
      <hex>_stereo.wav    # v19: a layer's heard image, stereo 32-bit float
      <hex>_44100.wav     # v34: a layer recorded at another rate than the session's
      ...
  setlists.json           # the setlists, and the set being played
  <folder>/               # a directory with no manifest: one level of folders
    <id>/                 # a filed bundle, same shape
```

The **manifest is the only source of truth** inside a bundle. WAV files are
opaque. A save names each one by its content, so a file never changes under
its name and equal recordings are stored once. A bundle saved before that
(SEG-58) has them beside the manifest, named by place
(`track{channel}_lane{lane}_L{ordinal}.wav`, `..._heard.wav` for a heard
image); it opens the same, and its next save links them into `audio/`. A file the
manifest does not reference is ignored on load and left out of the next save.

**Identity and name.** A bundle's directory name is its id for its whole life
(`s-YYYYMMDD-HHMMSS` for bundles the Library creates; older bundles keep the
slug they were saved under). The display name is the manifest's optional
`name`; absent, the catalog shows the id. Rename rewrites `name` and nothing
else, through `session.json.tmp` renamed over `session.json`, so the manifest
is never half-written. Display names collide case-sensitively, as directory
names always did on the appliance. A new id is reserved by creating its
directory, and is skipped while any directory at the root or one level down
has that name. The schema version did not change for `name`: a bundle
without it reads exactly as before, and a bundle with it reads on older
builds, which ignore unknown keys.

**Folders.** A directory under `sessions/` with no manifest is a folder, one
level deep; bundles directly under the root are "Unfiled". Moving a bundle is
a directory rename. A manifest-less directory that holds `audio/`, layer WAVs
or a `mixdown.wav` is an interrupted save, not a folder: the catalog lists it
nowhere and leaves it alone, and a folder holding one cannot be deleted.

**Setlists.** `setlists.json` sits beside the bundles and is not part of any
of them: `{"version": 1, "setlists": [{"id", "name", "songs": [{"session",
"savedLoops"}]}], "playing": {"setlist", "song"}}`. `session` is a bundle's
id. `savedLoops` opens the song with the loops it holds; otherwise it opens
with every track empty. `playing` is there while a set is played. A song whose
bundle is gone is left out as the file is read.

**Saving.** A new session is written in its own directory: an empty
`mixdown.wav` first, then the audio, then the manifest, every file and
directory flushed (`fsync`). Until the manifest is there it is an interrupted
save (above). A save never edits a bundle in place. It writes the whole new
bundle the same way beside it as `<id>.<mark>.next`, where the mark is the
start of the SHA-256 of the manifest it replaces, then renames the old one to `<id>.old`, the new one to `<id>`, and
deletes `<id>.old`. A failure before the renames leaves the previous save
untouched. A recording the previous save already holds, checked by its size,
header and digest, is hard-linked and not written again; a damaged one is
written afresh. A save whose new audio does not fit is refused before any is
written.

**After a power cut.** The catalog lists none of the suffixes, and its next
read ends what was interrupted:

- A finished stage is put in place, whichever side of the renames the cut fell
  on, while the save it replaces still matches its mark. Otherwise an earlier
  build ran in between, and the stage becomes a session of its own.
- An unfinished one never replaces anything. While it holds a recording the
  session does not, compared by content, it is kept as an interrupted save (above), under the
  session's id if that is free and a new one otherwise. Nothing in the app
  shows it yet. With nothing of its own it is deleted.
- `<id>.old` is put back when `<id>` is missing, and deleted beside a whole
  `<id>`.
- `<id>.deleting.saving`, the name a session takes while it is deleted, and
  `<id>.copying.saving`, an unfinished Duplicate or restore, are deleted.

**After a rollback.** A build from before SEG-58 opens, saves, copies and backs
up these bundles: it follows the manifest's paths, and its save names the audio
by place again. It draws no waveform for audio in `audio/`. It deletes every
directory named `*.saving`, so only what may be deleted is named that way. It
hides an unfinished save, and lists a finished stage as a second session of the
same name until this build puts it in place or gives it its own id.

The stage is registered before it is created, so a catalog read during a
save never takes it for a leftover. A failed second rename puts `<id>.old`
back at once. The parent directory is flushed (`fsync`) after the renames,
so a save is durable when it reports success. The swap relies on a
journaling filesystem that commits renames in order (ext4, the appliance's
`/data`): keep the sessions root off FAT, where a cut between the two
directory entries of a rename can leave `<id>` and `<id>.old` sharing their
files.

**Identity of recorded audio (SEG-58).** Each entry of a lane's `layers`
says what its file must hold:

| Key | Value |
|---|---|
| `file` | the layer's WAV |
| `audioId` | `sha256:` and the SHA-256 of the WAV's `data` bytes, lower-case hex |
| `frames` | frames in the image |
| `sampleRate` | the rate it was recorded at |
| `channels` | `1` |
| `encoding` | `f32`, little-endian IEEE float32 |
| `heard` | v19: the heard image's WAV, when it has one |
| `heardAudio` | the same five identity keys for `heard`, with `channels` `2` |
| `lengthFrames` | v34: how long the layer is at the session's rate, when it was recorded at another one (`sampleRate`, `frames`) |

A file holds the recording only when all of them match; its name says
nothing. A layer without a whole, well-formed identity is **unverified**: it
was saved before identities were. It opens as it always did, and the next
save writes its identity. Nothing guesses one. The schema version did not
change for these keys, as it did not for `name`: a bundle without them reads
as before, and an older build ignores them.

**Missing or damaged audio.** An open checks every file with an identity,
those only Undo, Redo or a heard image play included, before it reads any into
the rig. One that is missing or does not match refuses the open and names every
place that plays it; so does an unverified file that is missing. Nothing is
opened in part, so no save can drop the reference. A repair searches the
bundles on Internal and the backups on the connected drives for files that
match the identity, whatever their name, and puts them under the names the
manifest already holds: the manifest is not written. Each copy is written to
`audio/.<n>.part`, flushed and checked before the first is renamed. A damaged
file is moved to `<name>.damaged` in the bundle's own directory. Later saves
carry it over as a hard link; Duplicate and backups leave it out, as it may not
even be readable.

**Opening without lost audio.** When the search ends and a recording has no
copy, the session can be copied to a new one that holds only what can be played
(`copyWithoutAudio`). The original is only read. The new bundle is staged as a
Duplicate is, takes the first free `<name> (n)`, and holds its own copy of every
file its manifest names, those found elsewhere included, but no mixdown until
its first save. Per track:

- A lost heard image is left out: the clean take plays through the effects.
- When the live image is lost, the newest one below it that Undo reaches over
  overdubs alone plays instead. A length edit or a Peel is never crossed. Every
  lane goes back together, to where the most lanes have their image.
- Undo and Redo keep the unbroken run of images around the one that plays.
  Redo is dropped when that is not the saved live image.
- A lane with no image there holds silence as long as the lanes beside it, so
  its mix and routing stay and the lanes still load together.
- A track with no image to play is left out of `tracks` and is empty. Its
  level, pan, effects, lane count, inputs and outputs stay, and the crown moves
  on if it had it. The level and pan of its single lanes go with the take, as
  they do for any empty track.

With no track left there is no such copy.

**Mixdown.** `mixdown.wav` is written when the saved mix has any audible
content and deleted when it has none (every track empty or muted), so a
re-save of an emptied rig never leaves audio the session no longer holds. A
lane playing its heard image (#1713) is summed as that image, its two sides
averaged; any other lane as its clean live layer. It spans the lanes' common
period, the LCM of their lengths, so every loop closes in it. Lanes on
independent clocks (Free and Song) can have an LCM of hours, so when the LCM
is longer than any loop can be (600 s at the session's rate) the mixdown
spans the longest lane and the shorter ones repeat within it (SEG-107).

## Layers, ordinals, and undo/redo

A track's undo history is not a set of deltas — each overdub pass snapshots the
**whole loop** before it writes, so a lane's complete state is an ordered list of
full-length buffers. A save persists every one:

```
ordinal:   0 .. undoCount-1     undoCount        undoCount+1 ..
buffer:    undo snapshots       live (playing)   redo snapshots (newest last)
```

- Since schema 12 (#1164) each lane also stores `history`: the track's
  `undoCount + redoCount` entries in the same order (undo oldest first, then
  redo newest-adjacent first), each `{ "kind": …, "skipped": n }`. Kinds are
  `layer` (an overdub pass), `peel` and `clear` (a Clear restore point, redo
  side only; Redo re-clears). `skipped` is nonzero only on a `peel` entry.
  `processed`, the loop-close restoration's kind, went with the restoration
  (#697); no app build ever wrote one, and decode refuses it as an unknown
  kind.
- A `peel` entry on the undo side holds the image the Peel removed; on the redo
  side it is a **marker without an image**. So
  `layers.length == undoCount + 1 + (redo entries that are not peel)`, and
  `liveIndex == undoCount`.
- The ordering is the linear timeline oldest→newest, matching the engine's
  `le_engine_export_history` / `le_engine_export_layer` walk
  (`undo_stack[0..) → a_live → redo stack`, newest-adjacent first, markers
  skipped). On load, `le_engine_import_begin` and `le_engine_import_write` take
  each image from its file in blocks, and `le_engine_finalize_history` rebuilds
  the pool and both stacks with their kinds, so Undo, Redo and Peel behave
  exactly as they did before the save.
- Decode is strict and mirrors `le_engine_finalize_history`
  (`TrackHistory.malformation`). The read fails with `SessionCorruptLayers`
  before any audio is decoded when:
  - `redoCount` disagrees with the entries and `undoCount`, or `undoCount` lies
    outside them;
  - lanes of one track carry different histories;
  - a `clear` is anywhere but the last (deepest redo) entry;
  - `skipped` is negative, 256 or more, or set on a kind other than `peel`;
  - an undo-side `peel` skipped more `peel` entries than sit directly beneath
    it, unless that run reaches the bottom of the stack (pool eviction removes
    the oldest entries, and Undo clamps its re-insertion there);
  - a redo-side `peel` marker would find no `layer` to peel when Redo reaches
    it (the check walks the redo side as Redo would);
  - the layer count does not match the history, or exceeds 256.
- The history is **track-wide** (the stacks are shared across lanes in
  lockstep), so every lane of a track carries the same layer count.
- Capacity: a track cannot exceed `LE_POOL_SLOTS` (256) images; the engine
  rejects an over-cap import.

## The FX stages

The manifest persists every stage of the FX signal path (#351, slices 3e and
3f), in signal order:

| Stage | Manifest field | Keyed by | Notes |
|---|---|---|---|
| **Input** | `monitors[].encoded` | hardware input | The live-monitor chain, pre-record. Rides the monitor record that also carries its routing/mix. |
| **Loop** | `laneChains[]` | `(channel, lane)` | A lane's record-route chain. |
| **Track** | `trackChains[]` | track channel | The per-track stereo-bus insert, downstream of that track's lanes. |
| **All tracks** | `allTracksChain` | — | The recorded-mix chain after every track's own chain (v8). A bare string; `""` when the session defines none. |
| **Output** | `outputChains[]` | output destination (`bus`) | One chain per destination after its own sum (v9, replacing v5's single `masterChain`). |

The Input and Loop fields keep the key names v2 gave them (`monitors`,
`laneChains`); renaming them to match the stage vocabulary would be churn with
no compatibility payoff.

Every chain, at every stage, is stored as **one opaque encoded string**, so
this data package never depends on the effect model. It is the same string
settings persist, which is what makes a chain round-trip byte-for-byte between
the two.

## Chain envelope

The string's content is the looper domain's chain **envelope** (`encodeFxChain`
in `looper_repository`, decoded by `decodeFxChain`). Only the app-side mapper
(`lib/session/session_mapping.dart`) and `looper_repository` ever look inside
it; `session_repository` treats it as an opaque blob.

```jsonc
{
  "chainEnabled": true,          // the whole chain engaged? (R15)
  "meta": { "inheritedFrom": [0, 1] },   // Loop stage only; omitted when never inherited
  "entries": [
    { "type": 3, "params": [0.35, 0.35, 0.35, 0.0], "slotId": "3f2a91c7-4" },
    { "type": 3, "params": [0.5, 0.2, 0.1, 0.0], "enabled": false, "slotId": "3f2a91c7-5" }
  ]
}
```

- `chainEnabled` — the per-chain bypass. A disabled chain renders dry while
  every per-entry flag stays intact.
- `meta.inheritedFrom` — the hardware inputs whose monitor chains were
  snapshot-copied onto this lane at record time, in input order (A8). Present
  on Loop-stage chains only; omitted entirely when a chain was never inherited.
- `entries[]` — the engine's own entries array, embedded verbatim, so the entry
  wire format has exactly one definition. Per entry:
  - `enabled` — written **only when `false`** (absent = audible).
  - `slotId` — the entry's stable per-slot identity (A9), minted once by the
    repository's chain write boundary and never reused within a session. Pedal
    bindings and expression mappings address slots by this id.

Both omissions matter for migration: a pre-FX-v3 chain string is a **bare
entries array** (no envelope object at all), and `decodeFxChain` accepts it as
`chainEnabled: true`, no meta, every entry `enabled: true`, every `slotId`
null — "migration defaults every level to enabled" (R15).

Note what is *not* here: there are no per-flag manifest fields, and no per-flag
settings keys either. Every enable bit and every slot id lives inside the one
string per chain.

## Manifest schema (v34)

```jsonc
{
  "version": 26,
  "sampleRate": 48000,
  "channels": 1,
  "baseLengthFrames": 96000,
  "tracks": [
    {
      "channel": 0,
      "multiple": 1,
      "lengthFrames": 96000,
      "fadeAmount": 1.0,            // v11: the stationary Fade level, 0..1
      "reversed": false,            // v13: plays reversed (#1162)
      "spanFrames": 0,              // v16: see "Recorded tempo" below
      "anchorLap": 0,               // v17: see "The lap a take was played on"
      "lanes": [
        {
          "lane": 0,
          "volume": 0.8,
          "muted": false,
          "outputMask": 3,
          "inputChannel": 0,
          "recordedInput": 0,       // v18: see "The input a take came from"
          "layers": [
            { "file": "audio/3f1a….wav" },
            { "file": "audio/92c0….wav" },
            // v19: see "What a take was heard as"
            { "file": "audio/b7e4….wav", "heard": "audio/05dd…_stereo.wav" }
          ],
          // "pan" and "balance" are written only off their defaults (0, 1).
          "history": [                // v12: one entry per undo/redo step
            { "kind": "layer", "skipped": 0 },
            { "kind": "layer", "skipped": 0 }
            // v14: a length edit also stores "start", its playhead map
          ],
          "undoCount": 1,
          "redoCount": 1
        }
      ],
      "transposeSemitones": 0       // v26: see "Speed and Transpose"
    }
  ],

  // --- FX: each chain an opaque envelope string ---
  "laneChains": [                   // Loop stage
    { "channel": 0, "lane": 0, "encoded": "{…}" }
  ],
  "monitors": [                     // Input stage (+ routing/mix)
    { "input": 0, "mode": "auto", "outputMask": 3, "volume": 1.0, "muted": false, "encoded": "{…}" }
  ],
  "trackChains": [                  // Track stage
    { "channel": 0, "encoded": "{…}" }
  ],
  "outputChains": [                 // v9: one chain per output destination
    { "bus": 0, "encoded": "{…}" }
  ],
  "allTracksChain": "{…}",          // v8: the recorded-mix chain; "" = none

  // --- tempo grid, timing, click, count-in ---
  "tempoBpm": 0.0,
  "tempoSource": "none",
  "tsNum": 4,
  "tsDen": 4,
  "quantizeDiv": "off",
  "loopBars": 0,
  "loopBeats": 0,                   // v14: the grid in beats (#1168)
  "recordTiming": "immediately",
  "overdubDecay": 0,
  "clickMode": "off",
  "clickOutputMask": 0,
  "clickVolume": 1.0,
  "countInBars": 0,

  // --- looper mode, crown, per-track settings ---
  "looperMode": "multi",
  "primaryTrack": -1,
  "rhythmTracks": [0],              // v27: Band's rhythm tracks
  "defaultOneShot": false,
  "defaultLengthPresetBars": 0,
  "defaultFadeDurationMs": 4000,    // v10
  "trackFadeDurationOverrides": {}, // v10
  "defaultFadePasses": 1.0,         // v28: in loop passes
  "trackFadePassOverrides": {},     // v28
  "trackRecordTimingOverrides": {},
  "trackOverdubDecayOverrides": {},
  "trackOneShotOverrides": {},
  "trackLengthPresetOverrides": {},
  // "trackPans", "trackLevels", "laneInputs", "laneOutputs", "laneCounts",
  // "inputSetup" and "outputSetup" are written only when non-empty.
  // "inputSetup" holds only "pan" (see "Input trims and pairs").
  "syncTempo": false,
  "recDub": false,
  "autoRecord": false,
  "defaultMultiple": 1,
  "pedalBindings": "{…}",           // opaque, app-side model; "" = the global remap

  // --- v15: backing player and click pan (#1200) ---
  "backing": {
    "prepared": [],                 // [{ "digest": "…", "name": "…" }]
    "loaded": null,                 // one prepared item, or null
    "endMode": "stop",              // or "repeat", "next"
    "level": 1.0,
    "pan": 0.0,
    "outputMask": 0
  },
  "clickPan": 0.0,

  // --- v16: Audio & tempo (#1179) ---
  "recordedTempoBpm": 0.0,          // 0 with recordedLengthFrames 0: no retime
  "recordedLengthFrames": 0,
  "defaultFollowTempo": true,
  "trackFollowTempoOverrides": {},  // channel -> bool
  "defaultPitchMode": "unchanged",  // or "followsSpeed"
  "trackPitchModeOverrides": {},    // channel -> mode name

  // --- v25: a track's effects heard on the inputs it records (SEG-125) ---
  "trackMonitorThrough": {},        // channel -> "armed" or "recording"

  // --- v26: how the takes play (#1179) ---
  "speed": "normal",                // or "half", "twice", "fourfold", "eightfold"
  "transposeBypass": false,

  // --- v31: Quantize (SEG-306) ---
  "defaultLoopQuantize": { "note": "off", "amount": 100 },
  "trackLoopQuantizeOverrides": {}, // channel -> the same pair
  "loopQuantizeBypass": false
}
```

### Recorded tempo and spans (v16)

With Follow tempo on, a song-tempo change retimes the recorded takes: the
master moves to the bar count at the new tempo while every take keeps its
audio, read at its length over the span it plays across. A saved rig whose
master was retimed records the tempo the takes were laid down at and the
master length it measured (`recordedTempoBpm`, `recordedLengthFrames`; both 0
otherwise). A take laid down against another master (after a retime) saves
that master's length as its `spanFrames`; a take on the recorded master saves
0. Recall restores the recorded tempo, imports each take with its span
(`le_engine_import_span`), commits on the recorded master, and then sets the
session tempo, which retimes from the recorded pair to exactly
`baseLengthFrames` with every take at the ratio it had. `baseLengthFrames` is
always the master as saved, so readers that ignore these fields still see the
song's own length.

### The lap a take was played on (v17)

A take of several base loops plays from where it was recorded against the
master: a 4-loop take started on the master's third lap plays its first loop
on every lap that is 2 modulo 4. `anchorLap` saves that lap, counted from the
master's first lap and reduced modulo `multiple` (0 for a take of one loop or
a Sync division, and always below `multiple`). The engine keeps it through
Stop-all, a reopen and undo, and publishes it as
`le_track_snapshot.anchor_lap`. Recall imports each take with its lap
(`le_engine_import_anchor`) before the commit, so Play starts every take where
it sat against the others.

### The input a take came from (v18)

`inputChannel` is the input the lane records next. `recordedInput` is the
input its take was captured from, `-1` when unknown. It is fixed when the take
starts, like the lane's `pan` and `balance`, so changing the lane's input
afterwards never renames the take. The Recorded tracks part picker names a
part that holds audio by it. A recall restores it; a value outside the
device's channel range is dropped rather than refusing the session.

### What a take was heard as (v19)

A take recorded through effects keeps two recordings (#1713): its clean input,
the layer's `file`, and its heard image, the output of the input chain it was
recorded through, the layer's `heard`. The heard image is a stereo 32-bit float
WAV exactly as long as the clean one in frames. Each undo and redo image has its
own, or none: an image recorded dry has no `heard` key, and a recall plays it
clean through its lane's chain, as every take played before v19. A lane plays its heard image while its chain is the one the take was
recorded through: the lane envelope's `meta.printed` names that chain when
the lane's chain was edited since, and is omitted while the two are the same.
A recall
imports each image's heard image right after the image (the same two calls with
`heard` set); a heard image that is not stereo or not the
clean image's length refuses the session (`SessionCorruptLayers`). The stem
export writes the live layer's heard image beside its clean stem as
`track{c}_lane{l}_L0_heard.wav`.

Audio never appears in the manifest; it lives in the referenced WAVs.

Chains exist **independently of audio**: a `laneChains`/`trackChains` entry may
name a channel or lane with no `tracks` entry at all, and it still loads. The
same holds in reverse for state that has no audio to hang on —
`oneShotChannels` is session-level precisely so a flag armed on an empty
channel survives a save.

### Quantize (v31)

Quantize moves a recorded loop's notes onto the beat. A setting is a `note`
(`off`, `quarter`, `eighth`, `eighthTriplet`, `sixteenth` or
`sixteenthTriplet`) and an `amount` in percent, 0 to 100. A track without an
entry in `trackLoopQuantizeOverrides` follows `defaultLoopQuantize`, and
`loopQuantizeBypass` plays every track as recorded with the settings kept. The
layer WAVs are always the takes as recorded; the engine makes the corrected
copies again after a recall. Recall turns the bypass on last, and a session
without takes saves it off.

### Speed and Transpose (v26)

`speed` plays every take at one factor. `transposeSemitones` is the pitch the
player set on a track, -12 to 12, and `transposeBypass` plays every track at
its recorded pitch with those kept. The layer WAVs are always the takes as
recorded. Recall installs each pitch after the import and before the commit (as
it does Fade and Reverse), sets the speed once the takes are committed and any
retime is done, and turns the bypass on last. A transposed track plays at its
recorded pitch until its render is ready. New session drops all three
with the takes. The mixdown is the takes as recorded: it leaves Speed and
Transpose out, as it does Reverse.

### Input trims and pairs

`inputSetup.pan` is the pan of each mono input's live monitor. Until SEG-204 the
object also held `trimDb` and `pairs`. Those describe what is plugged into the
console, so the console keeps them, per interface, and a session does not. They
are no longer written, and an open ignores them. Each lane's own `pan` and
`balance` say how its take was recorded, so a take from a pair plays the same
without it. The schema version did not change: every key of `inputSetup` was
already optional. An older build reads a newer bundle as one saved with no trims
and no pairs, and applies that.

## Versioning

Writing is always the current version (v34). `Session.fromJson` accepts the
current version only: any other `version` fails with
`SessionUnsupportedVersion`, and a non-integer `version` with a
`FormatException`. Inside the current schema, fields that `toJson` omits at
their defaults (`pan`, `balance`, the optional maps) read as those defaults.

Opening a bundle goes through `decodeSessionManifest` (#1196,
`session_migration.dart`). A manifest from v1 to v17 is converted in memory,
one step per schema bump, and must then pass the strict decoder; a newer one
fails with `SessionUnsupportedVersion` and one that cannot be converted with
`SessionUnconvertible`, leaving the bundle untouched. Once the converted
session has loaded, the original manifest is kept byte for byte as
`session.v<N>.json` beside the converted `session.json`, sharing the audio.
The next save moves it, with the layer files it names, into a `session.v<N>/`
folder inside the bundle, which opens as a bundle of its own. The plan
(`docs/plan/2026-10-06-fix-session-schema-migration-plan.md`) lists what each
step fills in.

### Historical: presence-keyed decode (v1 to v9)

Until v10, `Session.fromJson` was **presence-keyed**: it branched on which
fields existed, not on a version `switch`. That decoder is gone; the table
records what each rung added, and the conversion steps read them.

| Bundle | Detected by | Loaded as |
|--------|-------------|-----------|
| **v1** | no `laneChains` / `monitors`, `stem` per track | one lane-0 live layer, empty chains |
| **v2** | `laneChains` / `monitors` present, `stem` per track | one lane-0 live layer + chains |
| **v3** | `lanes` per track | full multi-lane, multi-layer |
| **v4** | tempo-grid / click / count-in / B5c fields present | + tempo grid, mode, crown, One Shot |
| **v5** | `trackChains` / `masterChain` present, envelope chain strings | + the two bus stages, per-chain + per-slot enable, slot ids, inheritance provenance |
| **v6** | `pedalBindings` present | + this session's pedal remap |
| **v7** | `monitors[].mode` present | + the monitor gate's third state (`auto`) survives a reload |

A legacy `stem` migrated to a single `SessionLane`(lane 0) holding one live
`SessionLayer`, with the old track-level `volume`/`muted` mapped onto lane 0 and
`inputChannel = -1` (unbound). Every field a newer rung added defaulted to the
value that reproduced the older behavior exactly: grid-off for the tempo
fields, `multi`/no-crown for B5c, for v5 **both bus stages empty and every
enable flag true**, for v6 an empty remap (the global one applies), and for v7
the gate the boolean already said — `on` when it was true, never `auto`, since
`on` is what the bundle was heard as.

### Chain invariants

Three properties are pinned by tests, because a regression in any of them is
silent (1 and 2 date from the v5 chain migration and still hold for the chain
envelope):

1. **A v4 load is fingerprint-identical.** `fxChainFingerprint` folds params
   plus the real enable bits and deliberately excludes `slotId`, so a v4
   chain — whose entries decode `enabled: true` and whose ids are minted fresh
   — produces the same fingerprint as it did before the migration. The engine's
   published fingerprint and the repository cache still agree after a load.
2. **Save → load → save is byte-idempotent.** Slot ids are minted **exactly
   once**, at the repository write boundary that first sees an id-less entry,
   and then persisted. A build that re-minted per load would keep the
   fingerprint identical (see 1) while quietly dangling every stored pedal
   binding — only the idempotence test catches that.
3. **A stage the manifest does not define is reset, never inherited.** Loading
   a session resets every remembered chain and chain-enabled flag of all four
   stages that the loaded rig leaves undefined, in the engine *and* the
   repository caches, so a previous session's leftovers can never sound under
   the loaded one (R17). Since v9 the output stage is one chain per
   destination (`outputChains`), and a destination the manifest does not name
   is reset the same way.

## History

- **v1** — transport + one mono stem per track.
- **v2** — added per-lane and per-monitor effect chains.
- **v3** — per-lane audio (multi-lane) and per-lane overdub-layer stacks with
  undo/redo restore. Shipped as the session overdub-fidelity initiative
  (parts 1–4).
- **v4** — the Phase-A tempo grid (`tempoBpm`, `tempoSource`, `tsNum`, `tsDen`,
  `quantizeDiv`), the click (`clickMode`, `clickOutputMask`, `clickVolume`),
  count-in (`countInBars`), and B5c's looper mode / crowned primary track /
  One Shot (`looperMode`, `primaryTrack`, `oneShotChannels`, per-track
  `oneShot`, per-track `lengthPresetBars`). Shipped as the tempo-aware
  looper-modes initiative; every field defaults to the tempo-free, grid-off
  value, so a v3 bundle loads as "Multi, grid off".
- **v5** — the four-stage FX model (#351): the Track-stage (`trackChains`) and
  Master (`masterChain`) inserts, and the chain envelope for every stage —
  per-chain `chainEnabled`, per-entry `enabled`, stable `slotId`s, and Loop-stage
  inheritance provenance. A v4 bundle loads with both bus stages empty and
  everything enabled.
- **v6** — this session's pedal remap (`pedalBindings`), one opaque string on
  the same rule as the chains: the model lives app-side, the manifest only
  carries the blob. A v5 bundle loads with `""`, and the global remap applies.
- **v7** — the monitor gate by name (`monitors[].mode`), beside the boolean
  every rung has carried. The gate has three states — `off`, `auto` (follow
  the record arm) and `on` — and a boolean cannot tell the last two apart, so
  a session saved with an input on `auto` used to reload monitoring
  unconditionally. A v6 bundle loads with what its boolean said: `on` when it
  was true, never `auto`, since `on` is what that bundle was heard as.
- **v8** — the All tracks recorded-mix chain (`allTracksChain`, slice 3e).
- **v9** — one output chain per destination (`outputChains`, slice 3f),
  replacing the single `masterChain`, which v9 no longer reads.
- **v10** — Fade durations (`defaultFadeDurationMs`,
  `trackFadeDurationOverrides`). From here decode accepts the current schema
  only.
- **v11** — each track's stationary Fade level (`tracks[].fadeAmount`).
- **v12** — the audio history's kinds (`lanes[].history`, #1164), so a Peel, a
  loop-close restoration and a Clear restore point survive save and recall
  with the same Undo, Redo and Peel behavior. `undoCount` and `redoCount`
  count entries, and `layers` holds one image per entry except a redo-side
  Peel marker, plus the live image. The loop-close restoration and its
  `processed` kind were removed later (#697).
- **v13** — each track's playback direction (`tracks[].reversed`, #1162). A
  v12 bundle loads forward, as it always recalled.
- **v14** — length edits (#1168): a lane's history stores each length
  edit's playhead map (`start`), and the grid is counted in beats
  (`loopBeats`) beside the bars, so a Divide of a sole loop can keep the tempo
  with a sub-bar loop. An older grid was whole bars, so its beats are the bars
  times the saved numerator.
- **v15** — the backing player's setup and the click's pan (#1200): the
  prepared list, the loaded file, the end mode, level, pan and outputs
  (`backing`), and `clickPan`. A v14 bundle said nothing about either, so the
  conversion keeps the player's live setup, or an empty, silent backing and a
  centred click when there is none.
- **v16** — Audio & tempo (#1179): the recorded tempo and master length,
  each take's span, and the Follow tempo and Pitch defaults and track
  overrides. A v15 bundle could not have been retimed, so it loads with no
  recorded pair and no spans; Follow tempo and Pitch were the player's global
  preferences until then, so the conversion takes the live ones (rule 1, the
  schema-8 precedent).
- **v17** — the lap each take was played on (`anchorLap`, #854). Every
  earlier schema recalled its takes from lap 0, so a v16 bundle loads with
  every take at lap 0, as it did.
- **v18** — the input each lane's take was captured from (`recordedInput`,
  #1678). Earlier schemas never stored it; the lane's saved `inputChannel` is
  the closest record of it, so a v17 bundle's takes take that.
- **v19** — each layer's heard image (`heard`, #1713). Earlier schemas
  recorded none, and a layer without one plays clean through its lane's chain
  as it always did, so a v18 bundle converts with nothing filled in.
- **v25** — when each track's effects are heard on the inputs it records
  (`trackMonitorThrough`, SEG-125). They never were before, so an older bundle
  loads with every track off. v20 to v23 (the instruments, a Live device's
  sound, the notes of the instruments' buttons, and no pedal map) and v24 (the
  tracks' names, SEG-252) are described at `Session.formatVersion`.
- **v26** — how the takes play (#1179): the `speed`, each track's
  `transposeSemitones` and the `transposeBypass`. No earlier schema saved
  them, so an older bundle opens at its recorded speed and pitch, as it did.
- **v27** — Band's rhythm tracks (`rhythmTracks`, SEG-203): they play
  together, and every other track is a section, one at a time. An older bundle
  takes the tracks its engine played under the others: the crowned track, or
  the lowest recorded one when none was saved. A Band bundle whose crowned
  track held no take of exactly one loop takes every recorded track, because
  they all played together.
- **v28** — Fade times in loop passes (`defaultFadePasses`,
  `trackFadePassOverrides`, SEG-192: 0.25, 0.5, 1, 2, 4 or 8), beside the ones
  in milliseconds, which stay. Which of the two is in use is the console's
  setting and is not saved here. An older bundle takes one pass on every
  track.
- **v29** — An instrument's Live device sound (`ableton`) keeps the wavetables
  and samples it plays, by their places in Live's Core Library (`wavetables`,
  `zones`), and the effects of the rack it was read from (`effects`, SEG-109).
  Each is left out when the sound has none. An older bundle never held them,
  so its sound opens without. A zone whose sample is warped keeps its warp
  among its `values`, by the names the preset gives them
  (`SampleWarpProperties/…`).
- **v30** — That sound keeps the chains of a rack that plays several sounds
  side by side, a drum rack's pads among them (`chains`: each its own `sound`,
  its `pad` as `[note, plays, choke]` or its `keys` and `velocities` as
  `[low, high, fadeLow, fadeHigh]`, its `output` and `sends`), the rack's
  `returns`, and the samples of an effect's impulse response (`samples`,
  SEG-109). Each is left out when there is none. An older bundle never held
  them.
- **v31** — Quantize (SEG-306): `defaultLoopQuantize`,
  `trackLoopQuantizeOverrides` and `loopQuantizeBypass`. An older bundle was
  heard as it was recorded, so it opens with Quantize off on every track,
  whatever the console's setting is.
- **v32** — A chain of that sound keeps what its notes pass before its
  instrument (`noteEffects`, as `effects`), and where the expression of that
  instrument rests (`rests`: `modulation`, `pressure` and `slide`, 0 to 1,
  SEG-109). Each is left out when there is none. An older bundle never held
  them.
- **v33** — An instrument's `midi` block says whether it is a `layer`: played
  whichever instrument the keyboard plays (SEG-308). In an older bundle none
  is, so the keyboard plays its instruments one at a time.
- **v34** — A layer may have been recorded at another rate than the session's
  (`lengthFrames`, SEG-288). In an older bundle none was.
