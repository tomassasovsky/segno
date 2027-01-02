# Performance manifest format (`performance.json`)

Part 6 of the performance-recording / DAW-export umbrella
(`docs/plan/2026-07-05-feat-performance-recording-daw-export-plan.md`). This
pins the schema of `performance.json`, the sidecar manifest that is the
**canonical machine-readable record** of a performance capture — the input
`daw_export` (parts 9-10) and the offline renderer (parts 7-8) build fixtures
and read logic against. It is written so a reader can parse the file without
importing engine or Dart code — every field is plain JSON.

## Where it lives

`performance.json` sits at the root of a capture's bundle directory
(`{documents}/exports/perf-YYYYMMDD-HHMMSS/`, D-NAME) alongside `events.log`
(`docs/formats/performance-event-log-format.md`), the master and input audio
parts (see "Audio parts" below), and `loops/`. Unlike `events.log`, it is **atomically replaced**,
not appended to: `perf_drain.c` rewrites it in full every ~250ms while armed,
and `performance_repository` (`packages/performance_repository`) rewrites it
once more at finalize (normal disarm, or crash recovery) to fold in the
fields below `finalized: true`. Finalize publishes it durably: it writes
`performance.json.publishing`, flushes it, renames it over the sidecar and
syncs the directory, so after a power cut the bundle holds the old sidecar
or the finalized one, never neither. A failed directory sync does not undo a
finalize: the manifest is in place, and if a power cut takes it back the
next start finalizes the take again.

## Two authors, one file

| Phase | Author | Fields written |
|---|---|---|
| While armed (~250ms cadence) | `perf_drain.c` (native) | `slug`, `sample_rate`, `channel_layout`, `capture_frames`, `overrun_count`, `overrun_gaps`, `layers`, `take_id`, `encoding`, `volume_generation`, `ring_seconds`, `overs`, `parts`, `stopped_early?`, `finalized: false` (always) |
| At finalize (disarm, or crash recovery) | `performance_repository` (Dart) | `armSnapshot`, `disarmSnapshot?`, `finalized: true`; `parts`, `overs` and `capture_frames` as the kept audio holds them ("Finalize and recovery" below). Every other native field is preserved verbatim |

A reader only ever needs to parse the file **once it is finalized**
(`finalized: true`) to see the complete picture; a capture found with
`finalized` absent or `false` is either still in progress or is exactly what
`PerformanceRepository.findUnfinalized` flags for crash recovery (D-SALVAGE).

## Salvage sibling files (`.boot-recovery`, `.boot-recovery-attempt`, `.boot-recovery-failed`, `.recovered-at`)

