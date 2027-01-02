/*
 * engine_internal.h — non-public engine entry points for deterministic tests.
 *
 * These let native tests drive the looper DSP with synthetic buffers, without
 * opening an audio device. Not part of the FFI surface (excluded from ffigen).
 */
#ifndef SEGNO_ENGINE_INTERNAL_H
#define SEGNO_ENGINE_INTERNAL_H

#include <stddef.h>
#include <stdint.h>
#include <stdio.h> /* FILE */

#include "le_device_backend.h"  /* le_device_backend (le_select_backend return) */
#include "segno_engine_api.h"

#ifdef __cplusplus
extern "C" {
#endif

/* Publishes the latency state together with the request it belongs to
 * (le_snapshot.latency_request), in one word so a reader never pairs one
 * measurement's state with another's request. Audio thread, or the control
 * thread while the callback cannot run. */
void le_latency_publish(le_engine* e, int32_t state);

/* TEST SEAM (#1515): [hold] 1 keeps effects worker [worker] from claiming any
 * job once it wakes, standing in for a worker the scheduler never runs; 0
 * lets it go. The callback then runs that worker's share itself. */
void le_engine_hold_fx_worker_for_test(le_engine* engine, int32_t worker,
                                       int hold);

/* Selects the device backend: miniaudio (or the native tests' fake). */
const le_device_backend* le_select_backend(void);

/* Publishes the "device present + running" lifecycle flags after a backend's
 * start() succeeds (release stores). Not part of the FFI surface. */
void le_engine_mark_started(le_engine* engine);

/* Records one backend dropout of `kind` (an
 * le_xrun_kind) into xrun_count AND into the per-kind telemetry windows (#722).
 * The ALSA data loop calls this through the miniaudio backend's hook for its
 * -EPIPE recoveries and slipped-playback resyncs, which is what finally makes
 * xrun_count non-zero on Linux. Relaxed atomics only — safe to call from the
 * device's data-loop thread. Not part of the FFI surface. */
void le_engine_note_backend_xrun(le_engine* engine, int32_t kind);

/* Records one device-callback span, [entry_ns, exit_ns) over `frames`, taken
 * with le_now_ns around the backend's call into le_engine_process (#722).
 * `frames` is this callback's own block size, which is NOT its own deadline:
 * the duplex loop splits one hardware period across several callbacks, so
 * le_cb_timing_note sums consecutive spans into one PERIOD SERVICE and judges
 * that total against the frames it covered. The nominal period seeded by
 * le_engine_configure_callback_budget is the batching unit and the gap
 * threshold; `frames` only tells the accumulator how much of one this callback
 * carried. (Deriving a per-callback deadline from `frames` alone is exactly the
 * false positive that fix 1be46380 removed — a 16-frame tail block would get
 * 166 us for overhead a 64-frame block absorbs inside 666 us, and would read as
 * late on perfectly healthy hardware.) Called ON the audio thread from the
 * backend's data callback and RT-safe by construction (engine_telemetry.h).
 * Exposed here (rather than poking engine->cb_timing) so a backend TU need not
 * touch the _Atomic struct, and so native tests can feed synthetic spans. Not
 * part of the FFI surface. */
void le_engine_note_callback_span(le_engine* engine, uint64_t entry_ns,
                                  uint64_t exit_ns, uint32_t frames);

/* Breaks the callback TIMELINE without touching the accumulated measurements:
 * the next callback reports no entry-to-entry gap and starts a fresh period
 * service (#722, review finding 5). Called from the device-notification path
 * whenever the callback stream is about to be interrupted — a stop, a device
 * reroute, or a system audio interruption — because miniaudio reinitialises
 * internally and resumes the data callback with the PRE-stall entry stamp still
 * held. Without this, one macOS default-device switch mid-session manufactures
 * a single ~200 ms gap: gap_events goes to 1 and max_gap_us stays pinned there
 * for the rest of the device session, violating the "healthy rig reads zeros"
 * constraint and sending the bench after a phantom stall.
 *
 * Safe off ANY thread: it only raises a flag the audio thread consumes, so the
 * timeline fields keep their single-writer ownership (see engine_telemetry.h).
 * Not part of the FFI surface. */
void le_engine_note_callback_timeline_break(le_engine* engine);

/* Opens a fresh callback-telemetry session at the negotiated `sample_rate` and
 * NOMINAL `period_frames`: clears both windows AND the flat a_xruns tally (they
 * are two views of the same events and must never disagree), then arms the
 * instrument. The period is what the period-service accumulator batches to and
 * what the gap detector is measured against — a per-block threshold would fire
 * on the normal burst-then-wait rhythm of a split duplex loop. Called by
 * le_engine_start once the backend reports both — deliberately NOT by
 * le_engine_configure, which seeds inert zeros instead, so an engine that never
 * opened a device (the native test pump) measures nothing. Control thread only,
 * while the device is shut. Not part of the FFI surface. */
void le_engine_configure_callback_budget(le_engine* engine,
                                         int32_t sample_rate,
                                         int32_t period_frames);

/* Publishes "device lost" (a_device_present = 0, a_running untouched) so the
 * control layer drives reconnection. Mirrors the miniaudio device-notification
 * callback. Relaxed atomic; safe off any thread. */
#ifdef LE_NATIVE_TESTS
/* Native-test seam: when non-NULL, le_select_backend returns this backend
 * instead of miniaudio, so le_engine_start / le_engine_reopen can be driven
 * through a fake device (open/start failures, negotiated rates) with no
 * hardware. Never compiled into the shipped engine. */
extern const le_device_backend* le_test_backend_override;
#endif

/* Allocates the track buffers and sets engine parameters WITHOUT opening a
 * device. Used by le_engine_start and by tests. `input_channels` /
 * `output_channels` are each clamped to LE_MAX_CHANNELS and `max_loop_frames` to
 * a positive value. Returns LE_OK or LE_ERR_INVALID. */
int32_t le_engine_configure(le_engine* engine, int32_t sample_rate,
                            int32_t input_channels, int32_t output_channels,
                            int32_t max_loop_frames);

/* Processes one interleaved block: drains commands, advances the loop, records/
 * overdubs/mixes, and publishes metering. This is exactly what the miniaudio
 * data callback invokes, exposed so tests can call it directly. */
void le_engine_process(le_engine* engine, float* output, const float* input,
                       uint32_t frames);

/* Runs the master-bus per-frame step (master gain -> feed-forward limiter ->
 * output metering) on out[f*ch_out .. +ch_out) in isolation, with explicit gain /
 * limiter params, so the limiter dynamics can be unit-tested without a full block.
 * Reads/updates engine->lim_gain. Not part of the FFI surface. */
void le_engine_master_bus_frame_for_test(le_engine* engine, float* out,
                                         uint32_t f, int ch_out,
                                         float master_gain, int limiter_on,
                                         float limiter_ceiling, int32_t lim_hold,
                                         float lim_attack, float lim_release,
                                         float* out_sumsq, float* frame_out_peak);

/* Classifies a capture device by name into a loopback kind (name heuristic
 * only; backend built-in loopback detection is context-level). Pure and
 * unit-testable. */
le_loopback_kind le_classify_capture_device(const char* name);

/* Whether a Core Audio channel label marks a loopback channel (case-insensitive
 * substring "loop": "Loopback", Focusrite's "Loop 1"). Pure and unit-testable;
 * a NULL/blank label is not a loopback. */
int le_label_is_loopback(const char* label);

/* Whether an ALSA scarlett2 capture source names the host's own playback
 * stream ("PCM 1"), so the channel it feeds is a loopback (#1541): the
 * scarlett2 routing table's loopback test (engine_interface.c). Pure and
 * unit-testable; NULL is not. */
int le_capture_source_is_loopback(const char* source);

/* Writes the ALSA control device ("hw:<card>") of the card behind capture-device
 * id `uid` into `out` (":1,0", "hw:1,0" and "hw:CARD=USB,DEV=0" name cards 1,
 * 1 and USB). Returns 1, or 0 for a NULL id, an id with no card, or a name that
 * does not fit. Pure and unit-testable. */
int le_alsa_ctl_name_from_uid(const char* uid, char* out, size_t cap);

/* Reads one line of /proc/asound/cards. For a card's header line
 * (" 2 [USB    ]: USB-Audio - Scarlett 4i4 USB") writes its index and its name,
 * trimmed, and returns 1; returns 0 for the indented second line, a line with
 * no name, or NULL. Pure and unit-testable. */
int le_alsa_card_from_line(const char* line, int* card, char* name, size_t cap);

/* Writes the name `cards` (an open /proc/asound/cards) gives the card behind
 * device id `uid` (":1,0"), the one the device list shows. Returns 1, or 0,
 * leaving `out` alone, for an id with no card number or a card that is not
 * listed. */
int le_alsa_card_name_for_uid(FILE* cards, const char* uid, char* out,
                              size_t cap);

/* ---- The interface's own routing (#1046, engine_interface.c) ---- */

/* Control types, as alsa/control.h numbers them. */
#define LE_MIXER_BOOLEAN 1
#define LE_MIXER_ENUMERATED 3

/* A sound card's mixer controls, looked up by name. Linux backs it with
 * libasound's control API (engine_linux.c); the tests with a fake card read
 * from an `amixer contents` or `alsactl` state dump. One le_mixer is used by
 * one thread at a time: device open owns the one it opens for routing, and
 * each interface-input call (#1646) opens its own. */
typedef struct le_mixer {
  void* ctx;
  /* The card's USB vendor and product ids (from the components string
   * "USBvvvv:pppp" snd-usb-audio sets), 0 when it is not a USB card. */
  unsigned usb_vendor;
  unsigned usb_product;
  /* The name of the card's `index`-th mixer control, in the card's order, or
   * NULL past the last. Valid until the next call. */
  const char* (*control_name)(void* ctx, unsigned index);
  /* 1 when the card has mixer control `name`, with its type and, for an
   * enumerated control, its item count (0 otherwise); 0 when it has none. */
  int (*find)(void* ctx, const char* name, int* type, unsigned* items);
  /* The name of item `item` of enumerated control `name`, or NULL. Valid
   * until the next call. */
  const char* (*item_name)(void* ctx, const char* name, unsigned item);
  /* Reads or writes the control's first value (an item index, or 0/1).
   * 0 on success, negative on failure. */
  int (*read)(void* ctx, const char* name, unsigned* value);
  int (*write)(void* ctx, const char* name, unsigned value);
} le_mixer;

/* What le_own_interface_routing did to one card. */
typedef struct le_routing_report {
  int controls; /* routing controls the rules cover on this card */
  int changed;  /* of those, the ones written because they differed */
  int failed;   /* of those, writes refused or not read back */
  char first_failed[48]; /* the first failed control's name, or "" */
} le_routing_report;

/* What le_own_interface_routing owns on a card: the outputs of the card
 * Segno plays to, the inputs of the card it records from. */
#define LE_ROUTING_OUTPUTS 1
#define LE_ROUTING_INPUTS 2

/* Sets a card's routing to plain pass-through with its adapter's routing
 * table (engine_interface.c), chosen like the input switches' adapter: by
 * USB vendor, then by the controls the table finds. Only scarlett2's routing
 * (Scarlett Gen 2-3, Gen 4 Solo/2i2/4i4, Clarett USB/+, Vocaster) is set.
 * LE_ROUTING_OUTPUTS: hardware output k plays playback stream k, and direct
 * monitoring is off. LE_ROUTING_INPUTS: capture channel k records hardware
 * input k (directly, or through the unit's input DSP), and capture channels
 * past the hardware inputs return playback streams 1, 2, ... (the loopback,
 * #1541) when the outputs are set too, and are Off otherwise. Writes only
 * what differs and reads it back. A card no adapter's routing describes
 * reports 0 controls and is left alone. */
void le_own_interface_routing(const le_mixer* m, int roles,
                              le_routing_report* out);

/* The capture channels (bit c = channel c, of the first `channel_count`) that
 * record one of the host's own playback streams, by the card's routing table
 * (le_capture_source_is_loopback for scarlett2). 0 on a card without one. */
uint32_t le_interface_loopback_mask(const le_mixer* m, int channel_count);

/* ---- The interface's input switches (#1646, engine_interface.c) ----
 *
 * The adapters and their rules, against an le_mixer so the tests can run them
 * on fixtures. le_interface_inputs_scan fills *out (state, inputs, phantom
 * groups, adapter) from the card; le_interface_inputs_write sets one switch
 * as le_interface_input_set describes and returns its le_result. */
void le_interface_inputs_scan(const le_mixer* m, le_interface_inputs* out);
int32_t le_interface_inputs_write(const le_mixer* m, int32_t control,
                                  int32_t index, int32_t value);

/* Sightings an entry of the channel-count memo is trusted for before it is read
 * again (engine_devices.c, where the rationale for a per-entry countdown lives).
 * Exposed so the stability test can run enumeration PAST the TTL and cover the
 * re-read branch, rather than hardcoding a pass count that a retune would leave
 * short without failing anything. Not part of the FFI surface. */
#define LE_CHANNEL_CACHE_TTL 32

/* TEST SEAM into the channel-count memo (engine_devices.c): runs the memo's
 * decision core for (key, capture) with `query` standing in for the expensive
 * live device query (called with `env`; returns the channel count, 0 =
 * failed). Lets a test script answers — in particular the persistent-failure
 * case behind the negative TTL (#649), which no real device on a CI box can be
 * made to produce on demand. Shares the live table, so tests must use keys no
 * real device id can collide with. Control thread only, like the memo. */
int32_t le_channel_memo_for_test(const char* key, int capture,
                                 int32_t (*query)(void* env), void* env);

/* YIN pitch detector, one shot: runs the cumulative-mean-normalized
 * difference function over `n` contiguous samples of `x` at `sr` Hz, searching
 * [min_hz, max_hz], and returns a sub-sample period estimate
 * (parabolic-interpolated, in samples) in *out_period and a voicing confidence
 * in [0,1] (1 = perfectly periodic) in *out_voiced. Returns 1 when the frame
 * reads as confidently voiced, else 0 (silence or aperiodic). Pure (no engine
 * state) and unit-tested directly so the octave-error guard is verifiable
 * independently of any synthesis. The band is derived from `sr`, so
 * decimating the signal rescales BOTH ends and never lowers the floor on its
 * own. Lags are `sr/max_hz` .. `sr/min_hz`, so cost is proportional to the
 * WIDTH of the band in samples, which is why the tuner and the PSOLA octaver
 * (le_yin_begin and its slices, which run this same arithmetic) hand it a
 * decimated signal. */
int le_psola_detect_band(const float* x, int n, int sr, int min_hz, int max_hz,
                         float* out_period, float* out_voiced);

/* The read side of the tuner's device-rate refinement ring: copies its
 * LE_TUNER_RAW samples into `out` oldest-first, which is the contiguous
 * chronological window the refinement pass walks. The ring is circular (a
 * shifting FIFO cost 8188 bytes memmoved per frame — see tuner_raw in
 * engine_private.h), so this is where the wrap is untangled, and exposing it
 * is what lets a test pin that a wrapped ring reads back exactly what the
 * shifting version did. Returns 0 and leaves `out` untouched until the ring
 * has filled once. Defined in engine_process.c. */
int le_tuner_raw_window(const le_engine* e, float* out);

/* Per-channel name provider: returns input channel [channel]'s label (or NULL
 * if unavailable). `ctx` is caller state (a platform handle or, in tests, a
 * fixed name table). */
typedef const char* (*le_channel_name_fn)(void* ctx, int channel);

/* Builds the excluded-input-channel bitmask from a name provider: bit c is set
 * when get_name(ctx, c) matches le_label_is_loopback. The platform-agnostic
 * core of every label probe (only the name *source* is OS-specific), so it is
 * pure and unit-testable with a fake provider. Channels >= LE_MAX_CHANNELS and
 * a NULL provider yield no bits. Not part of the FFI surface. */
uint32_t le_excluded_mask_from_names(le_channel_name_fn get_name, void* ctx,
                                     int channel_count);

/* Replaces the MIDI clock follower's time base (le_now_ns) with `fn(ctx)`, so
 * pulse timestamps and loss timeouts can be driven deterministically. NULL
 * restores le_now_ns. Not part of the FFI surface. */
void le_engine_set_now_fn_for_test(le_engine* engine, uint64_t (*fn)(void*),
                                   void* ctx);

/* Overrides the excluded-input-channel mask without opening a device, so the
 * capture-average / monitoring / SET_INPUT_MASK exclusion paths can be tested
 * deterministically. Not part of the FFI surface. */
void le_engine_set_excluded_input_mask_for_test(le_engine* engine,
                                                uint32_t mask);

/* Begins a round-trip latency measurement without a device (configured-gated,
 * like the looper commands), so the harness's loopback-channel detection can be
 * tested deterministically. Not part of the FFI surface. */
int32_t le_engine_begin_latency_for_test(le_engine* engine, int32_t output,
                                         int32_t input, float amplitude,
                                         uint32_t request);

/* Whether lane [lane] of track [channel] has its live loop buffer allocated.
 * Lets a test assert lazy lane allocation (idle lanes stay unallocated). Returns
 * 0 for out-of-range indices. Not part of the FFI surface. */
int le_engine_lane_buffer_allocated_for_test(le_engine* engine, int32_t channel,
                                             int32_t lane);

/* Allocated frames of lane [lane]'s pool slot [slot] (slot < 0 selects the
 * lane's live slot; 0 = unallocated; -1 = out of range). Lets tests assert the
 * undo-layer quantized sizing and the full-cap live-buffer invariant. Not part
 * of the FFI surface. */
int32_t le_engine_lane_slot_cap_for_test(le_engine* engine, int32_t channel,
                                         int32_t lane, int32_t slot);

/* Copies up to [max_frames] frames of lane [lane]'s LIVE loop buffer
 * (pool[a_live]) into [out], for tests to inspect the image a track plays.
 * Returns the number of frames copied
 * (min of the recorded length and [max_frames]), or 0 for out-of-range indices
 * or an unallocated/empty live slot. Control-thread test seam; not part of the
 * FFI surface. */
int32_t le_engine_read_lane_live_for_test(le_engine* engine, int32_t channel,
                                          int32_t lane, float* out,
                                          int32_t max_frames);

/* Forces track [channel]'s active lane count to [count] WITHOUT allocating the
 * new lanes' buffers, so a test can drive the audio thread into the window where
 * lane_count claims more lanes than are allocated and assert the real-time
 * null-guard keeps it silent (never dereferences a NULL pool). Not part of the
 * FFI surface. */
void le_engine_set_lane_count_unsafe_for_test(le_engine* engine,
                                              int32_t channel, int32_t count);

/* Drives track [channel] lane [lane]'s effect chain once with an explicit stereo
 * pair (*l, *r), writing the processed pair back in place. The device paths seed
 * the chain l == r from a mono source, so this is the only way a test can feed a
 * decorrelated (l != r) input — e.g. an impulse on one channel only — to prove
 * each delay-ringed slot keeps independent left/right ring state. Reads the
 * lane's published chain config (type/params/count); the caller must have drained
 * any pending SET_*_FX commands so the entries' DSP state is reset. Not part of
 * the FFI surface. */
void le_engine_lane_fx_chain_for_test(le_engine* engine, int32_t channel,
                                      int32_t lane, float* l, float* r);

/* Whether the wet cache's worker has a render to make or is making one.
 * LE_CACHE_RENDERING also covers the copy of the loop that control makes for it
 * first, a piece per poll. Does not poll. Control thread; not part of the FFI
 * surface. */
int le_engine_cache_worker_busy_for_test(le_engine* engine);

/* ---- performance-recording capture test seams ----
 * Part 1 has no drain thread (that lands in part 2), so these are the only way
 * to read back what le_perf_arm's rings actually captured — draining the
 * master/monitor rings for a native test's bit-parity assertions. Not part of
 * the FFI surface. */

/* Pops up to `max_frames` frames (each `le_engine_perf_master_channels_for_test`
 * samples wide) from the master capture ring into `out` (interleaved),
 * returning the number of frames popped. 0 if not armed or the ring is empty.
 */
int32_t le_engine_perf_master_pop_for_test(le_engine* engine, float* out,
                                           int32_t max_frames);

/* The master ring's frame width (1 or 2), or 0 if never armed. Lets a test
 * interpret le_engine_perf_master_pop_for_test's interleaving without
 * hardcoding the channel count the current output-enable state produced. */
int32_t le_engine_perf_master_channels_for_test(le_engine* engine);

/* Pops up to `max_frames` STEREO frames from monitor input [input]'s capture
 * ring into `out` (interleaved l, r), returning the number of frames popped. 0
 * if [input] was not captured (out of range, or not in the frozen mask) or the
 * ring is empty. */
int32_t le_engine_perf_monitor_pop_for_test(le_engine* engine, int32_t input,
                                            float* out, int32_t max_frames);

/* Pops up to `max_frames` MONO frames from input [input]'s raw capture ring
 * (#1805) into `out`, returning the number popped; 0 as above. */
int32_t le_engine_perf_raw_pop_for_test(le_engine* engine, int32_t input,
                                        float* out, int32_t max_frames);

/* ---- perf-drain test seams (perf_drain.h; part 2) ---- */

struct le_perf_drain; /* opaque; full definition in perf_drain.c */

/* Whether the drain thread stopped itself early (a disk-full write failure)
 * rather than running until le_perf_drain_stop was called. Only safe to call
 * up until the corresponding le_perf_drain_stop — that call frees `drain`, so
 * a `drain` pointer retained past it is a use-after-free. Not part of the FFI
 * surface. */
/* Whether the capture drain thread stopped the take ITSELF: a write failed
 * (disk full, quota, read-only remount, I/O error), the destination reached
 * its reserve, or a capture ring dropped a frame (#1198); the engine's
 * a_perf_stop_reason says which.
 *
 * No longer test-only: this is published on the engine snapshot as
 * `perf_stopped` so the app can react. Without that the thread stopped
 * silently -- the capture stayed "armed", its handles stayed open, and finalize
 * never ran, which is how a runaway capture left 105GB of unfinalized .pcm
 * (#640, #652). */
int le_perf_drain_self_stopped(struct le_perf_drain* drain);

/* Forces every subsequent PCM write attempt (across every drain thread in the
 * process) to fail, deterministically simulating a full disk without needing a
 * real one. Disabled by default; a test must re-disable it (pass 0) before the
 * next test runs. Not part of the FFI surface.
 *
 * SCOPE, because getting this wrong sends a test author hunting a drain bug
 * that is not there: only perf_drain.c's le_pd_write consults the flag, so it
 * covers the PCM and silence-fill writes and NOTHING else. It does NOT make
 * the SIDECAR fail — le_pd_write_sidecar goes out through a raw descriptor
 * that never looks at the flag — and it does not make le_pd_flush fail. That
 * exemption is deliberate and load-bearing: it is what lets a test force a PCM
 * failure and then read the resulting `stopped_early` marker back out of a
 * cleanly written performance.json. */
void le_perf_drain_force_write_failure_for_test(int enabled);

/* The same seam with a BYTE BUDGET instead of a switch: the next `bytes` bytes
 * of PCM/silence-fill writing succeed, and everything after that fails. Pass a
 * negative value to restore the unlimited production behaviour (the default);
 * 0 is exactly what le_perf_drain_force_write_failure_for_test(1) sets, and
 * the two share one global, so a test must reset whichever it used before the
 * next test runs. Same SCOPE caveat as above — only le_pd_write_some consults
 * it, so the sidecar and le_pd_flush stay unaffected. Not part of the FFI
 * surface.
 *
 * WHY A BUDGET AND NOT A SWITCH (#718): a positive budget smaller than the
 * write in flight produces a SHORT WRITE — bytes on disk, failure reported —
 * which is how a real filling disk behaves and what the boolean, failing at
 * zero bytes every time, could never reach. The zero-fill catch-up's byte
 * accounting only differs from the all-or-nothing case there. Safe to call
 * from the mid-cycle hook (i.e. on the drain thread), which is how a test
 * arms it mid-pad. */
void le_perf_drain_set_write_budget_for_test(int64_t bytes);

/* Runs `fn(ctx)` on the drain thread inside every drain cycle, at the one
 * instant that matters for #710: after the capture rings have been drained
 * and before the silence-fill catch-up runs. It exists to make the cycle's
 * elapsed-then-drain ordering testable — a hook that pushes frames and bumps
 * a_perf_frames from there stands in for the audio thread producing while a
 * slow cycle writes, which is otherwise a microsecond-wide race no test can
 * hit on purpose. Process-global, NULL (disabled) by default; a test must
 * clear it (pass NULL) before the next test runs. Not part of the FFI
 * surface. */
void le_perf_drain_set_mid_cycle_hook_for_test(void (*fn)(void*), void* ctx);

/* Runs `fn(ctx)` on the thread that writes loop images, before each block it
 * reads of one (SEG-327): a test holds the writer there while an image is
 * partly written. NULL (disabled) by default. */
void le_perf_drain_set_image_hook_for_test(void (*fn)(void*), void* ctx);

/* Replaces the drain's reading of its volume's free bytes (#1198): the next
 * reading returns `bytes` instead of asking the filesystem. A negative value
 * restores the real reading (the default), LE_PD_VOLUME_FREE_UNREADABLE makes
 * the reading fail. The drain reads at arm and every
 * LE_PD_FREE_SAMPLE_CYCLES cycles after it, so a test sets this before
 * arming. Process-global; reset it (-1) before the next test runs. Not part
 * of the FFI surface. */
#define LE_PD_VOLUME_FREE_UNREADABLE (-2)
void le_perf_drain_set_volume_free_for_test(int64_t bytes);

/* Re-reads the volume's free bytes every `cycles` drain cycles instead of
 * LE_PD_FREE_SAMPLE_CYCLES (20, about 5 s); 0 restores that. Process-global;
 * reset it before the next test runs. Not part of the FFI surface. */
void le_perf_drain_set_free_sample_cycles_for_test(int cycles);

/* Writes one checkpoint of the armed take now, on the calling thread, from
 * the progress the drain last published (#1198 D4). Returns 1 when it was
 * written, 0 when there is no take or a step failed (counted in
 * perf_checkpoint_failures). Not part of the FFI surface. */
struct le_engine;
int le_perf_checkpoint_now_for_test(struct le_engine* engine);

/* The next `count` checkpoint slot writes fail as a refused write would
 * (perf_checkpoint.c). Process-global; reset with 0. Not part of the FFI
 * surface. */
void le_perf_checkpoint_fail_slot_writes_for_test(int count);

/* Starts (1) or stops (0) recording the paths le_fs_sync_dir and
 * le_fs_sync_file_errno sync, clearing what an earlier trace recorded
 * (engine_digest.c, #1801). Process-global, off by default; a test turns it
 * off before the next test runs. Not part of the FFI surface. */
void le_fs_trace_syncs_for_test(int enabled);

/* The 1-based position of the first successful sync of `path` in the trace,
 * 0 when it was not synced: the order of two syncs is the order of their
 * positions. Read it once the syncing thread is done. */
int le_fs_synced_for_test(const char* path);

/* ---- perf-render test seams (perf_render.c; part 8) ---- */

/* Forces the offline render worker's dry-stem write (only) to fail for a
 * single channel, deterministically simulating a transient I/O error on that
 * one write without touching the filesystem or the wet-stem write, and
 * without affecting any other channel's dry write in the same render. Pass
 * the channel id to fail, or -1 to disable. Process-global, disabled (-1) by
 * default; a test must re-disable it (pass -1) before the next test runs.
 * Not part of the FFI surface. */
void le_perf_render_force_dry_write_failure_for_test(int32_t channel);

/* Holds the offline render worker between blocks while `hold` is 1, and before
 * it seals the files of its nth lane while it is 2 + n (a cancel still ends
 * it), so a test can act on a render known to be there;
 * le_perf_render_held_for_test reads 1 once a worker waits. Process-global;
 * a test must release it (pass 0). Not part of the FFI surface. */
void le_perf_render_hold_for_test(int hold);
int le_perf_render_held_for_test(void);

/* Structural FX recipe ownership; all except apply are control-thread only. */
struct le_prepared_fx;
int le_fx_edit_pending(le_engine* e, int owner, int channel, int lane);
struct le_prepared_fx* le_fx_prepare_capture(le_engine* e, int channel,
                                            const le_record_image* image);
void le_fx_recipe_admitted(le_engine* e, struct le_prepared_fx* edit,
                           uint32_t image_revision);
void le_fx_recipe_abandon(struct le_prepared_fx* edit);
/* Prepares `owner`'s chains on track `channel` (#1202 Bounce): lanes
 * [0, count) for LE_FX_OWNER_LANE, the track chain for LE_FX_OWNER_TRACK.
 * recipes[i] (or an empty chain when `recipes` is NULL or i >= recipe_count)
 * becomes the chain, through the same validation and plugin bookkeeping as a
 * recipe edit. NULL when a recipe is invalid or an edit is pending there. */
/* Bounce (#1202): files collected outcomes (each drain), and drops every
 * bundle when the audio thread is gone for good (configure, destroy). */
void le_bounce_collect(le_engine* engine);
void le_bounce_abandon_all(le_engine* engine);
struct le_prepared_fx* le_fx_prepare_chains(le_engine* e, int owner,
                                            int channel, int count,
                                            const le_fx_recipe* recipes,
                                            int recipe_count);
void le_fx_recipe_apply(le_engine* e, struct le_prepared_fx* edit, uint64_t frame);
struct le_command;
void le_plog_push(le_engine* e, uint64_t frame, struct le_command command);
void le_fx_recipe_collect(le_engine* e, int quiescent);

#ifdef __cplusplus
}
#endif

#endif /* SEGNO_ENGINE_INTERNAL_H */
