# Performance event log format

<!-- cspell:ignore numer retime retimed retiming RETIME WSOLA -->

Part 3 of the performance-recording / DAW-export umbrella
(`docs/plan/2026-07-05-feat-performance-recording-daw-export-plan.md`). This
pins the on-disk format for `events.log`, the sample-accurate record of every
audibility-affecting change made during an armed performance-recording
session — the backbone the offline renderer (parts 7-8) and the `.als`
generator (parts 9-10) build on. It is written so a reader can parse the file
without importing engine code.

## Where it lives

`events.log` sits alongside the audio parts (`master-NNN.wav`,
`input-<N>-NNN.wav`; `master.pcm` and `input-<N>.pcm` before #1198) and
`performance.json` under the capture directory passed to `le_perf_arm`
(`packages/segno_engine/src/core/perf_drain.c`). It is opened once at arm,
appended to every ~250ms drain cycle, and never truncated or rewritten —
unlike `performance.json`, which is atomically replaced each cycle.

## File layout

```
[header: 12 bytes]
[entry 0: 28 bytes]
[entry 1: 28 bytes]
...
```

### Header (12 bytes, written once)

| Offset | Size | Field         | Notes                                   |
|--------|------|---------------|------------------------------------------|
| 0      | 4    | magic         | ASCII `"PLEV"` (Perf Log EVents)          |
| 4      | 4    | version       | `uint32`, little/native-endian; `29` today — see below |
| 8      | 4    | sample_rate   | `int32`, the session's sample rate        |

#### What `version` means

The version covers the **code vocabulary** as well as the record layout, so it
moves whenever a reader's interpretation of an existing code changes — not only
when the 28-byte record does.

| Version | Meaning |
|---------|---------|
| `1`      | The original vocabulary. An **aborted** take — armed, then stopped having captured nothing — was logged as `LE_PLOG_RECORD_END`, so a version-1 capture is subject to #264: a reader that anchors on the first `RECORD_END` can place a track's settled image at the abort frame instead of at the finalize that produced it. |
| `2`      | An aborted take logs `LE_PLOG_RECORD_ABORT` (314). A `RECORD_END` in a version-2 file always means content was captured. |
| `3`      | A `RECORD_ABORT` may appear **unpaired**: a count-in cancelled by the immediate-finalize primitive (#405, `LE_CMD_FINALIZE_TAKE`) logs 314 for the counting channel even though no `RECORD_START` ever preceded it (the count-in's commit is what logs the start). In a version-2 file every 314 closes an open `START`; from 3 on, a reader must treat an ABORT with no open `START` as a no-op, not a malformed file. |
| `4`      | Two new transport facts (#262) — `LE_PLOG_PERF_ARMED` (315) recording the master loop phase at arm, and `LE_PLOG_TRANSPORT_HELD` (316) marking a mid-capture transport hold — and `LE_PLOG_RECORD_END` (301) now carries the `take` arm `{channel, take_id}` instead of a bare channel (#819). The offline renderer **requires** these: the two inferences it used before — the race-stale `armSnapshot.clockFrame` phase anchor and the "first `RECORD_END` while the channel is content-free" disarm-image proxy — were **deleted with no fallback** (AGENTS.md). A pre-4 file has neither fact, so it has no supported phase anchor and no take identity; it still parses (below), but renders correctly only if re-captured. |
| `5`      | Applied Clear restoration (322) and restored source state, phase and retirement (323), with exact capture-local image identity. |
| `6`      | Every callback-applied history image logs 322 (#1143): Clear Undo, layer Undo and Redo, and recovery from empty each stage an immutable image at admission and the callback names it at the exact frame it first mixes the slot, so a channel may carry several 322 facts per capture and a reader switches images on each (in version 5 a channel carried at most one, for Clear Undo). 323 keeps its meaning; `image_id` 0 with state EMPTY now also follows any slot that became live without a staged image (staging refused, loop-close restoration, session import; the restoration was removed later, #697), whatever the previous source was. `LE_CMD_UNDO_TO_EMPTY` (39) is logged raw at its exact apply frame next to the semantic 304: emptying is exact silence, not lost provenance. `LE_PLOG_LAYER_RETIRED`'s fourth payload field is the pass's length in frames (SEG-50). It was not always written under this version, so a reader takes the length from the manifest entry. |
| `7`      | Reverse (#1162): `LE_PLOG_REVERSE` (324) carries a track's read direction as a callback fact — every accepted toggle or install logs the exact dry index the callback continues from and the equal-gain turn window it mixes the old head over; every material reset (Clear, Undo to empty, a new capture, import) logs forward with `read_index` -1; a track already reversed at `PERF_ARM` logs its direction and index at capture frame 0. The offline renderer steps a reversed segment's phase -1 per frame from the logged index and reproduces the turn; a version-6 reader has no direction and renders a reversed track forward. Peel (#1164): `LE_PLOG_PEEL` (325) is a control-side admission record for each accepted peel; the callback's 322 names the staged image it mixes. A version-7 file may contain either fact or both; a reader that does not consume them skips them as unknown codes. |
| `8`      | Speed (#1179): `LE_PLOG_SPEED` (327) carries a track's read rate as a callback fact, with the exact index the callback reads in Q32.32 — every accepted change of the global Speed logs one per track (an equal request is receipt-only and logs nothing), and a track not at 1x at `PERF_ARM` logs its rate and index at capture frame 0. The offline renderer steps a segment's index by the rate and reads it as the callback does (interpolated off whole samples, a box of `floor(rate)` samples in the head's direction at 2x and up); a 324 or a 322/323 phase that logs an integral index keeps the renderer's own exact fraction when the integral parts agree. A version-7 reader has no rate and renders a track at 1x. |
| `9`      | Transpose (#1179 Part 3a): `LE_PLOG_TRANSPOSE` (328) carries what a track SOUNDS — its stored and its sounding pitch — at every change of the sounding one (the cache worker's render engaged, a dry fallback, bypass), with the exact index in Q32.32 and the equal-power window the old source is mixed out over, and at `PERF_ARM` for a track sounding transposed. The offline renderer renders the image through the same function, preset, seed and loop fold as the cache worker and reads it through the head from the logged index. A version-8 reader has no pitch and renders a transposed track dry. |
| `10`     | Length edits (#1168): `LE_PLOG_LENGTH` (326) logs each applied Double, First half or Last half, and each Undo or Redo of one, with the slot now live, its length and the staged image id the callback's 322 names at the same frame. The renderer replays the edit from the 322 at the same frame, which names the resulting image, and skips this code. |
| `11`     | Audio & tempo follow (#1179 Part 4a): `LE_PLOG_HEAD_SPAN` (329) names the span a track's take plays over when a song-tempo change retimed the shared clock (0 = its own length), so the head's rate is speed x take length / span, with the exact index in Q32.32 and the window still mixing; `LE_PLOG_RETIME` (330) carries the new song tempo and the master length and position the clock continues from. The renderer derives the rate from the last 327 and 329 and re-anchors on 330 for a later RECORD_END's phase. A version-9 reader plays a retimed take at its own speed. |
| `12`     | Pitch across a retime (#1179 Part 4a-ii): `LE_PLOG_SOURCE_LEN` (331) names the length of the render a track sounds, just before every 328: a stretch render (Pitch Unchanged, the take time-stretched to the span it plays over, within 0.5 %) is read with its index mapped by its length over the take's. The renderer renders the image to that length through the same loop render and reads it mapped. A version-11 reader plays the dry take through the varispeed head (the pitch off by the tempo ratio). |
| `13`     | Octaver hop clock (#941): `LE_PLOG_PERF_ARMED` (315) carries a fourth field, `fx_clock`, the engine frame (mod 2^32) of capture frame 0. The live octaver anchors its analysis hop to the engine frame, so the offline renderer sets its chains' clock to `fx_clock + frame` and reproduces the live hop schedule. In an older file the field reads 0 (the writer zeroed the payload tail), and a render anchors the hop to capture frame 0 instead. |
| `14`     | The effect chains' musical time (#887 part 10): `LE_PLOG_FX_TEMPO` (332) logs every anchor the engine moves it to, and one at `PERF_ARM`: the beat in quarter notes (a double's bits), the quarter notes a frame advances, and the time signature. From an anchor at frame N the beat at frame f is beat + (f - N) x qpf, the very sum the live chains use, so a tempo-synced effect (the Pumper) renders as it played. A version-13 reader runs those effects at 120 BPM from beat 0. |
| `15`     | The pitch bridge (#1675): `LE_PLOG_SOURCE_LEN` (331) carries a second field, `bridge`, 1 when the source it names (the take, or a plain Transpose render of the take's length) plays through the pitch bridge while the track's stretch render is pending or refused. The bridge is a real-time WSOLA stretch (`engine_bridge.h`) that keeps the track's pitch at the head's timing; the renderer replays it on lane 0 from the next 328 with the callback's arithmetic, its grains on the engine clock (`perf_arm_fx_clock + frame`) and laid on the head at capture frame 0 and wherever the bridge starts. A version-14 file has 0 there: the pending take plays through the varispeed head. |
| `16`     | The heard image (#1713): `LE_PLOG_HEARD_SOURCE` (333, `lanei` `{channel, lane, value}`) names what a lane that holds a heard image plays from a block's first frame: 1 its image, 0 its clean take through its chain (source CLEAN), 2 its clean take because its source render cannot play the image at the track's pitch yet (a Transpose or stretch render made before the image was). Logged for every such lane at its first block after `PERF_ARM` and at every change. The renderer plays lane 0's heard image (from the layer files' heard section and the snapshots' `heardPcmRef`) where it sounds and the source is 1, with the chain idle, and crossfades over 10 ms (`sample_rate / 100` frames) at every change of value (2 fades to the clean take as 0 does), settling the chain to bypass on leaving the image, as the callback does. A version-15 file has none: a heard image, if any, plays as source 1. |
| `17`     | Lane count (#1824): `LE_CMD_SET_LANE_COUNT` (74, `lanei` `{channel, 0, count}`) names how many lanes a track mixes, for every track at `PERF_ARM` and at every change that applies (a lane added, or an empty one removed, by a count or a mix). The renderer renders every lane of a track to its own stems, and silences a lane while it is at or past the count: the callback neither mixes it nor runs its chain. A version-16 file has no count, and every lane renders as mixed throughout. |
| `18`     | The snapshot source's transport (#1170): `323` with image ID zero and state `PLAYING` or `STOPPED` is a Stop or Play of a track sounding the arm snapshot, or a take or layer recorded in the capture. A track stopped at `PERF_ARM` logs its Stop at capture frame 0, an overdub started on a stopped track logs its Play, and a finalize into `STOPPED` logs its Stop. The renderer silences the current material from the fact, with the Stop's fade-out (#1400), and a layer that retires after the Stop stays silent. A version-17 reader keeps such a track sounding to the end of the capture. |
| `19`     | The chords the Harmonizer's Auto mode sings on (SEG-85): `LE_PLOG_FX_CHORDS` (334, generic, `arg_i`) names them at `PERF_ARM` and at every change. A capture armed on A major logs none then, and a render starts there. Older files hold none: their Auto stays on A major, as it did live. |
| `20`     | An external MIDI clock's drift corrected (#1228 Part 3a): `LE_PLOG_CLOCK_SLIP` (349, `clock_slip_log`) records each slip of the shared clock and the tracks it turned. A version-19 file has none: no capture before it was made under an external clock that slipped. |
| `21`     | A first take that snapped to its own beat (SEG-226): `LE_PLOG_LOOP_LENGTH_LOCKED` (302) carries, after the length, the position the clock goes on from. It is 0 but after a late press that snapped, where the loop plays on from the frames the take recorded past its beat line, and after a length edit (or its Undo or Redo) that re-clocks the loop, where it is the playhead the edit mapped. A version-20 file holds 0. |
| `22`     | A lane chain published by recipe, as the FX page and a take's start publish it (SEG-199): `LE_PLOG_LANE_FX_ENTRY` (335, `fx_entry_log`) names what each slot holds, among the recipe's 311, 21 and 306 entries. A version-21 file has none of a recipe's changes: its lane stems play the chain the arm found, moved by single commands alone. |
| `23`     | How loud each track holding a take was at the arm: `LE_PLOG_TRACK_GATE` (336, `gate_log`, SEG-70), so a stem goes on with a Stop's or a Play's fade the capture armed inside. A version-22 file has none: its stems start each playing track at full gain and each stopped one silent. |
| `24`     | Never written. |
| `25`     | An external MIDI clock's transport (#1228 Part 4): `LE_PLOG_CLOCK_TRANSPORT` (348, `clock_transport_log`) records each Start, Stop and Continue applied with Follow Play/Stop on. An older file has none: no capture before it was driven by one. |
| `26`     | An external MIDI clock lost (#1228 Part 5): `LE_PLOG_CLOCK_LOST` (350, `clock_lost_log`) records each loss and what it ended. An older file has none, though a clock may have been lost in it: until then a loss changed nothing that is heard. |
| `27`     | A source's effect tails ended by a Bounce (SEG-64): `LE_PLOG_TRACK_TAILS_CUT` (360) names a track whose every effect tail ends at this frame. A Bounce rendered with Wrap tails puts the sources' tails on the start of its result, so clearing a source ends its own. In an older file, and to an older reader, the source's stem lets that tail ring out over the result, which carries it too. |
| `28`     | The track the player hears inputs through (SEG-125): `LE_PLOG_LIVE_TRACK` (337, `live_log`) names it, with the inputs, at the arm and at every change. A capture that arms with none logs none then. A version-27 file has none: every input was on its ordinary path. |
| `29`     | Where a take began (SEG-276): `LE_PLOG_RECORD_END` (301) carries, after the take id, `lead` and `start`: a take over an existing loop captured its first frame `lead` frames before the entry's frame, at position `start` of the loop. `lead` is 0 for a take that defined the loop. A capture armed inside a take has no `LE_PLOG_RECORD_START` for it, so without them a reader cannot place the take, nor the overdub that what was played past its length becomes, in the stem. An older file holds 0 in both, and a reader falls back on the `LE_PLOG_RECORD_START`. |
| `30`     | A track's own chain, its Track stage (SEG-362): its changes are logged under the codes of a lane's chain, 20, 21, 306, 310, 311 and 335, with lane -1 (255 in 335's byte). An older file has none of them, though pedals of the whole track may have been pressed: its heard stem plays that chain as the arm found it. |
| `31`     | An input's own chain, and when it was heard (SEG-349): the chain's changes are logged under the codes of a lane's chain, 20, 21, 306, 310, 311 and 335, with lane -2 (254 in 335's byte) and `channel` = the input, a recipe's among them. The codes 31, 32, 307, 312 and 313 that held them are no longer written. `LE_PLOG_INPUT_HEARD` (338, `input_log`) says when a captured input's chain runs and the gain it is heard at, and its volume (34) and pan (64) are logged at capture frame 0. An older file has none of a recipe's changes of an input, so a pedal put in, taken out or moved in it is not known. |

Neither reader in this repo (`perf_render.c`'s `le_pr_load_log`, the Dart
`EventLogReader`) gates on the field — both check the magic and skip these four
bytes — and that is deliberate: a capture already on disk still parses rather
than being refused, and the version-4 facts are simply absent (not misread) in
an older file. The field exists so a reader *can* tell the vocabularies apart,
because the absence of a code in a file is otherwise indistinguishable from a
writer that never knew about it.

`TakeTimelineReader` (`packages/daw_export`) does tell them apart: it reads no
entry of a log newer than its `newestLogVersion`, and no loops from one before
version 14, and says why.

### Entry (28 bytes each, one per logged event)

| Offset | Size | Field   | Notes                                              |
|--------|------|---------|------------------------------------------------------|
| 0      | 8    | frame   | `uint64`, frames elapsed since arm (same epoch as `performance.json`'s `capture_frames` and the PCM files) |
| 8      | 4    | code    | `int32`, one of the codes in the table below          |
| 12     | 16   | payload | raw union bytes; interpretation keyed on `code`, see below |

Every field is written via explicit fixed-width `fwrite` calls
(`perf_drain.c`'s `le_pd_write_events_header` / `le_pd_write_log_entry`)
rather than one `fwrite` of `sizeof(le_perf_log_entry)` — that in-memory
struct is actually 32 bytes (its `uint64_t frame` gives it 8-byte alignment,
padding 4 trailing bytes onto the 28 bytes of real content), so a naive dump
would write 4 bytes of uninitialised garbage per entry. Writing exactly 28
bytes across three `memcpy`s sidesteps that trailing pad; a portable reader
only needs to know the two fixed record sizes above.

### Two independent streams, not one global timeline

Every entry is produced by one of two single-producer rings:

- **`log_ring`** (audio thread producer): the audited `LE_CMD_*` commands
  below, plus the four transport facts, tagged at the exact frame they were
  applied.
- **`log_ctrl_ring`** (control thread producer): the handful of direct-atomic
  setters that bypass the command ring entirely (FX/monitor params, the
  limiter, overdub feedback) plus the common in-track undo/redo swap, tagged
  with a snapshot of the elapsed-frame counter at the moment the setter ran
  (accurate within one buffer).

Each drain cycle appends `log_ring`'s backlog, then `log_ctrl_ring`'s. Within
a single stream, `frame` never goes back by more than one audio block.
**Across the two streams, entries are not globally frame-sorted** — a
control-side param change and an audio-thread command from the same ~250ms interval can appear
in either order in the file. A reader that needs one merged, time-ordered
timeline must sort all entries by `frame` before use (a stable sort keeps
same-frame entries in file order, which is the best tie-break available
without finer-grained timestamps). Splitting into two rings by producer
thread is what keeps each one single-producer/single-consumer with no new
synchronization primitive — see `perf_log_ring.h`.

## The audited command table

Every `LE_CMD_*` the audio thread applies (`engine_process.c`'s
`apply_command`) was audited for whether it affects audibility. The logged
subset reuses `le_command`'s own code and union arm verbatim — the `payload`
bytes are that command's union, unchanged, so a reader already familiar with
`segno_engine_api.h`'s command-arm documentation can interpret them directly.

| Code (from `segno_engine_api.h`)   | Value | Arm         | Logged? | Why |
|--------------------------------------|-------|-------------|---------|-----|
| `LE_CMD_MEASURE_LATENCY`              | 1     | —           | No      | Device-calibration workflow, not a performance action |
| `LE_CMD_RECORD`                       | 2     | generic     | Yes     | Explicitly required (record/play/stop). Also logged without a press when an external clock's Start or Continue ends a first take at once, with no seam or bar line to wait for (#1228 Part 6): just before that take's `LE_PLOG_LOOP_LENGTH_LOCKED` and `LE_PLOG_RECORD_END`, on the same frame. As with a press, the take is heard from that frame. |
| `LE_CMD_STOP`                         | 3     | generic     | Yes     | ” |
| `LE_CMD_PLAY`                         | 4     | generic     | Yes     | ” |
| `LE_CMD_CLEAR`                        | 5     | generic     | Yes     | Erases a track: audible |
| `LE_CMD_UNDO`                         | 6     | —           | No*     | Never posted to the ring (control-thread swap) — see `LE_PLOG_UNDO` below |
| `LE_CMD_SET_VOLUME`                   | 7     | generic     | Yes     | Track volume |
| `LE_CMD_SET_MUTE`                     | 8     | generic     | Yes     | Track mute |
| `LE_CMD_SET_RECORD_OFFSET`            | 13    | generic     | No      | Calibration/config value, not changed mid-performance |
| `LE_CMD_SET_INPUT_MASK`               | 14    | trackmask   | Yes     | Track record-source routing |
| `LE_CMD_SET_OUTPUT_MASK`              | 15    | trackmask   | Yes     | Track playback routing |
| `LE_CMD_ARM`                          | 16    | —           | No      | Scheduling intent only — the eventual fire is `LE_PLOG_RECORD_START` |
| `LE_CMD_DISARM`                       | 17    | —           | No      | Cancels an intent that was never logged |
| `LE_CMD_SET_LANE_FX`                  | 20    | fx          | Yes     | FX type change |
| `LE_CMD_SET_LANE_FX_COUNT`            | 21    | fxcount     | Yes     | FX chain length, and its leading Pre entries (`pre_count`). A lane recipe logs one too (from version 22) |
| `LE_CMD_COMMIT_SESSION`               | 23    | —           | No*     | Logged as `LE_PLOG_LOOP_LENGTH_LOCKED` (the semantic fact, not a raw copy) |
| `LE_CMD_SET_LANE_INPUT`               | 26    | lanei       | Yes     | Lane record-source routing |
| `LE_CMD_SET_LANE_OUTPUT`              | 27    | lanei       | Yes     | Lane playback routing |
| `LE_CMD_SET_LANE_VOLUME`              | 28    | lanef       | Yes     | Lane volume |
| `LE_CMD_SET_LANE_MUTE`                | 29    | lanef       | Yes     | Lane mute |
| `LE_CMD_SET_MONITOR_INPUT`            | 30    | generic     | Yes     | Monitor enable |
| `LE_CMD_SET_MONITOR_INPUT_FX`         | 31    | fx          | As 20   | Logged as `LE_CMD_SET_LANE_FX` with lane -2, the input's own chain (from version 31; raw before) |
| `LE_CMD_SET_MONITOR_INPUT_FX_COUNT`   | 32    | fxcount     | As 21   | Logged as `LE_CMD_SET_LANE_FX_COUNT` with lane -2 (from version 31; raw before) |
| `LE_CMD_SET_MONITOR_INPUT_OUTPUT`     | 33    | trackmask   | Yes     | Monitor playback routing |
| `LE_CMD_SET_MONITOR_INPUT_VOLUME`     | 34    | generic     | Yes     | Monitor volume. Also logged for every captured input at `PERF_ARM` (from version 31) |
| `LE_CMD_SET_MONITOR_INPUT_MUTE`       | 35    | generic     | Yes     | Monitor mute |
| `LE_CMD_SET_MASTER_GAIN`              | 36    | generic     | Yes     | Explicitly required |
| `LE_CMD_SET_OUTPUT_ENABLED`           | 37    | generic     | Yes     | Structural output gate |
| `LE_CMD_DUB_SHADOW`                   | 38    | —           | No      | Internal shadow-pool bookkeeping, not itself an audible change |
| `LE_CMD_UNDO_TO_EMPTY`                | 39    | generic     | Yes     | From version 6 (#1143): logged raw at its exact apply frame (`arg_i` = channel), in addition to the semantic `LE_PLOG_UNDO`, following the raw-command-plus-transport-fact convention below. The offline renderer appends silence from this frame, as it does for `LE_CMD_CLEAR`. Also logged for the cancelled take of `LE_CMD_CANCEL_TAKE`, which empties the track through the same body |
| `LE_CMD_REDO_FROM_EMPTY`              | 40    | —           | No*     | Logged as `LE_PLOG_REDO` (the from-EMPTY edge case) |
| `LE_CMD_PERF_ARM` / `LE_CMD_PERF_DISARM` | 41/42 | —        | No      | Meta — arming/disarming the session isn't part of what it captures |
| `LE_CMD_SET_ONE_SHOT`                 | 47    | —           | No      | The setter changes no output at the moment it applies. Its audible consequence — the auto-stop at the track's own loop wrap (Free/Song, `advance_track_clock_frame`) — logs a **synthetic `LE_CMD_STOP`** (`arg_i` = channel) at the exact wrap frame (#420), so a replay stops the track where a listener heard it stop. No `LE_PLOG_RECORD_END` accompanies a wrap mid-overdub, matching a manual Stop on an OVERDUBBING track — `RECORD_END` means "left RECORDING", and the dub pass's end is logged by its `LE_PLOG_LAYER_RETIRED`. |
| `LE_CMD_SET_TRACK_FX`                 | 49    | fx          | As 20   | Logged as `LE_CMD_SET_LANE_FX` with lane -1, the track's own chain (version 30) |
| `LE_CMD_SET_TRACK_FX_COUNT`           | 50    | fxcount     | As 21   | Logged as `LE_CMD_SET_LANE_FX_COUNT` with lane -1 (version 30) |
| 51, 52 — *retired*                    | 51/52 | —           | —       | The Master insert family; slice 3b made the Master insert output bus 0's chain, so these were deleted and the codes left unallocated |
| `LE_CMD_FINALIZE_TAKE`                | 56    | —           | No      | The `ARM`/`DISARM` rationale from the other side: finalize *intent*, and the transport fact it causes is what's logged — `LE_PLOG_RECORD_END` from the finalize it triggers, or `LE_PLOG_RECORD_ABORT` (unpaired, header version 3) when it cancels a count-in. A refused/no-op apply logs nothing: nothing audible happened. |
| `LE_CMD_RESTORE_TEMPO`               | 58    | generic     | No      | Restores the tempo/grid owner; no direct change to the recorded sample stream |
| `LE_CMD_SET_ONE_SHOT_MASK`           | 59    | generic     | No      | Sets Once for a complete track mask; the actual end logs the same synthetic Stop as single-track Once |
| `LE_CMD_SET_AUTO_RECORD`             | 60    | generic     | No      | Selects sound-triggered start and cancels incompatible count-in; the actual capture start remains a transport fact |
| `LE_CMD_SET_LENGTH_PRESETS`          | 61    | presets     | No      | Atomic future length settings; subsequent capture facts describe the result |
| `LE_CMD_SET_LANE_COUNT`               | 74    | lanei       | Yes     | From version 17 (#1824): the lanes a track mixes, logged when the count applies (through `LE_CMD_SET_LANE_COUNT` or `LE_CMD_SET_MIX`) and for every track at `PERF_ARM`, with `lanei.value` the count and `lanei.lane` 0 |
| `LE_CMD_SET_LANE_PAN`                 | 62    | lanef       | Yes     | Lane pan (slice 3): the lane's recorded image plus the track's pan, as the engine holds it |
| `LE_CMD_SET_TRACK_SOLO`               | 63    | generic     | Yes     | Track solo: an audibility gate, like mute — the offline render and the DAW export honour it |
| `LE_CMD_SET_MONITOR_INPUT_PAN`        | 64    | lanef       | Yes     | Monitor pan (slice 3); the monitor tap is already post-pan, so the logged value is what was heard. Also logged for every captured input at `PERF_ARM` (from version 31) |
| `LE_CMD_SET_OUTPUT_LEVEL`             | 67    | lanef       | Yes     | Output destination level (slice 3b). The capture tap is BEFORE it by default, so it changes nothing a default take contains; a Follow output take is captured after it, and `le_pr_render_master` replays it (filtered on the take's captured destination) so the render matches |
| `LE_CMD_SET_OUTPUT_MUTE`              | 68    | lanef       | Yes     | Output destination mute — same rule as 67 |
| `LE_CMD_SET_OUTPUT_MONO`              | 69    | lanef       | Yes     | Output destination Stereo/Mono. Hardware output format; excluded from the performance capture policies |
| `LE_CMD_SET_OUTPUT_BALANCE`           | 70    | lanef       | Yes     | Output destination balance — same as 69 |
| `LE_CMD_SET_OUTPUT_FX`                | 71    | fx          | Yes     | Captured destination output-chain entry type; replay filters on the frozen destination. `fx.lane` 1 marks an entry a recipe kept in place (same identity and type, its DSP state goes on); 0 renews the slot (state reset, delay rings cleared through the enable edge) |
| `LE_CMD_SET_OUTPUT_FX_COUNT`          | 72    | fxcount     | Yes     | Captured destination output-chain length |
| `LE_CMD_CUT_SOUND`                    | 73    | —           | Yes     | Stop recorded sources and clear existing effect tails and the current click pulse. Every stopped track also logs a synthetic `LE_CMD_STOP`. Replay handles Cut itself to clear delay memory and keep sources silent until explicit Play or a new recording start; a finalizing `RECORD_END` does not restart them. Live monitoring and future click preferences remain unchanged |

Atomic mix transactions (`LE_CMD_SET_MIX`, 65) are not stored as raw
commands in this format: their bounded payload exceeds the sixteen-byte event
payload. Successful application emits the addressed volume, pan, Solo and output-control
primitive events at the same frame. Refused transactions emit none of them.
The recording-image wrapper (`LE_CMD_RECORD_IMAGE`, 66) likewise uses existing
recording transport facts and applied lane-image events rather than serializing
its larger command payload. The checked per-track requests with a callback
receipt — `LE_CMD_FADE` (81), `LE_CMD_RESET_TRANSFORMS` (82),
`LE_CMD_REVERSE` (83), `LE_CMD_SET_LENGTH` (84), `LE_CMD_SET_SPEED` (85), `LE_CMD_TRANSPOSE` (86) and
`LE_CMD_TRANSPOSE_BYPASS` (87) — are not stored raw either
(`le_log_extract` refuses them): a refused request changed nothing, and an
accepted one logs the primitive fact the callback applied (`LE_PLOG_FADE` 321,
`LE_PLOG_REVERSE` 324, `LE_PLOG_SPEED` 327, `LE_PLOG_TRANSPOSE` 328, `LE_PLOG_LENGTH` 326). The
Follow tempo setting, `LE_CMD_SET_FOLLOW_TEMPO` (120), is refused the same
way and logs `LE_PLOG_HEAD_SPAN` 329 for every track whose span it moves; a
retiming tempo change logs `LE_PLOG_RETIME` 330. The Pitch setting, `LE_CMD_SET_PITCH_MODE` (121), is
refused raw too; what it changes reaches the log as the 331 and 328 of the
swap it causes. Quantize (SEG-306), `LE_CMD_SET_LOOP_QUANTIZE` (148) and
`LE_CMD_LOOP_QUANTIZE_BYPASS` (149), is refused raw and logs nothing yet, so a
replay plays the loop as recorded. Input capture trim is already present in captured
PCM and is not applied a second time by replay.

The tuner's commands are not logged at all: `LE_CMD_SET_TUNER_INPUT` (53)
changes no output, and `LE_CMD_SET_TUNER_MUTE` (132, #1229) silences the
live monitors of the inputs being tuned without touching any recorded
material. A captured monitor stem already holds that silence, exactly as
heard, through the same path a monitor mute takes, so replay has nothing to
apply.

Clear tempo, `LE_CMD_CLEAR_TEMPO` (142, #1653), is not logged either, like
`LE_CMD_RESTORE_TEMPO`: it changes no recorded material, and the engine
applies it only while the tempo lock is open. The effect chains' musical
time it moves reaches the log as the next `LE_PLOG_FX_TEMPO` anchor.

Reading the loop as half or twice its bars, `LE_CMD_SCALE_LOOP_BARS` (146,
#1936), is not logged for the same reason: the audio and its length stay as
they are, and only the derived tempo and bar count move. The beat analysis
that does the same when a free first take closes is not a command and is not
logged either.

Recording images retain source balance and position separately from live
lane level and track pan. The volume/pan events contain their effective
composition at application time, so replay does not apply the image twice.
Arming freezes the source image, not the player's live fader controls.

Track FX parameter/enabled state remains in the arm manifest. Output FX
changes are logged separately: the selected chain is seeded at actual arm,
then output type/count and parameter/enabled events update its reconstruction.
Each output event is filtered by the take's frozen destination. Already captured
master PCM is not sent through that reconstruction a second time.

\* Logged under a different, semantically unified code — see below.

A command that changes output but isn't in this table is a standing
review-checklist item for every future part that touches `apply_command`
(umbrella-plan note).

## Perf-log-only codes (`le_perf_log_code`, `perf_log_ring.h`)

Values below 300 above are audited `LE_CMD_*` codes reused verbatim. These
are new codes with no `LE_CMD_*` equivalent — either transport facts (fired
from inside the audio thread's per-frame loop, so they carry the *exact*
sample-accurate frame rather than a buffer-start approximation) or
control-side-only concepts:

| Code                            | Value | Arm     | Payload                                                   |
|----------------------------------|-------|---------|------------------------------------------------------------|
| `LE_PLOG_RECORD_START`            | 300   | generic | `arg_i` = channel. A track actually began recording — immediate press or a deferred quantized/sound-triggered fire, both logged at the frame it actually happened. |
| `LE_PLOG_RECORD_END`              | 301   | take    | `{channel, take_id, lead, start}` — a track left RECORDING **having captured something** (stop, punch-out, or the record/dub toggle into overdub), and `take_id` is the monotonic per-track id of the take that just finalized (from header version 4; before that the arm was generic and carried only the channel). `lead` and `start` say where a take over an existing loop began (from header version 29, 0 before): its first frame is `lead` frames before this entry's, negative capture frames included, at position `start` of the loop; `lead` 0 is a take that defined the loop. `channel` aliases the generic arm's `arg_i`. The offline renderer matches `take_id` against the disarm manifest's `takeId` to anchor the settled image by identity (#819). A first take (one with its `LE_PLOG_LOOP_LENGTH_LOCKED` at the same frame) is heard from this frame when a Record, Stop or Clear logged there, or another track's `RECORD_START` there, ended it before the frame was mixed, and from the next frame otherwise (SEG-259). A take that captured nothing logs `LE_PLOG_RECORD_ABORT` instead — see 314. In a version-1 file this code carries both meanings. |
| `LE_PLOG_LOOP_LENGTH_LOCKED`      | 302   | lock_log | `{len, position}`: `len` = length in frames (aliases `arg_i`); `position` = the loop position of this frame, from header version 21 (SEG-226): 0 but after a snapped late press, a length edit that re-clocks the loop, or a Free or Song take that ended after this frame was mixed (its seam crossfade or its length preset), where it is `len - 1`: that track's own clock starts on the next frame, at index 0 (SEG-259; a capture made before that fix holds 0 there and its stem plays one frame ahead). The master loop length was (re-)established — the live-record finalize path or `LE_CMD_COMMIT_SESSION`'s session-import path. |
| `LE_PLOG_LAYER_RETIRED`           | 303   | evt     | `{channel, slot, generation, frames}`, mirroring `LE_EVT_LAYER_RETIRED`'s payload. A completed overdub pass retired: on its last write when it ran a whole loop, or once its remainder drained after a punch-out. The retired image is the loop as it was before the pass, so the offline renderer plays it from where the previous pass was first heard, not from this frame (#1808, the manifest's `layers[]` section). |
| `LE_PLOG_UNDO`                    | 304   | generic | `arg_i` = channel. Every undo path — the common in-track swap or the to-EMPTY edge case — logs this one code. |
| `LE_PLOG_REDO`                    | 305   | generic | `arg_i` = channel. Same unification for redo. |
| `LE_PLOG_SET_LANE_FX_PARAM`       | 306   | fx      | `channel`, `lane`, `index` = `(fx_index << 8) \| param`, `type` = the float value bit-cast to `int32` (`f32_to_bits`). Logged by the callback at the frame it first applies the value (the snapshot sees it differ from its last view), not by the setter. A lane recipe logs its own when it lands (from version 22): after each slot's 335, the settings that differ from the type's defaults for a new entry, or from what the slot held for one that stayed; every setting in a lane's first recipe after the arm. |
| `LE_PLOG_SET_MONITOR_FX_PARAM` — *retired* | 307 | fx | Until version 30: 306's packing, `channel` = input index, `lane` = -1. From version 31 a setting of an input is a 306 with lane -2. The number stays taken. |
| `LE_PLOG_SET_LIMITER`             | 308   | generic | `arg_i` = enabled (0/1), `arg_f` = ceiling. |
| `LE_PLOG_SET_OVERDUB_FEEDBACK`    | 309   | generic | `arg_f` = feedback (0..1). |
| `LE_PLOG_SET_LANE_FX_ENABLED`     | 310   | fx      | `channel`, `lane`, `index` = fx slot, `type` = enabled (0/1). Control-side emission (direct-atomic setter, no ring). **Replayed in the lane wet pass** (`perf_render`, filtered on the channel and lane). |
| `LE_PLOG_SET_LANE_FX_CHAIN_ENABLED` | 311 | lanef   | `channel`, `lane`, `value` = enabled (0.0/1.0) — `LE_CMD_SET_LANE_MUTE`'s shape. Control-side emission. **Replayed in the lane wet pass.** |
| `LE_PLOG_SET_MONITOR_FX_ENABLED` — *retired* | 312 | fx | Until version 30: `channel` = input index, `lane` = -1, `index` = fx slot, `type` = enabled (0/1). From version 31 a 310 with lane -2. |
| `LE_PLOG_SET_MONITOR_FX_CHAIN_ENABLED` — *retired* | 313 | generic | Until version 30: `arg_i` = input index, `arg_f` = enabled (0.0/1.0). From version 31 a 311 with lane -2. |
| `LE_PLOG_PERF_ARMED`              | 315   | perf_arm | `{position, master_len, iteration, fx_clock}` (`fx_clock` from version 13: the engine frame of capture frame 0, the FX clock the renderer anchors octaver hops to) — the master loop phase at the exact audio-thread frame `LE_CMD_PERF_ARM` applied (capture frame 0). `master_len` == 0 means the capture armed with no master loop (Free/Song, or from silence), and `position`/`iteration` are then both 0. Exactly one per capture, from header version 4. The offline renderer's arm-image anchor and its no-lock `RECORD_END` phase math read this instead of the race-stale `armSnapshot.clockFrame` the control thread sampled BEFORE lane capture (#262); `iteration` also resolves a multi-loop arm image's sub-cycle (#260). |
| `LE_PLOG_TRANSPORT_HELD`          | 316   | generic | `arg_i` = the clock position the loop clock was pinned FROM. The shared transport became HELD mid-capture — nothing playing/recording/overdubbing, so `advance_transport_frame` pins the clock to position 0 (its all-idle branch). Edge-triggered: logged once when the hold begins, not every held frame. From header version 4. Lets the renderer's phase math see a clock the engine froze rather than running it forward. |
| `LE_PLOG_SET_TRACK_OVERDUB_FEEDBACK` | 317 | generic | `arg_i` = channel, `arg_f` = that track's own overdub feedback (0..1), or a negative value meaning the track follows the global coefficient (309). One per write, from events.log version 4. Written as 317 rather than the next line's number because 315 and 316 were already taken further down the enum. |
| `LE_PLOG_SET_OUTPUT_FX_PARAM` | 318 | fx | `fx.track` = output bus, `fx.lane` = 0, `fx.index` = `(slot << 8) | parameter`, `fx.type` = float32 value bits. Replays only the captured destination. Logged by the callback: an output recipe logs every described parameter of its entries when it lands, and a granular edit at the frame the callback first applies it. |
| `LE_PLOG_SET_OUTPUT_FX_ENABLED` | 319 | fx | `fx.track` = output bus, `fx.index` = slot, `fx.type` = enabled flag. |
| `LE_PLOG_SET_OUTPUT_FX_CHAIN_ENABLED` | 320 | generic | `arg_i` = output bus, `arg_f` = chain enabled flag. |
| `LE_PLOG_REVERSE`                 | 324   | reverse_log | `{channel, reversed, read_index, turn_frames}` — the track's read direction (#1162), from header version 7. An accepted `le_engine_toggle_reverse` / `le_engine_install_reverse` logs `reversed` as it now stands, `read_index` = the exact dry index the callback reads at this frame (continuous across the turn: the same sample a forward read would have produced) and `turn_frames` = the window over which the pre-turn head is still mixed in with the seam's equal-gain law (0 on a loop too short to host it, or on a STOPPED track). Every material reset logs `reversed` 0 with `read_index` -1 (no anchor). A track reversed at `LE_CMD_PERF_ARM` logs its direction and index at capture frame 0; forward is the reader's default. **Replayed in the dry pass**: `perf_render.c` steps a reversed segment's phase -1 per frame from the logged index and mixes the turn. Written as 324 because 321-323 were taken; 325 is reserved for Peel. From header version 8, at a Speed other than 1x the logged `read_index` is the integral part of the callback's index; the renderer keeps its own exact fraction when the integral parts agree (see 327). |
| `LE_PLOG_PEEL`                    | 325   | peel_log | `{channel, slot, previous, generation}` — a Peel succeeded (#1164): `slot` is the pre-pass image now live, `previous` the image filed as the PEEL history entry, `generation` the track's `dub_generation` at the peel. The control-side admission record, like 304/305. The image the callback actually mixes is named by its own 322, which the Peel stages at admission exactly as a layer Undo does; **322 is the authoritative image name**. `generation` is informational only: the engine keeps no per-entry retire generation, so after a Clear/restore cycle it differs from the generation the peeled layer was staged with and does not bind to the staged layer key. Undo and Redo of a peel log 304/305. From header version 7. |
| `LE_PLOG_LENGTH`                  | 326   | length_log | `{channel, slot, len, image_id}` — a length edit or its Undo/Redo applied (#1168): `slot` is the pool slot the callback made live, `len` its length in frames, `image_id` the immutable image staged at admission (0 when none could be staged). The callback's 322 at the same frame names the same image; the edit itself rides `LE_CMD_SET_LENGTH` (84), which is never stored raw. Undo and Redo also log 304/305. From header version 10 (8 and 9 are Speed and Transpose, #1179). |
| `LE_PLOG_SPEED`                   | 327   | speed_log   | `{channel; uint8 numer, denom; uint16 turn_frames; uint32 index_lo, index_hi}` — a track's read rate (#1179), from header version 8. `numer/denom` is the global Speed (1/2, 1/1, 2/1, 4/1 or 8/1), the track's rate in source frames per song frame; `index_lo \| index_hi << 32` is the exact index the callback reads at this frame in Q32.32; `turn_frames` the window over which the pre-change head is still mixed in with the seam's equal-gain law (0 when the track is not PLAYING or its loop is shorter than two windows). Logged for every track at each accepted change (an empty track has index 0 and only carries the rate forward), and at `LE_CMD_PERF_ARM` for each track not at 1x with `turn_frames` 0. **Replayed in the dry pass**: `perf_render.c` re-anchors the material at the logged index, steps it by the rate, reads it through `engine_read_head.h` as the callback does and mixes the turn. A material reset leaves the rate unchanged (Speed is global) and, for a track not at 1x, logs 327 with the reset index after its 324. After every 322 or 323 a PLAYING track logs while its head reads off whole samples, a 327 at the same frame carries the exact index the integral phase lost, so the renderer re-anchors exactly when material returns (Clear Undo) or resumes. A change inside a turn window still mixing keeps that window and the head it fades out (the logged `turn_frames` is the window's), and the renderer carries it over; at an integral rate (Normal, 2x, 4x, 8x) the new head lands on a whole sample, which is the index logged. When the last track becomes empty Speed returns to 1x and every track logs 327 at 1/1. |
| `LE_PLOG_TRANSPOSE`               | 328   | transpose_log | `{channel; int8 stored, effective; uint16 turn_frames; uint32 index_lo, index_hi}` — what a track sounds (#1179 Part 3a), from header version 9. `stored` is the track's Transpose pitch (-12..12), `effective` the pitch actually sounding: 0 while its render is pending, refused for the cache budget, or bypassed. `index_lo \| index_hi << 32` is the exact index at the swap in Q32.32, `turn_frames` the equal-power window over which the previous source keeps sounding (0 when the track is not PLAYING or its loop is shorter than two windows). **Replayed in the dry pass**: `perf_render.c` renders each lane's image with `le_stretch_render_loop` at the logged pitch (the cache worker's preset, seed and 20 ms loop fold, `engine_cache.h`) and reads it from the logged index; `effective` 0 reads the image itself. Pitch dies with the material (a Clear Undo returns the take at 0). |
| `LE_PLOG_HEAD_SPAN`               | 329   | span_log | `{int16 channel; uint16 turn_frames; int32 play_len; uint32 index_lo, index_hi}` — the span a track's take plays over (#1179 Part 4a), from header version 11: logged for every following track at a retime, at a Follow setting change that moves a span, when a take of another span returns or a reset returns to its own, and at `PERF_ARM` for a track playing over another span. `play_len` 0 is the take's own length. The head's rate is speed x take length / `play_len` (`le_head_rate`, `engine_read_head.h`); `index_lo \| index_hi << 32` is the exact index the change continues from and `turn_frames` the window still mixing. **Replayed in the dry pass.** |
| `LE_PLOG_RETIME`                  | 330   | retime_log | `{float bpm; int32 length, position, bars}` — a song-tempo change that retimed the shared clock with content (#1179 Part 4a): the new tempo, the master length (the recorded length scaled by recorded / new tempo, rounded to whole Sync divisions) and the position the clock continues from; bars are kept. The renderer's master-phase anchor for a later take continues from it. |
| `LE_PLOG_SOURCE_LEN`              | 331   | lanei | `{channel, bridge, out_len}` — the length of the render a track sounds (#1179 Part 4a-ii), from header version 12, logged just before every 328 (and with it at `PERF_ARM`): 0 for the take itself or a render of the take's own length, otherwise a stretch render's length (Pitch Unchanged across a retime). From version 15 `bridge` is 1 when that source plays through the pitch bridge (#1675) until the stretch render lands, 0 otherwise. **Replayed in the dry pass**: the next 328 renders the image to that length with `le_stretch_render_loop` and reads it with the index mapped by `out_len / take length` (`le_head_read_scaled`, `engine_read_head.h`). |
| `LE_PLOG_FX_TEMPO`                | 332   | fx_tempo_log | `{beat_lo, beat_hi, qpf, num, den}` — the effect chains' musical time from this frame (#887 part 10), from header version 14: the beat in quarter notes (a double's bits), the quarter notes a frame advances (120 BPM while no tempo is set; a loop's grid rate while it has one) and the time signature. Logged at every anchor (a loop top, a tempo or signature change) and once at `PERF_ARM`. **Replayed in both wet passes**: the renderer's chains read the beat from the latest one. |
| `LE_PLOG_HEARD_SOURCE`            | 333   | lanei   | `{channel, lane, value}` — from header version 16 (#1713): what a lane that holds a heard image plays from this frame (a block's first): 1 its image, 0 its clean take through its chain, 2 its clean take because its source render cannot play the image yet. Logged at each such lane's first block after `PERF_ARM` and at every change. **Replayed in the wet pass** of the lane it names. |
| `LE_PLOG_FX_CHORDS`               | 334   | generic | `arg_i` = the chord of each of the Harmonizer's five sources from this frame, 6 bits each from the lowest: device inputs 1 to 4, then MIDI. A chord is 3 x root (0 = A) + 0 major, 1 minor, 2 suspended. From header version 19 (SEG-85). |
| `LE_PLOG_LANE_FX_ENTRY`           | 335   | fx_entry_log | `{uint8 channel, lane, index, flags; uint8 in_mode, out_mode, type, rack; float placement, level}` — from header version 22 (SEG-199): a lane recipe landed, and slot `index` holds this entry from this frame. `flags`: 1 the entry is on; 2 it is new in the slot (another identity or type), so the slot's settings go to the type's defaults and its DSP state is reset; 4 a new entry ramps in from bypass (without it, it plays at full from its first frame); 8 the chain is on. A 310 or 311 behind a recipe on its own frame was pressed before it (the control thread's ring is written after the callback's) and is ignored. Without 2 the slot's state goes on, unless the reader holds another type there: the entry then landed between the arm snapshot and the arm, and starts here. `in_mode` is 0 stereo, 1 left, 2 right, 3 mono; `out_mode` 0 stereo, 1 mono; `rack` the `le_fx_rack_edge` bits; `placement` -1 to 1; `level` the entry's gain. At one frame a recipe logs, in order: the chain's switch (311), its length and Pre run (21), a 335 for every slot of the chain, each followed by the settings that moved (306), then a 335 with type 0 for every slot that left the chain. **Replayed in the lane wet pass.** |
| `LE_PLOG_TRACK_GATE`              | 336   | gate_log   | `{uint8 channel, tail; uint16 pad; float gain; uint32 index_lo, index_hi}` — from header version 23 (SEG-70), at capture frame 0 for every track that is not empty: `tail` 0 is its play gain and the image index it read last; `tail` 1, only while a Stop's fade-out sounds, that fade's gain and its last index (Q32.32, as 327's). The fades step on from these on capture frame 0. A Stop's fade reads one frame's step on from its index, at the rate, direction and source the track has then, so a 324, 327, 328 or 329 inside the fade moves it; it mixes no turn. A track with none starts at its gate. **Replayed in the dry pass.** |
| `LE_PLOG_LIVE_TRACK`              | 337   | live_log   | `{int32 track; uint32 pad; uint32 inputs_lo, inputs_hi}` — from header version 28 (SEG-125): from this frame the player hears the inputs whose bits are set (bit `n` for input `n`, instruments from bit 32) through `track`'s own Track stage chain, at the lane's level and pan, instead of on their ordinary path. `track` is -1, with no input, when every input is on its ordinary path. One track at a time. Logged at capture frame 0 when a track is heard then, and at every change of the track or the inputs, whatever caused it: a take, a selection, a mode, a routing change. The two paths crossfade over 10 ms from the frame; an input the engine opens for a take starts at once, and one it closes fades out where it was. Only the captured master can hold this sound, as far as the lane plays to the output pair the capture records; on other outputs alone it is in no file. `input-<n>` is taken before it and is the input on its ordinary path throughout. **Not replayed**: a stem holds no live input. |
| `LE_PLOG_INPUT_HEARD`             | 338   | input_log  | `{uint8 input, flags; uint16 pad; float gain}` — from header version 31 (SEG-349): how a captured input is heard from this frame. `flags`: 1 its chain runs, 2 the chain starts from bypass (its slots ramp in as after a press of their switches), 4 it is open. The gain after the chain is `gain` on this frame and then moves a step each frame, to 1 when it is open and to 0 when it is not (`le_gate_step`, 10 ms from one to the other). It holds the input's switch, its mute, the tuner's mute and the While recording gate, not its volume (34) and pan (64). A chain that does not run keeps its echoes and goes on with them, unless flag 2 is set. An input is silent, and its chain does not run, until its first one; of several at one frame the last one stands. Logged when either stops going on as the last one said. **Replayed when an input is remade** (`le_perf_remake_begin`): its raw recording through the chain, times volume, pan and this gain, is its recording as heard. |
| `LE_PLOG_CLOCK_TRANSPORT`         | 348   | clock_transport_log | `{int32 status; uint32 tracks; int32 position, length}` — from header version 25 (#1228 Part 4): an external clock's Start (`status` 0xFA), Continue (0xFB) or Stop (0xFC) applied. `tracks` are the tracks a Start or Continue plays from this frame, and for a Stop the tracks a Continue would play (a repeated Stop logs the same set). `position` and `length` are the shared clock's after it (0 and 0 with no shared loop, as in Free and Song). A Start or Continue is logged when it moves the loops, not when its byte arrives. A track it starts from stopped logs its own Play (4), one a Stop stops its own Stop (3), and one that was playing and starts again from the top a `LE_PLOG_HEAD_SPAN`. **Replayed in the dry pass** as the renderer's master-phase anchor for a later take, which continues from `position` after a Start or Continue. |
| `LE_PLOG_CLOCK_LOST`              | 350   | clock_lost_log      | `{int32 policy; uint32 takes, stopped, cut_frames}` — from header version 26 (#1228 Part 5): the external clock was lost while Synced. `policy` is what the player chose for the loops: 0 they play on at the last tempo, 1 they stop. `takes` are the tracks that were recording or overdubbing, `stopped` the tracks that were playing or overdubbing and stopped with policy 1 (0 with policy 0), and `cut_frames` the frames at the ends of the takes that no length could hold. Logged after what the loss did: a Stop (3) for each track it ended or stopped. A first take that runs on to its bar line ends there, later. Informational: the renderer follows those entries, and the shared clock goes on. |
| `LE_PLOG_CLOCK_SLIP`              | 349   | clock_slip_log | `{int16 slip; uint16 turn_frames; int32 position, length; uint32 turned}` — from header version 20 (#1228 Part 3a): under an external MIDI clock the shared clock moved `slip` frames (at most 2 ms, either way) at a loop top to correct crystal drift, and now stands at `position` of `length`. Every track whose bit is set in `turned` was PLAYING and re-anchored `slip` song frames on at its head's rate and direction, the old head mixed out with the seam's equal-gain law over `turn_frames` (the seam window, `sample_rate / 100`; none on a loop shorter than two windows; a window still mixing carried). Stopped tracks were not turned: their next Play logs its phase as usual. **Replayed in the dry pass**, and the renderer's master-phase anchor for a later take continues from `position`, as after a `LE_PLOG_RETIME`. |
| `LE_PLOG_TRACK_TAILS_CUT`         | 360   | generic | `arg_i` = channel — from header version 27 (SEG-64): every effect tail of the track ends at this frame, its settings and switches kept, just before the `LE_CMD_CLEAR` of a source a Bounce with Wrap tails cleared. **Replayed in the wet pass** of every lane of the track. |
| `LE_PLOG_RECORD_ABORT`            | 314   | generic | `arg_i` = channel. A take died having captured **nothing**: it left RECORDING void (armed and stopped on the loop top, so the track goes back to EMPTY) — or, from header version 3, a count-in was cancelled by `LE_CMD_FINALIZE_TAKE` (#405), in which case `arg_i` is the counting channel and no `RECORD_START` ever preceded it (the ABORT is unpaired). An aborted take is not a take: it produced no content and has no settled image of its own, and a reader must not treat it as a finalize. Its own code rather than a `RECORD_END` (301) because the offline renderer anchors its disarm image off `RECORD_END` (#264); an abort never bumps a track's settled take id, so from header version 4 it also could never match a `takeId` even if it were a 301 — but keeping it a distinct code is the load-bearing guarantee. Present from header version 2 on. |

The replayed lane chain seeds all enable bits to 1 at arm: the arm manifest
carries no arm-time enabled state until part 3 of the FX-v3 epic adds it (a
pre-arm disable is invisible to the offline render until then).

Ordering caveat (same accepted tolerance class as the control-side param
events): enable flips are stamped with the control thread's buffer-base
`a_perf_frames` snapshot, while `LE_CMD_SET_LANE_FX`/`_FX_COUNT` are stamped
at audio-thread apply time — so an enable flip and a type/count change issued
within the same buffer can sort into the opposite order from the live engine,
and the replay's D-ENSEED re-seed then lands on the other side of the flip.
Bounded by one buffer. (Lane and output FX parameters no longer carry such a
skew: the callback logs them at the frame it applies them.)

### Why record start/end are separate from the raw `LE_CMD_RECORD`/`LE_CMD_STOP` entries

Both the raw command *and* the transport fact are logged, deliberately: the
raw command captures "the user pressed record/stop this buffer"; the
transport fact captures "a track's RECORDING state actually changed, at this
exact frame." These usually coincide, but not always — a quantized
(loop-top) or sound-activated arm logs `LE_CMD_ARM` as *intent* (not logged;
see the table), and the actual `LE_PLOG_RECORD_START` fires later, at the
loop boundary or the input-level crossing, sample-accurately from inside the
per-frame loop. Likewise a deferred seam-crossfade finalize
(`request_master_finalize`) can push `LE_PLOG_RECORD_END` several frames
after the `LE_CMD_STOP` that requested it. A downstream consumer that only
needs "when did recording actually start/stop" should read the transport
facts, not try to infer them from the raw commands.

A consumer pairing those facts into takes must not assume every
`RECORD_START` is terminated by a `RECORD_END`: an aborted take — armed,
then stopped having captured nothing — terminates with `LE_PLOG_RECORD_ABORT`
(314) instead. A `START`↔`ABORT` pair is not a take and delimits no region —
it produced no content and has no settled image — so pair it only to close
the `START` and then discard it; never render it, and never let it consume
the audio belonging to a later real take on the same channel.
(In a version-1 file the abort was logged as `RECORD_END`, so this pairing
rule is only available from header version 2 on — see the version table.)
From header version 3, an `ABORT` may also arrive with **no open `START` at
all** — a count-in cancelled before its downbeat (`LE_CMD_FINALIZE_TAKE`,
#405). An unpaired `ABORT` closes nothing and must simply be skipped.

## Frame-tagging semantics

- Entries from `log_ring` (audio-thread-applied commands) are tagged with the
  elapsed-frame count at the **start of the buffer** the command was applied
  in (`apply_command` runs once per `le_engine_process` call, before the
  per-frame loop) — this is as fine-grained as a ring-applied command can be,
  since the engine only ever applies commands at buffer boundaries.
- Transport facts fired from *inside* the per-frame loop (record start/end,
  loop length locked via the live-record path, layer retired) carry the
  exact sample index within that buffer — genuinely sample-accurate.
- Entries from `log_ctrl_ring` (control-thread direct-atomic setters) are
  tagged with a plain `atomic_load` snapshot of the elapsed-frame counter at
  the moment the setter ran — accurate within one buffer, the documented
  tolerance for parameter changes (`docs/plan/.../part-3-plan.md`).

## Crash / abrupt-stop consistency

`events.log` is append-only and flushed every drain cycle (~250ms), the same
cadence as the PCM files. A crash or kill mid-capture leaves every entry
written before the last flush intact and parseable — there is no
finalization step for this file (unlike `performance.json`'s `finalized`
flag), since an append-only log has no "torn" state to guard against beyond
a possibly-incomplete final entry, which a reader detects by simply running
out of bytes mid-record (fewer than 28 bytes remaining) and discarding it.

A take that ends at a dropped frame (`"stopped_early": "slow_storage"` in
`performance.json`, #1198) holds no entry past that frame, the frame its
audio ends at, however the drain cycles fell (#1549). The drain writes an
entry only once it has counted every block before the entry's frame, so it has
seen any drop before it. Other early stops do not cap the log this exactly:
after a `reserve_reached` stop the cycle that found the reserve may already
have written entries past it, and a `disk_full` stop writes whatever its last
pass can.

### Callback-applied source images (codes 322–323)

`322` (`LE_PLOG_SOURCE_APPLIED`) names the immutable image that became a
channel's live source at this exact mixer frame; `323`
(`LE_PLOG_SOURCE_TRANSPORT`) updates only that image's playback state or
discontinuous phase. Both carry four 32-bit fields: signed channel, unsigned
image ID, signed `LE_TRACK_PLAYING`/`LE_TRACK_STOPPED` state, and signed
first-sample image index. From version 6 every callback-applied history
transition is admitted the same way (#1143): the control thread stages a copy
of the target slot and records its id for that slot BEFORE publishing the slot
live, and the callback logs the entry for whichever slot it first mixes
PLAYING or STOPPED. A Clear Undo, a layer Undo, a layer Redo and a Redo from
empty therefore each produce one `322`; a channel may carry several per
capture, and a reader switches images on each. Several admissions before one
callback (Undo, Undo, Redo in one block) produce exactly one `322`, for the
slot actually mixed, with that slot's latest id; the intermediate images are
listed but unreferenced, and a swap back to the slot already mixed produces no
fact. The callback publishes these at the existing mixer coordinate boundary;
generic Undo `304`/Redo `305` remain the control-side admission records. Fade
`321` supplies the independent stationary coefficient. The fixed event payload
is unchanged.

Native `layers` entries distinguish ordinary overdub (`kind: 0`, `restore_id: 0`)
from callback-applied source images (`kind: 1`, nonzero `restore_id`),
whichever history operation admitted them, and from played images (`kind: 2`,
`restore_id: 0`): what the track played until an operation replaced it (SEG-50).
Image files are named `restore-<channel>-<restore_id>.pcm` and
`played-<channel>-<frame>-<slot>.pcm`, interleaved across their declared active
lanes. IDs never repeat within a capture; exhaustion marks capture incomplete.
Each admission writes `len × lanes × 4` bytes to disk (a 30 s stereo-lane loop
is about 11.5 MB per press), on a thread of their own and from the engine's
memory, which the image keeps until its file is complete (SEG-327). Where an
overdub has written over the loop meanwhile, the audio comes from the undo layer
that the overdub saved it to. What is not written yet is copied only before a
change that saves no such layer. An entry is listed once its file is complete.
The manifest is bounded (`LE_LAYER_STAGING_RING_CAPACITY` entries per capture).
Once it is full the drain drops later images instead of writing them,
reports the count as `"layers_dropped": N` (omitted while zero) and keeps
capturing master and monitors. A retired image the callback could not hand to
the staging ring is reported the same way, as `"layer_overruns": N`. A stem
whose logged retire (`LAYER_RETIRED`) or restoration has no manifest entry fails
to render instead of replaying the previous image, whether or not either count
is present. Disarm and a device change stage the retires still queued before the
drain stops. Log entries lost to a full log ring are reported as
`"log_overruns": N`, and every stem of that capture fails.

A played image is staged on the control thread before a Clear, an Undo or Redo,
a Peel, a length edit or a Bounce into the track, when the bundle does not hold
the live content yet: a take or a last pass finished in this capture. A device
change that ends the capture stages the same images before the material is
freed, and a disarm stages those the disarm snapshot could not export yet. A track
still being written has no finished image, so none is staged. A stem that needs
an image no file holds fails: the last finished pass was heard, and the capture
ended or the track was cleared while the next pass was being written.
Existing joined disarm/rearm starts a new namespace. The control thread stages
the retained image before posting Undo, including while a successful arm is
awaiting its callback.

Rendering resolves exact kind/channel/ID and validates complete PCM before
claiming success. Missing material, invalid bounds, duplicate identity and
segment-capacity exhaustion fail the affected stem. STOPPED restored material
is held silent until a callback-applied state/phase event permits playback.
Every lane of the track switches to the image's own lane at the `322` frame
(#1824). The frame is exact for lane 0: the callback names the slot that
lane 0 mixes in that very frame. The control thread publishes lanes `n..1`
before lane 0, so no lane can still mix the previous slot in the fact's
frame, but a lane `k >= 1` may mix the new slot up to one frame before it
(the live pool slot is published per lane, not per track). Nothing logs that
frame, so a lane `k >= 1`'s stem may switch one frame later than the lane
did.

From version 18, `323` with image ID zero and state `PLAYING` or `STOPPED`
is the snapshot source's own transport (#1170): the arm snapshot, or a take
or retired layer recorded in the capture, has no staged image, so its Stop
and Play edges carry image 0. Only the edges are logged; the snapshot
source's phase stays with the arm, record and retire facts. A track stopped
at `PERF_ARM` logs its Stop at capture frame 0, an overdub on a stopped track
logs its Play, and recording otherwise leaves the source sounding, as a
reader plays a finished take. The reader applies the fact to whatever
material the channel sounds at that frame.

An overdub on a staged image continues from it (SEG-50). The `322` is logged
before the pass's first write, at the latest on that frame, and the track is
the snapshot source from there: its Stop and Play carry image 0, and its
retired layers place the passes as they do on a take. The image plays until
the first pass is heard. The last pass's result is the disarm image, or the
played image staged before an operation replaced it.

Code `323` with image ID zero and state EMPTY means provenance was lost: a
slot became live without a staged image (staging refused or the id space
exhausted, a session import during capture), a new recording started to
write an image-sourced slot, or, while an overdub's pass had not retired yet, the
track started playing again, turned, was moved to another place or rate, or was
overdubbed again (SEG-50): live reads that pass at once, and no fact says where it ends.
What a take plays past its length (SEG-276) is such a pass until it retires.
It is logged unconditionally on such a slot change, whether the previous
source was an image or the arm snapshot, so the affected stem fails rather
than replaying the arm image or a stale image as new; master capture remains
usable. This is a material-coverage limit, not a queue or storage overrun.
Undo-to-empty is not provenance loss: it logs the raw `39` and the renderer
appends exact silence, so a Clear Undo followed by an Undo-to-empty in the same
block renders silence and succeeds. New recording and captured retired-layer
events retain their existing image transitions.
