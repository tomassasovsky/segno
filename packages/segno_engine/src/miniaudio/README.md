# `miniaudio/` — vendored miniaudio (the engine's audio device layer)

This directory is a **vendored third-party drop that is NOT verbatim.** It lives
under `src/` rather than `third_party/` for historical reasons (it predates that
directory), so this file carries the record the
[`third_party/README.md`](../../third_party/README.md) convention would
otherwise hold. Read it before upgrading.

- **Version:** miniaudio **0.11.26** (`MA_VERSION_MAJOR/MINOR/REVISION` near the
  top of [`miniaudio.h`](miniaudio.h)), from
  [mackron/miniaudio](https://github.com/mackron/miniaudio).
- **License:** dual **Unlicense (public domain)** / **MIT No Attribution**, at
  your option. The full text is kept intact at the bottom of `miniaudio.h`, and
  copied verbatim to [`LICENSE`](LICENSE), the file the app shows in its
  open source notices (`registerVendoredLicenses`, #1179; a Dart test checks
  the copy still matches the header). Both
  are GPLv3-compatible, so this changes nothing about the repository's
  GPL-3.0-or-later posture.
- **Files:** `miniaudio.h` (the single-header library, patched — see below) and
  `miniaudio_impl.c` (ours, not upstream: the one TU that defines
  `MINIAUDIO_IMPLEMENTATION` and sets the `MA_NO_*` feature cuts).
- **Used by:** `src/CMakeLists.txt` compiles `miniaudio_impl.c` into
  `segno_engine`; `src/core/engine_miniaudio.c` is the device backend built on
  it. miniaudio `dlopen()`s its Linux backends at runtime, so there is no
  ALSA/Pulse/JACK link dependency.

## Local patches

Every deviation from the upstream drop is marked in-source with the string
`SEGNO PATCH`, so `grep -n "SEGNO PATCH" miniaudio.h` is always the
authoritative list. This index says what each cluster is FOR — grep tells you
where they are, this tells you why they must survive an upgrade.

**On upgrade: re-apply every cluster below, or prove upstream fixed it.** A
plain drop-in replacement silently reverts all of them.

The 35 markers split 27 / 7 / 1 across the three clusters below. If you are
auditing by hand, that split is the number to check against — a cluster that
comes up short is a patch that did not survive.

### 1. ALSA duplex hardening (appliance) — 27 markers

Ten markers predate #1516: one `ma_bool8` state field
(`segnoCaptureFlushPending`) added to the ALSA device struct, plus nine code
sites across `ma_device_init_by_type__alsa`,
`ma_device_start__alsa`, `ma_device_wait__alsa`, `ma_device_read__alsa` and
`ma_device_write__alsa` (two markers each in `read`/`write`, for the arm/flush
and the two xrun retries). The stalled-transfer reset adds sixteen more, and
the start of playback one (the last two items below). Together they make the
direct-ALSA appliance path survive a real USB interface:

- a one-shot flush of the startup capture backlog on the first read;
- waiting on ALSA's own `snd_pcm_wait()` rather than the cached poll descriptors;
- a direction-dependent readiness threshold;
- xrun recovery that **retries** instead of tearing down the data loop, on both
  the capture (overrun) and playback (underrun) sides;
- self-healing a playback stream that has slipped behind the hardware pointer;
- a playback `start_threshold` of **half the ring**, floored at the two periods
  full-duplex needs, instead of upstream's fixed two periods (#809) — so a
  caller asking for more `periods` gets a deeper cushion on the playback side
  and not only on the capture side;
- a **stalled-transfer reset** (#1516), sixteen markers: `ma_device_wait__alsa`
  gives up on a stream that reads RUNNING but has not become ready for four
  rings (at least 50 ms), and the read or write path counts it through the
  dropout hook and calls `ma_device_reset_stalled__alsa`, which frees and
  reapplies both streams' hardware configuration (what a reopen does, in
  place, in tens of milliseconds, where stopping the device and letting the
  app's reconnect supervisor reopen it would cost at least a second). Three
  resets in one read or write call with no audio between them, or a reset
  that fails, end the data loop so the device reports itself stopped. It needs `snd_pcm_hw_free` in the context's function table and the
  hardware and software parameters `ma_device_init_by_type__alsa` applied,
  saved in the device struct. The Scarlett 4i4 needs it: after an overload's
  xrun recoveries its capture endpoint can stop completing transfers while
  ALSA still reads RUNNING, and only a reconfiguration brings it back;
- playback is **not started explicitly** in `ma_device_start__alsa` (SEG-72),
  one marker. 0.11.22 added an `snd_pcm_start()` there, on an empty ring, for a
  `poll()` that could block forever on a stream not yet started. Our
  `ma_device_wait__alsa` does not poll those descriptors, so it does not need
  it, and the empty start would skip the start threshold above and make the
  first write run the slipped-playback resync, a counted dropout on every
  start.

The start threshold sits outside the data loop, in
`ma_device_init_by_type__alsa`'s `sw_params` block, and so do nine of the reset's
markers (the function-table field, its typedef, the dlsym load, the static-link
declaration and assignment, the saved-parameter fields, and the locals and two saves in
`ma_device_init_by_type__alsa`). The threshold couples to the
slip-resync above — a resync restarts through that threshold, so raising it
lengthens each resync's silent gap — and the two carry cross-references to each
other. Note it is a no-op below 5 periods, where the two-period floor still
wins, so a `periods=2` host cannot tell whether it survived an upgrade.

**Covered by tests?** Not directly — this is ALSA device behaviour that needs
real hardware. It is bench-verified on the appliance; the reset by
`src/test/bench/bench_xrun_recovery.c`, which wedges the code without it in
about half of its 10 s overloads. For the start threshold
that is the whole story: it lives inside a vendored 90k-line header, in a
function that only runs against a real ALSA device, so nothing on this repo's
macOS test host can reach it. **This registry is its coverage** — the marker
count below is the only thing that fails when a re-vendor drops it.

### 2. Backend-dropout hook (#722) — 7 markers

A typedef + `extern` declaration next to `ma_device_notification_proc`, the one
global definition at the top of the implementation section (outside every
backend guard, so it links on platforms with no ALSA), and five sites inside
`ma_device_read__alsa` / `ma_device_write__alsa`: the two per-call `reported`
latches and the three points that call out.

miniaudio's public API exposes **no** underrun/overrun signal. The ALSA data
loop knows about every one — it recovers from each `-EPIPE` itself — but the
only trace is an `ma_log` DEBUG line, and matching log strings is not an
instrument. Without this hook `le_snapshot.xrun_count` is permanently `0` on
Linux and macOS, which is the blind spot #722 exists to close. The three call
sites are the two `-EPIPE` recoveries of cluster 1 and its slipped-playback
resync — that last one because the stock stream raises **no** XRUN for a slip at
all (`stop_threshold` sits at the ring boundary, so an underrun just loops) yet
the drop+prepare is audible.

Cluster 1's stalled-transfer reset (#1516) calls the hook from two more sites,
one in `ma_device_read__alsa` (kind 1) and one in `ma_device_write__alsa` (kind
0), using the same per-call latches. Those two carry cluster 1's markers, so
re-apply them with that cluster.

The `kind` integers `0/1/2` are pinned: `le_xrun_kind` in `segno_engine_api.h`
mirrors them one-for-one.

**Two rules that are easy to get wrong when re-applying:**

- **Install once, never retract.** The pointer is process-global; devices are
  not. Nulling it on device close needs a refcount, and a refcount whose pointer
  write sits outside the atomic RMW interleaves into `refs == 1, hook == NULL`,
  after which the surviving engine counts nothing for its whole session — the
  exact permanent-zero symptom the patch removes. `engine_miniaudio.c` installs
  it on first open and leaves it, and argues that out at length; there is no
  refcount there, whatever an older draft of the in-file comment implied.
- **One call per physical dropout.** Both `-EPIPE` branches sit inside a retry
  loop that `continue`s when recover/start loses its race, so a wedged device
  re-enters them repeatedly. Each read/write call reports at most once, via a
  local `segnoXrunReported` latch — otherwise one stuck stream manufactures
  thousands of counted xruns and thousands of cross-TU calls from the real-time
  thread.

All of this is compiled out by `-DLE_CALLBACK_TELEMETRY=0`, which
`miniaudio_impl.c` pulls in through `engine_telemetry_gate.h` **before**
including `miniaudio.h`.

**Covered by tests?** The hook's *call sites* are ALSA data-loop behaviour and
need real hardware, like cluster 1. Everything downstream of the hook is
covered in `src/test/test_engine_core.c` (`test_backend_xrun_kinds_tally_and_
reset` and the `test_cb_timing_*` suite), and the gate-off build is built AND
run by the `native-tests-telemetry-off` CI job, so the `#if` branches here
cannot rot silently.

<!-- cspell:ignore postinit ADPCM Xing untrimmed -->

### 3. MP3 Xing/LAME header left unread (SEG-72) — 1 marker

An `#if 1` turned `#if 0` in `ma_dr_mp3_init_internal`. Since 0.11.23 dr_mp3
reads the Xing/Info header, takes the frame count in it as the length and
trims the encoder delay and padding. With it, an imported MP3 changes length
and start point, two joined files play only the first, and a file cut short
states a length it does not decode to, which `engine_decode.c` refuses as
damaged. Off, every MP3 decodes to the samples it did on 0.11.21. Trimming
is worth having for loops, but it needs those cases handled first.

**Covered by tests?** Yes: `test_backing_decode_mp3_and_no_flac` and the probe
test pin the fixture's untrimmed 47232 frames.

### Patches dropped at 0.11.26, because upstream has the fix

- **PulseAudio failure-path `pa_context` leak (#721).** Both failure paths of
  `ma_init_pa_mainloop_and_pa_context__pulse` now call `pa_context_unref`
  before freeing the mainloop. Ours also called `pa_context_disconnect` on the
  second; `pa_context_unref` tears the connection down itself when it drops the
  last reference. `test_probing_leaks_no_fds` and
  `test_probing_leaks_no_fds_when_the_server_fails_mid_connect` in
  `src/test/test_engine_core.c` still cover both paths. They run **unpinned**,
  because the appliance's ALSA-only pin means PulseAudio is never reached, and
  they skip (loudly) on a host with no libpulse; CI installs `libpulse0`.
- **Decoder post-init double uninit (#1200 Part 2 review H1).** The three
  `ma_decoder_init_*` paths (file, wide-char file, memory) no longer call the
  backend's `onUninit` after `ma_decoder__postinit` fails.

### Build-time cuts in `miniaudio_impl.c`

Not markers, but upgrade-relevant: `MA_NO_FLAC` (compiled out for
CVE-2024-41147, an out-of-bounds write in the FLAC LPC path; 0.11.22 fixed it,
and turning FLAC on is the rest of SEG-72) and `MA_DR_MP3_ONLY_MP3` (no MPEG
Layer I/II decoding).

Upstream defects the decoder's whitelist was written around are fixed in
0.11.26: the double uninit above; dr_wav's `fact` chunk handler, which now
refuses a chunk shorter than the bytes it reads; and the MS-ADPCM block
predictor, now checked against the coefficient tables. The whitelist stays:
it refuses these files before a decoder sees them.

## Not upstream's, not ours either

`#if 0` blocks (the disabled `ma_device_uninit` stop, the AVX helpers, the MMAP
path, …) are **upstream** miniaudio, not Segno patches — do not "restore" them.
`engine_miniaudio.c` documents the one that matters: because `ma_device_uninit`
does not stop a *running* data loop, the backend must call `ma_device_stop`
first.

## Auditing an upgrade

```sh
grep -c "SEGNO PATCH" packages/segno_engine/src/miniaudio/miniaudio.h   # expect 35
```

with 27 in the ALSA cluster, 7 in the dropout hook and 1 in the MP3 header.