Boot-time crash salvage (D-SALVAGE, silent since #679) leaves tiny
sibling files beside `performance.json` at different points of a bundle's
life. They exist because `finalized` alone cannot carry the whole salvage
story: a finished take the user kept and a salvage output stranded mid-move
are **byte-identical by sidecar**, and filesystem mtimes are too fragile to
hang provenance on (copies and moves rewrite them; an RTC-less
console boots near the epoch until its first NTP sync).

| File | Format | Written by | Removed by |
|---|---|---|---|
| `.boot-recovery` | empty file (its presence is the datum) | `PerformanceRepository.runBootRecovery`, immediately before a bundle's salvage begins | the move into `recovered/` completing — its deletion is what declares the salvage done |
| `.boot-recovery-attempt` | UTF-8 text: how many salvages of the bundle have begun without ending (#1747) | the salvage, before its finalize and stem render begin | the salvage ending, however it went (moved, or kept for the next start), a timed-out render included once it is done; left behind when the app stops during it |
| `.boot-recovery-failed` | empty file | the next start, finding `.boot-recovery-attempt` with a count of 2: the app stopped during two salvages in a row | the player's Try again on the notice that says a take could not be recovered, which records one interrupted salvage so the next interruption fails it again |
| `.recovered-at` | epoch milliseconds, UTF-8 text, nothing else | the same move, stamped on the **source** bundle strictly before the rename, so the rename carries it atomically | never — it stays with the bundle as the record of when it arrived under `recovered/` |

What a standalone tool should conclude from each combination:

| Observation | Meaning |
|---|---|
| `finalized` `false`/absent (exports root) | still armed, or crashed while armed — the salvage candidate `findUnfinalized` flags; `.boot-recovery` may also be present from an earlier attempt that could not finalize |
| `finalized: true` + `.boot-recovery` (exports root) | **stranded salvage output**: finalize completed but the move to `recovered/` did not (a crash in that window, or a stem-render timeout); the next boot re-attempts the render and finishes the move |
| `.boot-recovery-attempt` (exports root) | a salvage began and did not end: the app stopped during it (killed, crashed, restarted, or the power went). The next start salvages it once more; at a count of 2 it marks the bundle failed instead |
| `.boot-recovery-failed` (exports root) | a salvage the app did not survive: never started again by a start, the bundle and its files kept and reported as not recovered at every start, until the player asks to try again |
| `finalized: true`, no `.boot-recovery` (exports root) | a normal finished take — never touched by salvage or pruning |
| `.recovered-at` present (under `recovered/`) | landed there via salvage at the stamped instant. Never deleted automatically: recovered audio stays until the user removes it (#1198; the 30-day prune of #679 is gone) |
| under `recovered/` without `.recovered-at` | not placed there by the salvage (e.g. dragged in by hand) |

## Top-level fields

```jsonc
{
  "slug": "perf-20260706-143015",
  "sample_rate": 48000,
  "channel_layout": { "master_channels": 2, "captured_inputs": [0, 1], "raw_inputs": [0, 1] },
  "capture_frames": 4800000,
  "overrun_count": 0,
  "overrun_gaps": [ { "frame": 12000, "duration_frames": 64 } ],
  "layers": [ /* see below */ ],
  "take_id": "9f2c41d07a5e4b3c8e61f0a2b7d93c54",
  "encoding": "f32",
  "volume_generation": -1,
  "ring_seconds": 2,
  "overs": 2,
  "parts": [ /* see below */ ],
  "stopped_early": "disk_full",
  "armSnapshot": { /* see below */ },
  "disarmSnapshot": { /* see below */ },
  "finalized": true
}
```

| Field | Type | Notes |
|---|---|---|
| `slug` | string | The bundle directory's own name (D-NAME); redundant with the path but kept so the file is self-describing if moved. |
| `sample_rate` | int | Negotiated device sample rate at arm time. Every PCM file in the bundle shares this rate (D-RATE — no resampling). |
| `channel_layout.master_channels` | int | Channel count of the master parts (D-MASTER: stereo, or mono on a mono device). |
| `channel_layout.captured_inputs` | int[] | Hardware input indices monitored at arm time (frozen for the session, D-INPUT), loopback channels aside; each has its own `input-<n>-NNN.wav` parts, stereo. An input is recorded as its monitor plays it, after its chain, volume and pan (`mix_monitors_frame`), and as silence while its monitor is off or muted. While the player hears it through a track's effects (SEG-125) it is still recorded this way, without them; `LE_PLOG_LIVE_TRACK` in `events.log` says when. |
| `channel_layout.raw_inputs` | int[] | The inputs recorded raw (#1805), each in its own `input-raw-<n>-NNN.wav` parts, mono: the clean sample (the device's, or an instrument source's), before the monitor's chain, on/off and mute, volume and pan, every frame of the take. Every input the device has (loopback channels aside) and every instrument with a patch at arm, monitored or not, so it is a superset of `captured_inputs`. Absent from a capture written before #1805, which has no raw streams. |
| `capture_frames` | int | Total frames elapsed since arm, regardless of any ring drop. In a MID-CAPTURE sidecar this is elapsed *as of that cycle's start*, not as of the moment the file was written (the cycle samples the frame count before it drains a single ring — see #710 — so audio produced while the cycle was writing is counted next cycle instead). The final sidecar is unaffected, since no audio is produced after it; only a crash-recovered bundle, whose newest sidecar is a mid-capture one, ever sees the difference. |
| `overrun_count` | int | Capture-ring overruns (frames the audio thread could not enqueue) since arm. Not the whole story — see `zero_filled_frames`. |
| `zero_filled_frames` | int | Frames of digital silence the drain actually wrote into the capture files since arm, summed over every file it writes. Since #1198 a dropped frame is never silence-filled: it ends the take (`slow_storage`). What is filled is audio counted but never tapped, which is how #710's takes carried audible silence while `overrun_count` read `0`. Counts bytes that reached disk, so a pad the disk refused (a `disk_full` stop mid-pad) is excluded even though `overrun_gaps` may still name the span. Absent from any sidecar written before #710. |
| `overrun_gaps` | array | Up to 128 individually-logged `{frame, duration_frames}` gaps — where a file fell behind and by how much it was *asked* to pad. Beyond 128, frames are still silence-filled, just not itemized here; `zero_filled_frames` stays exact regardless. |
| `layers` | array | Every retired overdub layer's raw PCM, persisted before pool eviction/clear/redo could destroy it (part 5, D-LAYER) — see below. |
| `log_overruns` | int | Log entries lost to a full log ring, omitted while zero. The renderer fails every stem of such a capture; the audio parts are not affected (SEG-50). |
| `take_id` | string | The take's 16-byte identity as 32 lowercase hex digits, minted by the repository before arm and written into every part's `sgno` chunk (#1198). |
| `encoding` | string | `"f32"`: every part holds 32-bit float samples exactly as captured. |
| `volume_generation` | int | The removable volume generation the take was armed on, or `-1` for Internal. |
| `ring_seconds` | int | Seconds each capture ring was granted at arm, after the 64 MiB total cap. |
| `overs` | int | Samples with a magnitude above 1.0 across every part, sealed and open. Kept as written, never clipped. |
| `parts` | array | The take's audio parts in playback order — see "Audio parts" below. |
| `stopped_early` | string? | Why the take stopped before a normal disarm; absent otherwise. `"disk_full"`: a write failed (a full disk, a quota, a read-only remount, an I/O error). `"device_changed"`: the audio device changed. `"reserve_reached"` (#1198): the destination reached its reserve, and every stream ends at the last whole frame it could hold above it. `"slow_storage"` (#1198): a capture ring overflowed because the storage fell behind, and every stream ends at the first frame that could not be kept, with nothing filled in after it. `"idle"` (#1767): nothing happened for the arm's idle period (20 minutes): no logged event a player's action leaves (the facts the engine logs on its own, a loop top's tempo anchor or a retired overdub pass, do not count) and no captured input above -40 dBFS through the sound trigger's 100 Hz high-pass; the take ends that long after the last thing that happened. `"length_limit"` (#1767): the take reached its longest length (3 hours, and never past what a 32-bit WAV of the rendered master holds). For the last four, `capture_frames` is the frame the take ends at, and everything up to it is kept. |
| `armSnapshot` | object? | See below. `null`/absent only if the app crashed before arm's own crash-survival file (`arm-snapshot.json`, deleted at finalize) could even be written. |
| `disarmSnapshot` | object? | See below. Absent for a capture recovered from a crash — there is no live engine left for a second pass. The last result a track played is then in no file, so the stem of a track recorded or overdubbed in the capture fails, unless that result was replaced before the crash (`kind: 2`). The audio parts are complete. |
| `finalized` | bool | `true` once finalize completed. The salvage *trigger* (D-SALVAGE): `false`/absent is what routes a bundle to crash recovery — but since the silent boot salvage (#679) it is no longer the sole salvage marker; the `.boot-recovery` / `.recovered-at` sibling files carry the move half of the story (see "Salvage sibling files" above). |

## Audio parts (#1198)

The drain writes each captured stream straight into ordered 32-bit float WAV
parts: `master-NNN.wav` (stream 0), `input-<n>-NNN.wav` (stream `1 + n`, the
input as heard) and `input-raw-<n>-NNN.wav` (stream `100 + n`, the input raw,
#1805), `NNN` counting from `001`. 100 is a format constant
(`LE_PERF_RAW_STREAM_BASE`), not the input count, so a stream number keeps
its meaning if the engine takes more inputs. A part holds at most 2,000,000,000 bytes including
its header; the next part continues the stream with no gap. Nothing converts
them at finalize: a sealed part is the delivered audio.

Each part starts with the same 84-byte header: `RIFF`, the RIFF size, `WAVE`,
a 16-byte `fmt ` chunk (format tag 3, IEEE float, 32 bits), a 32-byte `sgno`
chunk (the 16 take-id bytes, the stream as u16, the part index as u16, 12
zero bytes), then `data` and its size. All integers are little-endian. The
sizes are written as 0 when a part opens and patched when it is sealed; a
part still open when the process died keeps 0 there, and finalize seals it
("Finalize and recovery" below).

```jsonc
{ "stream": 0, "index": 1, "file": "master-001.wav", "frames": 249999989, "bytes": 1999999996, "overs": 0, "sha256": "…" }
```

| Field | Type | Notes |
|---|---|---|
| `stream` | int | 0 for master, `1 + n` for captured input `n` as heard, `100 + n` for its raw recording. |
| `index` | int | The part's position in its stream, from 1. |
| `file` | string | The part's file name in the bundle directory. |
| `frames` | int | Frames in the part, as of this sidecar. |
| `bytes` | int | Header plus `frames` whole frames. |
| `overs` | int | Samples in this part with a magnitude above 1.0. |
| `sha256` | string? | SHA-256 of the part's data payload, 64 lowercase hex digits. Present once the part is sealed; absent on the open part. |

### Captures from before #1198

A capture written before the parts format holds raw streams instead:
`master.pcm` (stream 0) and `input-<n>.pcm` (stream `1 + n`), bare
native-endian float32 with no file header, and no `take_id` or `parts`. Finalize converts
such a capture into parts (#1078), keeping every sample as written:

- One stream at a time, master first. Its raw file is copied into
  `master-NNN.wav` / `input-<n>-NNN.wav` parts a megabyte at a time on a
  background isolate, so memory stays bounded whatever the take's length. A
  torn trailing frame is dropped; an empty stream gets one empty part.
- Each new part is flushed and digested (`sha256` over its payload), the
  directory is synced, and the sidecar is republished (durably, as above)
  with that stream's parts listed, a minted `take_id`, `encoding: "f32"`,
  `overs` and `converted_from_raw: true`, still `finalized: false`. Only
  then is the raw file removed; if the directory sync after that
  republication fails, the raw file and the listed parts both stay for the
  next start. A sidecar with a `take_id` and no `converted_from_raw` is a
  take the drain wrote as parts, and a raw file beside it is never
  converted.
  A cut at any point leaves either the raw file or its listed parts; the
  next start reconverts a stream whose listed parts are incomplete, and
  removes a raw file whose parts are listed whole.
- Before converting, the volume must have room for the largest remaining
  stream (its bytes plus one header per part) above the reserve a take
  keeps on Internal, measured after the unlisted
  parts a cut conversion left are deleted. Too little room, a sidecar
  whose `parts` do not read, a `channel_layout` that does not, or a failed
  write leaves the capture unfinalized with its raw files, and it is
  reported as not recovered.

A capture finalized before this conversion existed keeps its single-file
`master.wav` and `live-input-<n>.wav`; the Library reads those as one part
per stream.

### `layers[]` entries (part 5, unchanged by part 6)

```jsonc
{ "channel": 1, "slot": 4, "generation": 2, "frame": 4800, "frame_count": 480, "lane_count": 1, "filename": "layer-1-4800-4.pcm" }
```

For a retired layer (`kind: 0`) `frame` is the exact frame of its
`LE_PLOG_LAYER_RETIRED` entry in `events.log`, and `channel`, `slot`,
`generation` and `frame` together name that entry: a capture with more passes
than pool slots repeats the first three. For the other kinds `frame` is the
buffer in which the control thread copied the image, and a `kind: 2` entry's
`generation` counts the track's `LE_PLOG_RECORD_END` and
`LE_PLOG_LAYER_RETIRED` entries before the copy, which says what it is the
result of. These raw files
are **not** copied into `loops/` — they exist for the offline renderer (parts
7-8) to reconstruct overdub-pass-by-pass audibility, not as a directly
playable deliverable of this part.

A layer is the loop as it was **before** the pass that retired it: an overdub
writes the live buffer in place and backs the old values up into the slot it
retires. So the first pass's layer is the take, each later pass's layer is
the previous pass's result, and the last pass's result is the disarm image
(#1808), or the `kind: 2` entry staged before an operation replaced it (SEG-50;
`kind` is described in the event log format). A Clear or the performance's Stop
during a later pass leaves one too: the result that pass was writing over
(SEG-389). The renderer plays pass j's result from `a_j + L - d`, where `a_j` is
the frame of the pass's first write, `L` the loop length and `d` the
`armSnapshot`'s `latencyOffsetFrames`: the write head trails the read head by
the record offset, so a pass is first heard `L - d` frames after it starts.
A complete pass's first write is `L - 1` frames before its retire; a pass cut
short starts on the frame after the previous pass of its session ended, or on
the press or finalize that began the session. A quantized punch-in is not logged,
so a session started by one is taken to begin with a complete pass.

A layer whose lanes hold heard images (#1713: what the player heard, the input
chain's output recorded with the take) also carries `"heard_mask"`, the lanes
that have one, and its file holds them after the clean lanes: `frame_count`
frames of one (L, R) pair per lane in the mask, in lane order. A layer with no
heard image has no `heard_mask` and its file is as before. The renderer plays
each lane's heard image in the lane's wet stem where the lane played it
(see `LE_PLOG_HEARD_SOURCE` in the event log format).

`lane_count` is the lanes the track mixed when the layer retired. A lane
past it (added later, or not mixed then) reads as silence of the layer's
length where the layer is a take's image, and keeps what it played where the
layer is a pass's result: the pass did not touch it.

## Rendered stems (`stems/`, #1824)

The offline renderer (`perf_render.c`) writes, beside the capture's own
files, two stems for every lane of every looper track, each a mono 32-bit
float WAV the length of the take:

| File | What it holds |
|---|---|
| `stems/dry/track<c>-lane<l>.wav` | The lane's loop as it played, at unity: its own layers and images, with the overdub passes placed where they were heard (#1808), the Stop and Play fades, Reverse, Speed and Transpose. No volume, mute or effects. Silent wherever the track did not mix the lane (past its logged lane count). |
| `stems/wet/track<c>-lane<l>.wav` | The same lane after its volume, its effect chain (or its heard image, #1713), its mute, the track's solo, gain and fade, and Cut: what the lane sent to the output, before its pan, folded to mono `(L + R) / 2`. |
| `stems/wet/master.wav` | Every lane's routed contribution (after its pan and output routing) summed, then the captured destination's output chain, and under Follow output its level and mute. Not written for a take armed before capture destinations (see below). |
| `stems/heard/track<c>.wav` | For a track whose Track stage (`trackChains`) held an effect at any time of the take (SEG-362): the track as it was heard, **stereo**. Its lanes at their pans, through the Track stage chain, with the track's gain, fade, mute and solo. An input the player heard through that chain (events.log 337) is not in it: it is in the input's own recording. A take too long for a stereo file has none. No output routing, All tracks chain or output chain. |
| `stems/stems.json` | The index of the stems the take has. |

```jsonc
{ "version": 1, "lanes": [
  { "channel": 0, "lane": 0, "dry": "stems/dry/track0-lane0.wav", "wet": "stems/wet/track0-lane0.wav" },
  { "channel": 0, "lane": 1, "dry": "stems/dry/track0-lane1.wav" }
], "tracks": [
  { "channel": 0, "heard": "stems/heard/track0.wav" }
], "renderer": 1 }
```

Each entry names a lane and the stems of it that are there; one that is
missing is left out, and so is a lane with neither. `tracks` lists the heard
stems, and is there with none in it too: an index without `tracks` is from a
render before SEG-362, whose tracks may lack one. When a stem is missing the
index also has `"partial": true`; a render before SEG-295 did not say so. A
companion is lent the stems only from an index without it. With
`"final": true` beside it, the take does not hold what the missing stems are
made of (a layer lost in a crash), and no render can bring them. Without it,
the render could not write them or the master, as on a full drive, and the DAW
project and the DAW package render the take again first (SEG-327): that render
writes what is missing and leaves the other stems. `renderer` is the number of
the render that made the stems (`LE_PR_RENDERER` in `perf_render.c`, raised
with any change to their sound); an index without it, or with another number,
has every stem written again by the next render. A take with no looper
track gets an index with no lanes, so a take with no index at all is one
that was never rendered this way (it failed, or predates #1824): the DAW
project and the DAW package render its stems before they write its set, and
never replace its `project.als` with one that has no stems. A reader lists the lane
stems from the index and never from the file names. A render writes the
index once it has sealed its stems, under `stems/stems.json.part` and
renamed into place, so an index on disk always describes one whole render.
A render cancelled part way leaves the previous render's stems and index. So
does one that fails: a stem it could not write stays as an earlier render
left it, when that is a whole one of the take's rate and length, and the index
names it. The index is still `partial`, under the earlier `renderer`, when that
render was another one. A master is written only with every track that the take
still holds, and an index that cannot be written leaves the earlier one.

The lanes a track renders run up to the last lane that holds material: a
take in either snapshot (`pcmRef`) or a lane of a layer. A lane that neither
snapshot nor any layer names gets no stems. Every lane of a track that holds
a take has the track's length, a lane added after the take too (#1825), so
the snapshots name every such lane: one that no pass wrote renders silent
stems, as a lane whose input carried nothing during the take does. If the
index cannot be written, the render reports every track failed. The lanes
share the track's transport, so every lane is rebuilt from the same facts
with its own images: lane `l` of each layer and snapshot. A lane a snapshot
does not list while lane 0 has a take held nothing, and reads as silence
there. The Track stage chain the lanes sum into (`trackChains`) is in the
heard stem alone: a DAW set has it as devices on the track's group, over the
lane stems.

## Picture (`picture.bin`, SEG-295)

`PerformanceRepository.takePicture` keeps the main output's peaks in the
bundle: 512 bytes, one a column over the whole take, each 0 to 255. The file
is there only once someone asked for the picture. It is in no export, and it
can be deleted: the next ask makes it again. A take with a listening copy
keeps the picture of that copy in `listening/`.

## Listening copy (`listening/`, SEG-350)

What is heard, exported and shared as the recording: the main output at
-12 LUFS (ITU-R BS.1770, gated) with no true peak over -1 dBTP. One 24-bit PCM
WAV for each main part, with that part's name, channels, rate and frames. The
parts themselves stay as they were played, and are what the DAW package, the
Live Set and the stems use.

The sidecar does not mention the copy: a take has one when `listening/` holds a
regular file for each of its main parts. The engine
(`le_perf_loudness_begin`) writes the files into `listening.part/` and renames
that folder once all of them are complete and on the disk, so `listening/` is
never half written, and `listening.part/` is never to be read. Both can be
deleted: the app makes a missing copy again while nothing is recorded, the
newest take first.

## `armSnapshot`

The capture's initial state. Lane, monitor and track chains come from the
caller-supplied `PerformanceChains`. The selected output chain, destination,
policy, level and mute come from the engine after the audio callback acknowledges
arming. These facts must not be substituted with a pre-arm read taken before
asynchronous file work. The settled snapshot is published atomically; an
incomplete arm must not leave plausible but incorrect recovery metadata. The master phase comes from the sample-accurate `PERF_ARMED` event, not this control-thread snapshot. If publication fails after capture starts, the repository retains the live capture and its settled in-memory facts so Stop can finalize it; it does not silently become idle.

```jsonc
{
  "masterGain": 1.0,
  "limiterOn": true,
  "limiterCeiling": 0.99,
  "latencyOffsetFrames": 128,
  "tempoBpm": 96.0,
  "followOutput": false,
  "captureBus": 0,
  "captureMask": 3,
  "outputEnabledMask": 3,
  "outputLevel": 1.0,
  "outputMuted": false,
  "fxStagesVersion": 1,
  "tracks": [ /* see below */ ],
  "monitors": [
    { "input": 0, "enabled": true, "outputMask": 3, "volume": 1.0, "muted": false, "chainEnabled": false, "effects": [ /* see FX entries */ ] }
  ],
  "trackChains": [
    { "channel": 0, "chainEnabled": false, "effects": [ /* see FX entries */ ] }
  ],
  "outputEffects": [ /* see FX entries */ ],
  "outputChainEnabled": false
}
```

| Field | Notes |
|---|---|
| `masterGain` | Master output gain at arm time. |
| `limiterOn` / `limiterCeiling` | Master peak limiter state at arm time. |
| `latencyOffsetFrames` | The active device profile's record-offset latency compensation. The offline renderer reads it as the distance an overdub's write head trails its read head by (see `layers[]` below); a change of the offset during the take is not logged. |
| `followOutput` | Required capture policy, frozen at arm. Both policies capture after the selected destination FX. Default excludes final output controls. Follow applies that destination’s current level and mute; arm values seed replay and later events change them. Neither policy applies destination Mono/Balance, final hardware master gain or limiter. |
| `captureBus` | The destination actually captured: the first with an enabled channel at successful arm, not a pre-I/O guess. It remains fixed for the take. Its selected output chain is captured at the same boundary. Omission means bus 0; a provided value must be an integer from 0 through 15. |
| `captureMask` | Required nonzero unsigned 32-bit mask confined to the selected pair, frozen at arm. Missing/disabled jacks are not invented as routes. Invalid or absent identity is refused before reconstruction. |
| `outputEnabledMask` | The complete structural output gate at arm. Source fan-out uses this mask; a destination-local mask cannot stand in for the entire interface. |
| `outputLevel` / `outputMuted` | `captureBus`'s level and mute at arm time, the starting point of that replay. Written only when off their defaults (unity, unmuted). |
| `tempoBpm` | The engine tempo at the arm instant, verbatim (`0` = unset, the same sentinel `session.json`'s `tempoBpm` uses; absent = written before the field existed — both read as "no tempo evidence"). The **crash-salvage fallback** for a DAW export's tempo, not the authoritative value: D6's tempo lock only engages once grid content exists, so a tempo dialed in (or derived by the first loop) after an arm-over-empty-grid is only knowable at disarm — see `disarmSnapshot.tempoBpm`. |
| `fxStagesVersion` | FX-stage schema revision (FX v3, R20): `1` = the four-stage model below. **Absent = a legacy snapshot** written before those fields existed; see "FX stages" below. |
| `tracks` | One entry per **non-empty** track (empty tracks are omitted); carries the **Loop** stage, per lane. |
| `inputs` | #1799: what the player calls each hardware input, `[{ "input": 0, "name": "Guitar" }]`, in input order. Only named inputs are listed; omitted when none is. A DAW export uses these names and falls back to `Input 1`, `Input 2` for the rest. |
| `monitors` | The **Input** stage: one entry per hardware input the caller supplied chain/routing state for. Each entry's `chainEnabled` is that monitor chain's bypass flag, written only when `false` (absent = engaged, or legacy — see the marker below); `enabled` beside it is the input's own monitor gate, not an FX flag. |
| `trackChains` | The **Track** stage: one entry per track channel with bus FX or a non-default chain flag. Omitted when there are none. |
| `outputEffects` / `outputChainEnabled` | The actual captured destination’s output chain and bypass flag, captured by the engine at arm. The chain is applied once by reconstruction to audio before that stage; the already captured top-level master audio is never processed a second time. Empty effects and an engaged chain use the writer’s default omission rule. |

### Snapshots written before capture destinations (#1853)

Builds before the output-destination change (f9d8de318, 2026-10-01) wrote
the snapshot without `followOutput`, `captureMask` or any other capture
field. The console's September 2026 takes have it. A reader accepts exactly
this shape and no other snapshot without the two required fields:

- `fxStagesVersion` is `1`;
- every key is one of `masterGain`, `limiterOn`, `limiterCeiling`,
  `latencyOffsetFrames`, `tempoBpm`, `fxStagesVersion`, `tracks`,
  `monitors` and `trackChains`. Those builds also wrote `masterEffects` and
  `masterChainEnabled`, but only for a master chain, which this format does
  not carry, so a snapshot with either key is refused;
- the sidecar's `channel_layout.master_channels` is `2`.

```jsonc
{ "masterGain": 0.44, "limiterOn": false, "limiterCeiling": 0.99,
  "latencyOffsetFrames": 574, "tempoBpm": 120.0, "fxStagesVersion": 1,
  "tracks": [ /* as below, lanes without volume, pan, muted or outputMask */ ],
  "monitors": [] }
```

It reads as `followOutput` `false`, `captureBus` `0` and `captureMask` `3`.
The other capture fields take their usual defaults. What those builds did:

- Their master tap (`perf_tap_master_frame`, unchanged from 2026-07-08 to
  f9d8de318) copied the first two enabled output channels
  (`le_perf_first_enabled_pair`) after the master chain, master gain and
  limiter. No destination level or mute existed: the engine had no
  `LE_CMD_SET_OUTPUT_LEVEL` or `LE_CMD_SET_OUTPUT_MUTE`. Nothing that
  `followOutput` `true` would apply was ever between the chain and the tap,
  so `false` is what those takes were.
- `captureBus` is absent, which this format reads as bus 0. On bus 0 the
  only mask of two captured channels is `3`, and `master_channels` `2` says
  two were captured. A mono master (one enabled output) does not say which
  output it was, so it is refused.

The renderer (`perf_render.c`) and `PerformanceArmSnapshot.fromJson` apply
the same rule. A finalize that folds such an `arm-snapshot.json` into this
file, or a start that puts it back (see "Crash consistency"), writes it as it
was written, so every take of this kind keeps the September shape.

These takes were captured after the master gain and limiter, which neither
current policy includes, and their lanes do not record an output route
(`outputMask` reads as `3`; on 13 September a lane was routed to no output,
set before the arm and so in no take file). No master rebuilt from the lanes
can match the captured one, so the renderer writes no `stems/wet/master.wav`
for such a take (#1855), and a render of it removes one an earlier build
wrote. The DAW package and Segno Transfer then carry the captured
`master.wav` alone. The Live set, the Library's playback and the lane stems
use the captured master and the lanes, as for any take.

### FX stages and the presence-keyed version marker

The snapshot records all four FX stages of the v3 model, each with its
chain-level bypass flag alongside its entries (which carry their own `enabled`
bits): Input (`monitors[]`), Loop (`tracks[].lanes[]`), Track (`trackChains[]`)
and captured Output (`outputEffects`/`outputChainEnabled`, the selected destination's
chain since slice 3b). A replay seeds arm-time bypass state from these rather
than assuming everything was audible (R3).

Every flag is written **only when disabled**, so a rig with no bypassed chain
produces the same bytes a pre-FX-v3 build did. `fxStagesVersion` is what makes
that ambiguity readable: it is always written by current code, so

- marker present, flag absent → the chain was **engaged**;
- marker absent → a **legacy** snapshot: the bus stages were not captured at all
  and no chain or slot could be bypassed, so a reader defaults the bus stages
  empty and everything enabled.

There is no version `switch` on the read side — the parse is presence-keyed
field by field, matching the session manifest's own migration style.

### `tracks[]` entries

```jsonc
{ "channel": 0, "state": "playing", "volume": 1.0, "muted": false, "multiple": 1, "lanes": [ /* see below */ ] }
```

`state` is one of the native `le_track_state` names: `empty`, `recording`,
`overdubbing`, `playing`, `stopped`.

`name` (#1799) is the name the player gave the track, written on the arm
pass only and only when the track has one. A DAW export uses it and falls back
to `Track 1`, `Track 2` (the channel, 1-based) for an unnamed track.

`anchorLap` (#854) is the lap the take was played on
(`le_track_snapshot.anchor_lap`), written only when nonzero. The offline
renderer places an arm-time image of several base loops at the segment the
take sounded at arm, `(iteration - anchorLap) mod multiple`, as the callback
reads it; absent reads as 0, the placement every capture before #854 used.

### `lanes[]` entries — the ER diagram's `LANE_SNAPSHOT` + `FX_ENTRY`

```jsonc
{ "lane": 0, "lenFrames": 96000, "deferred": false, "pcmRef": "loops/track0-lane0.wav", "chainEnabled": false, "effects": [ { "type": 3, "params": [0.35, 0.35, 0.35, 0.0], "slotId": "3f2a91c7-4" } ] }
```

| Field | Notes |
|---|---|
| `lane` | Lane index within the track. |
| `lenFrames` | Captured length in frames; `0` when `deferred`. |
| `chainEnabled` | The lane chain's per-chain bypass flag, written only when `false` (absent = engaged, or legacy — see the marker above). |
| `deferred` | `true` when this lane was mid-overdub at snapshot time (D-SNAP) or when a punched-out pass was still being finished (SEG-50) — the audio thread was still writing its buffer, so there is no stable PCM to export here. Its content instead reaches disk via the retired-layer path (`layers[]` above) once the pass retires, or via `disarmSnapshot` if it finishes before disarm. |
| `pcmRef` | The lane's exported WAV filename, relative to the bundle directory (e.g. `loops/track0-lane0.wav`). Absent when `deferred`, or when the lane was empty. |
| `heardPcmRef` | #1713: the lane's heard image as a stereo 32-bit float WAV, beside `pcmRef` (`loops/track{c}-lane{l}-heard.wav`). Absent when the take has none. The renderer's wet stem plays it where the lane played its image; the dry stem keeps `pcmRef`. The Ableton export's session clip for the lane uses it in place of `pcmRef`, unless `source` says the lane played clean or the file is missing. |
| `source` | #1713: `"clean"` when the lane has a `heardPcmRef` but played its clean take through its chain at this snapshot (its effects were edited after it was recorded). Absent otherwise. |
| `takeId` | The monotonic id of the take this lane-0 image is the result of (#819), carried from the engine snapshot's `settledTakeId` (`le_track_snapshot.settled_take_id`). **Disarm-time lane 0 only**, presence-keyed (written only when `> 0`): the offline renderer (`perf_render.c`) matches it against the `LE_PLOG_RECORD_END` payloads' `take_id` in `events.log` to anchor the DISARM image by identity rather than by "the first `RECORD_END` on this channel" (which mis-anchored on a clear-then-re-record or an abort-before-content, #264). Absent means "no identity recorded" (an arm entry, a non-zero lane, or a settled take that predates the id machinery), and the renderer then places no disarm segment. |
| `effects` | The lane's effect chain, in order, **only on an arm-time snapshot** ("chain at t=0"). Each entry is a `TrackEffect.toJson()` map verbatim: `{type, params}` for a built-in effect (`type` = the native `le_fx_type` code, `params` = up to 4 normalized `0..1` values), or `{type: 8, plugin: {...}, paramValues?, state?, name?}` for a hosted VST3/CLAP plugin (`PluginRef` identity — `daw_export`'s `fx-chains.txt`, part 10, reads this for third-party plugin identity + passthrough notes). Any entry may also carry `"enabled": false` (its own bypass; absent = audible) and `"slotId"` (its stable per-slot identity, the same id pedal bindings address). Absent (not an empty array) when there is nothing to report. |

A `disarmSnapshot` lane entry never carries `effects` **or `chainEnabled`** —
chain changes made during the performance are already in `events.log` (D-LOG).
The log has the kinds, settings and switches, but not which pedal each entry is:
`disarmSnapshot.chains` says that (below).

This matters for the reconciliation rule below: a reader that prefers the
disarm entry (correct for **PCM**) must still read `effects` and `chainEnabled`
from the **arm** entry. A disarm entry omits `chainEnabled` unconditionally, so
taking the flag from there would report every bypassed chain as engaged.

## `disarmSnapshot`

A second, lighter settled-lane pass taken just before disarm — covers a track
**recorded fresh during the performance and then just played**: recording
finalization produces no retire event (retires are overdub-only), so without
this pass its stem would have no PCM source anywhere (D-SNAP).

```jsonc
{ "tempoBpm": 120.0, "tracks": [ { "channel": 2, "state": "playing", "volume": 1.0, "muted": false, "multiple": 1, "lanes": [ { "lane": 0, "lenFrames": 48000, "deferred": false, "pcmRef": "loops/track2-lane0-end.wav", "takeId": 2 } ] } ] }
```

Same `tracks[]`/`lanes[]` shape as `armSnapshot`, minus `effects` (see
above) and minus the top-level clock/master/limiter/monitor fields (nothing
there needs a second capture), **plus** the lane-0 `takeId` (above) that
anchors each settled image by take identity — and plus one field that **does**
need a second capture:

| Field | Notes |
|---|---|
| `tempoBpm` | The engine tempo at disarm, verbatim (`0` = unset; absent = pre-field bundle). The **authoritative** tempo for DAW exports (`daw_export` prefers it over `armSnapshot.tempoBpm`, and over any caller-supplied live tempo): D6's tempo lock has engaged by disarm in every case where the take has a grid at all, whereas the arm-time read can predate a tempo dialed in — or derived by the first loop — during the take. The arm-time copy exists for crash salvage, which never gets this pass. |
| `chains` | The pedals of the tracks as the take ended (SEG-349), so that a reader can name and draw those of a track that was recorded in the take. A list of `{ "channel": 0, "lane": 1, "input": 2, "effects": [ /* see FX entries */ ] }`; no `lane` = the track's own chain. `input` is what the sound in the lane was recorded from, absent when it holds none or that is not known. A lane with neither is left out, and so is the field when nothing is in it. Which switches and settings the take heard is in the log, not here. |

## Reconciling `armSnapshot` and `disarmSnapshot` for `loops/`

The disarm pass exports every settled lane again, to
`loops/track<c>-lane<l>-end.wav` (`-end-heard.wav` for its heard image), so it
never replaces the file the arm pass wrote: the renderer plays the arm image
from frame 0 and the disarm image from the last result on. A reader that wants
one loop per lane, as the Ableton export does, takes `disarmSnapshot`'s entry
when there is one and `armSnapshot`'s otherwise.
When the drive has no room for the disarm pass's files, all of them are deleted
and `disarmSnapshot` still names them: a stem that needs one is reported failed.
A lane still `deferred` in **both** snapshots has no `loops/` entry at all;
its content, if it ever retires, lives only in `layers[]`.

## Crash consistency

Because `performance.json` is atomically replaced (not appended), a crash
mid-write leaves the **previous** cycle's complete, valid file on disk — there
is no torn-file case for this format itself (the operating system's own
atomic rename guarantees that, `perf_drain.c`'s `le_pd_atomic_rename`). The
crash-detectable state **within this file** is the `finalized` flag:
absent/`false` means either "still armed" or "crashed before finalize ran,"
which `PerformanceRepository.findUnfinalized` cannot itself distinguish (nor
needs to — both cases route to the same recovery path, `recoverCapture`). A
crash in the salvage's own window — after finalize, before the move into
`recovered/` — is detectable only via the `.boot-recovery` sibling marker
("Salvage sibling files" above), since by then this file already reads
`finalized: true` exactly like a kept take's.

The one field genuinely at risk of being lost to a crash is `armSnapshot`
itself, since the drain thread's own rewrites would otherwise clobber it if it
were merged into `performance.json` immediately at arm: `performance_repository`
writes it to its own crash-survival file, `arm-snapshot.json`, right at arm
time, and only folds it into `performance.json` (deleting `arm-snapshot.json`)
once finalize actually runs — normal disarm, or `recoverCapture` reading it
back after a crash. An `arm-snapshot.json` written before capture
destinations reads as described under "Snapshots written before capture
destinations" above (#1853). Any `arm-snapshot.json` that does not read keeps
the take unfinalized, its reason logged, for a build that can read it.

`disarmSnapshot` has such a file too, `disarm-snapshot.json`: a stop returns
before the engine has written every loop, and the finalize waits for the rest.
It holds the snapshot as `snapshot` and the take's length as `frames`. A
recovery uses it when the take it has is that long, and not otherwise, since a
shorter one ends before those loops. The finalize deletes it.

A build with #1844 (#1842) finalized such a take without `armSnapshot` and
kept its `arm-snapshot.json`. Each start puts that snapshot back: a finalized
take, in the exports root or `recovered/`, whose manifest has no
`armSnapshot` and whose `arm-snapshot.json` has the September shape and reads
gets that snapshot in its manifest, as it was written, and the file is
removed. A take whose files do not
read keeps them, its reason logged. The take's stems are rendered when the
Library first needs them.

## Checkpoints (`checkpoint-a.json`, `checkpoint-b.json`; #1198 D4, #727)

`performance.json` says what the drain has handed the operating system, not
what is on the device: nothing in the drain syncs, and after a power cut the
page cache it relied on is gone. The checkpoint is the durable record.

**What is owed.** After a power cut at most the last checkpoint interval of a
take is lost (5 seconds for a real take, `le_perf_target.checkpoint_ms`).
After an app crash on a volume that stayed mounted nothing written is lost.

**How one is written.** A checkpoint thread, started and stopped with the
take, never makes the drain wait on the device. After each cycle's flush the
drain publishes its progress (each stream's open part, how many parts are
sealed, how many layer files are written, `events.log`'s length and how many
entries a full log ring lost, the frames every stream holds). Every interval the thread copies that, syncs (fdatasync) every
file it names, syncs the take directory, then rewrites one slot file in
place: truncate, write, fsync. The slots alternate, and a slot whose write
fails is written again next time, so the other slot always stands. Neither
slot is ever renamed over: FAT and exFAT do not make a rename over a file
atomic. A final checkpoint is written whenever the take stops: a disarm, the
take stopping itself (written before any disarm, in case the app dies), or
the audio device changing. A failed sync or slot write is counted in
`le_snapshot.perf_checkpoint_failures`; the take goes on.

**The slot.** JSON, then a checksum:

```jsonc
{
  "version": 2,
  "sequence": 12,
  "take_id": "000102030405060708090a0b0c0d0e0f",
  "boot_id": "b5c4b7e5-6f0f-4f69-9d7f-6a9a3a8d2c11",
  "volume_generation": -1,
  "sample_rate": 48000,
  "encoding": "f32",
  "frames": 2000,
  "overs": 0,
  "streams": [
    {"stream": 0, "channels": 2, "parts": [
      {"index": 1, "file": "master-001.wav", "frames": 2000, "bytes": 16084, "overs": 0}]}
  ],
  "events_bytes": 40,
  "log_overruns": 0,
  "layers": [
    {"channel": 1, "slot": 4, "generation": 2, "frame": 4800, "frame_count": 96000, "lane_count": 1, "kind": 0, "restore_id": 0, "filename": "layer-1-4800-4.pcm"}],
  "written_at_ms": 1791244800000,
  "checksum": "…"
}
```

`checksum` is the SHA-256, 64 lowercase hex digits, of every byte before the
`"checksum"` key. A reader takes the valid slot (checksum matches, it
parses) with the higher `sequence`; a torn slot fails its checksum and the
other one stands. A sealed part carries its `sha256`; the open part does not.
`frames` per part is what the device is known to hold; `boot_id` is the boot
the slot was written in (empty where the platform has none). `layers` has the
same entries as `performance.json`, but only for files already synced: nothing
syncs `performance.json` while a take runs, so after a power cut it can be older
than the slot, or gone. A take can list 2,048 layers, about 430 KB.

Version 2 (SEG-327) gives the layers' entries and `log_overruns`; version 1 had
only the layers' file names. A slot of another version is not read, so a take
cut under a build that wrote version 1 is recovered as one with no valid slot
(below): from its files and its `performance.json`, with nothing deleted.

**The mirror.** A take on a removable volume names an Internal `mirror_dir`:
each checkpoint goes to the same slot there, from the same bytes, after the
stick's. The mirror wins when both are valid and disagree (it is on ext4,
written second), and the live `performance.json` is kept there too, so the
stick's take directory receives no per-cycle file.

**What recovery trusts.** The files as written (every whole frame present in
every stream) only when `performance.json` reads (without it nothing says which
layers and lost log entries belong to what came after the slot), the slot's
`boot_id` is the current boot, the volume
stayed mounted for the whole take (Internal, or the same
`volume_generation`), and recovery is not reading the mirror alone.
Otherwise only the checkpoint's counts: after a power cut or a pulled stick,
a size on a FAT or exFAT volume can cover clusters that never received the
audio. That is the copy the app shows: "The saved checkpoint can be
recovered. Audio after it may be unavailable."

## Finalize and recovery (#1198 Part 8)

Finalize brings a take's parts to one sealed, consistent state before it
writes `finalized: true`, on a background isolate:

- **How much counts.** At a Stop (the drain has just stopped, in this boot,
  and `performance.json` reads) every whole frame the files hold. At recovery after a crash, the same only
  when the trust rule above holds for a take on Internal (the newest slot's
  `boot_id` is this boot and its `volume_generation` is -1); otherwise only
  the checkpoint's per-stream frames. A take on a USB drive counts only
  those, always (see "A take on a USB drive"). A take with no valid slot (cut in its first five seconds) has
  nothing better than its files, and they count. A part counts only while
  its header reads as this take's (`take_id`, stream, index, format); the
  first one that does not ends its stream, and it is never touched.
- **Every stream ends together**, at the fewest frames any stream with a
  part holds, the raw inputs' included. A stream with no part of the take is left out rather than
  shortening the others to nothing.
- **Sealing.** At a Stop, parts past that frame are deleted. A recovery
  deletes nothing: before it cuts anything, it copies the audio past that
  frame, as playable parts, and the whole `events.log` when it is to be cut,
  into the take's `after-checkpoint/` folder, and moves whole parts there. If
  the volume has no room for the copy, the take is left as it is. The last kept part of each
  stream is truncated to its share, its RIFF and data sizes patched, and its
  `sha256` and `overs` computed from what it now holds. A part the drain
  sealed with exactly these contents (the sidecar's record at a Stop, the
  checkpoint's at a recovery that trusts only it) keeps its recorded digest
  and overs. A part that cannot be read back stops the finalize, which is
  retried at the next start.
- **The manifest.** `parts` lists the kept parts, `overs` their total, and
  `capture_frames` the frames every stream holds, so a render or an export
  never lays out more than the audio (#727). When only the checkpoint was
  trusted, `events.log` is cut back to `events_bytes`, and `layers` and
  `log_overruns` are the checkpoint's. An entry that only `performance.json`
  lists is counted in `layers_dropped`.
- **A short part ends its stream.** A part still open, or sealed with frames
  that never reached it, is where its stream stops; a later part of that
  stream is not joined on (it would play early) and is left untouched.
- **A lost sidecar.** A take with checkpoint slots but no readable
  `performance.json` is still found and recovered: the fields come from the
  checkpoint (`sample_rate`, the streams as `channel_layout`, `take_id`,
  `layers`, `log_overruns`), the take ends at the checkpoint even in the same
  boot, and `overrun_count`, `zero_filled_frames` and
  `overrun_gaps` are empty. A hidden directory (a delete or a
  discard in progress, which renames the take to `.<slug>.deleting` first)
  is never found as a take.
- **Left as it is** (unfinalized, every file kept, reported as not
  recovered): neither a readable sidecar nor a valid slot, a slot of another
  take, a stream the slot does not list when only the slot is trusted, or a
  sidecar with no `take_id` beside part files. A sidecar with no
  `take_id` and no part (a take that captured no audio) finalizes as it was.
- **A take on a USB drive** (SEG-58). From its arm until its finalized
  manifest is durable, Internal keeps `exports/.takes/<take_id>/`: the copy of
  the checkpoint slots, and `drive.json` with the drive's `fingerprint`
  (serial and filesystem id), its `label`, and the take's `path` on it. When a
  drive with that fingerprint is mounted for writing, at a start or on a plug,
  the take is finalized there without asking, from the later of Internal's
  slots and its own. Before
  any file is changed, each part the checkpoint names must be there with this
  take's id and hold its frames, and each sealed one must match its `sha256`.
  Anything else (another take in its place, a missing or changed part) leaves
  the drive as it is, and it is tried again the next time the drive is
  mounted. The folder on Internal goes once the take is durable on the drive;
  a recovery also renders its stems first, holding the drive. `recovery-attempt`
  there counts the recoveries the app did not survive: after two the take is
  left as it is, or without its stems when it is already finalized. A take
  pulled before its first checkpoint counts its files, as on Internal.
- A capture converted from raw streams (`converted_from_raw: true`, below)
  is already sealed and is kept as converted.
