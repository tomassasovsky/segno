/*
 * engine_miniaudio.c — the miniaudio device backend (le_device_backend.h).
 *
 * Owns the miniaudio device lifecycle behind the device-backend seam: building
 * the ma_device_config, initialising the context, resolving pinned / loopback
 * device ids, ma_device_init / start / uninit, and the real-time data +
 * device-notification callbacks. The portable
 * core (engine.c) drives this through le_select_backend and never calls
 * ma_device_* directly. The real-time core (le_engine_process), the command
 * ring, the snapshot, and the looper/lane/FX DSP all stay in engine.c and are
 * reused unchanged; the data callback here just pumps le_engine_process.
 *
 * Compiled unconditionally (like the per-OS platform-seam TUs); it is the only
 * device backend this build ships.
 */
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>  /* fprintf — SEGNO_ALSA_PERIODS clamp log (#736) */
#include <stdlib.h> /* getenv — appliance exclusive-mode check */
#include <string.h>

#include "engine_internal.h"  /* le_engine_process, le_engine_note_callback_span, le_engine_note_callback_timeline_break */
#include "engine_miniaudio.h" /* le_miniaudio_backend */
#include "engine_platform.h"  /* le_platform_backends / _before_context_init */
#include "engine_private.h"   /* struct le_engine, le_find_loopback, le_resolve_device_id */
#include "engine_telemetry.h" /* le_now_ns, LE_CALLBACK_TELEMETRY (#722) */
#include "engine_prof.h"      /* the section profiler, measuring builds only (#1914) */
#include "le_device_backend.h"
#include "rt_alloc.h" /* le_rt_prefault_stack */
#include "segno_engine_api.h"
#include "miniaudio.h"

/* Stack the device thread faults in before its first block. The native fault
 * test measures the engine's deepest callback stack at about 77 KB across
 * record, overdub, drain and every ringed FX (test_engine_rt_memory.h, which
 * also fails if it reaches 128 KB); this leaves room for miniaudio's and
 * alsa-lib's frames above it, once per device start. */
#define LE_RT_STACK_PREFAULT_BYTES (256u * 1024u)

/* The miniaudio data callback: forwards one interleaved block straight into the
 * portable real-time core. No allocation, locking, or I/O (see engine.c).
 *
 * THIS is the layer the callback telemetry (#722) measures, deliberately, not
 * the inside of le_engine_process: the span taken here is the whole of what the
 * device's callback thread spends between being handed a period and giving it
 * back, and the entry stamps form the timeline the DEVICE actually ran on. A
 * clock read inside le_engine_process would also be pumped by the native test
 * harness, mixing two different timelines into one gap detector. The cost added to the RT path is
 * two monotonic clock reads (vDSO/commpage, no kernel entry) and ~10 relaxed
 * atomic adds — well under a microsecond, which is under 1% of the deadline
 * even at the shortest period the appliance offers (32 frames / 96 kHz =
 * 333 us; 64 frames is the default, not the floor) — and
 * -DLE_CALLBACK_TELEMETRY=0 removes even that. */
static void data_callback(ma_device* device, void* output, const void* input,
                          ma_uint32 frame_count) {
  le_engine* e = (le_engine*)device->pUserData;
  /* Once per device start, before the first block: fault in the stack the
   * deepest callback path will use, so no later block takes a first-touch
   * fault on a stack page (rt_alloc.h). engine_linux.c has locked the top of
   * this stack before the start, so the pages stay. */
  if (!e->rt_stack_ready) {
    le_rt_prefault_stack(LE_RT_STACK_PREFAULT_BYTES);
    e->rt_stack_ready = 1;
  }
#if LE_PROFILE_SECTIONS
  const uint64_t prof_entry_ns = le_now_ns();
  le_prof_begin(prof_entry_ns);
  le_engine_process(e, (float*)output, (const float*)input, frame_count);
  const uint64_t prof_exit_ns = le_now_ns();
  le_prof_end(prof_exit_ns, frame_count);
  le_engine_note_callback_span(e, prof_entry_ns, prof_exit_ns, frame_count);
#elif LE_CALLBACK_TELEMETRY
  const uint64_t entry_ns = le_now_ns();
  le_engine_process(e, (float*)output, (const float*)input, frame_count);
  /* frame_count is passed because this loop delivers min(capture, playback)
   * chunks and short reads rather than one period per callback: the telemetry
   * sums consecutive callbacks into one period service and judges THAT (see
   * le_cb_timing_note). */
  le_engine_note_callback_span(e, entry_ns, le_now_ns(), frame_count);
#else
  le_engine_process(e, (float*)output, (const float*)input, frame_count);
#endif
}

#if LE_CALLBACK_TELEMETRY
/* The backend-dropout hook miniaudio's ALSA data loop calls once per -EPIPE
 * recovery and per slipped-playback resync (the SEGNO PATCH sites in
 * miniaudio.h). `pUserData` is ma_device.pUserData, i.e. our engine, and `kind`
 * is an le_xrun_kind — the enum values are pinned to the integers miniaudio
 * passes (see the hook's declaration there).
 *
 * This runs ON the ALSA data-loop thread, in the middle of a recovery, so it
 * does exactly one thing: a few relaxed atomic adds. It is the answer to "does
 * miniaudio expose underruns?" — it does not, in its public API, so the
 * vendored copy was patched to call out rather than only ma_log a DEBUG line
 * that nothing was listening to. */
static void le_miniaudio_xrun_hook(void* pUserData, int kind) {
  le_engine* e = (le_engine*)pUserData;
  if (e == NULL) return;
  le_engine_note_backend_xrun(e, (int32_t)kind);
}

/* ma_segno_xrun_callback is ONE process-global pointer but engines are not a
 * singleton, so it is installed on the first device open and NEVER retracted.
 *
 * That is not laziness, it is the only shape with no race and no way to lose
 * counting. Retraction has to be refcounted (engine A closing its device must
 * not stop counting for engine B's still-open one — that would put xrun_count
 * back to a permanent 0, the exact symptom #722 exists to end), and a refcount
 * whose pointer write sits outside the atomic RMW can interleave into
 * "refs == 1, hook == NULL": B installs between A's decrement and A's clear,
 * and B then counts nothing for its whole session. Making the pointer and the
 * count move together needs a lock around a control-path operation whose only
 * benefit would be nulling a pointer nobody reads.
 *
 * Leaving it installed is free and safe: the only caller is a RUNNING ALSA data
 * loop, which passes its own device's pUserData, so the hook never touches a
 * stale engine — it simply is not called when no device is open. Every store
 * writes the identical value, so repeated opens cannot race each other either.
 *
 * (Nothing here reaches the -DLE_CALLBACK_TELEMETRY=0 build: the vendored call
 * sites are compiled out there, so the pointer is never read.) */
static void le_miniaudio_install_xrun_hook(void) {
  ma_segno_xrun_callback = le_miniaudio_xrun_hook;
}
#endif /* LE_CALLBACK_TELEMETRY */

/* Device-state notifications from miniaudio. RT-adjacent: stores the presence
 * atomic and raises the telemetry timeline-break flag — never allocates, locks,
 * or touches the device. A stopped / rerouted / interrupted device flips
 * presence to 0; (re)start / resume flips it back to 1. Recovery from a 0 is
 * the Dart layer's job (A2), not native's.
 *
 * The presence-0 cases are also where the callback telemetry's TIMELINE has to
 * be broken (#722, review finding 5). miniaudio absorbs a reroute and an
 * interruption INTERNALLY: it reinitialises the device and resumes the data
 * callback without le_engine_start ever running again, so the first callback
 * back would otherwise be measured against the entry stamp from before the
 * hole. One macOS default-output switch mid-session is ~200 ms of silence, and
 * that would land as a lone gap_event with max_gap_us pinned at 200000 for the
 * rest of the session — an instrument crying wolf on a rig that is fine, which
 * is exactly what this feature promises not to do. le_engine_start's configure
 * was previously the ONLY reset, and none of these three paths reaches it.
 *
 * `stopped` is included for the same reason even though the usual route back
 * from it does reconfigure: the flag is idempotent, costs two relaxed stores,
 * and "the callbacks stopped coming" is precisely the condition it describes.
 * The accumulated counts are untouched — a reroute does not undo lateness
 * measured before it. */
static void notification_callback(const ma_device_notification* notification) {
  if (notification == NULL || notification->pDevice == NULL) return;
  le_engine* e = (le_engine*)notification->pDevice->pUserData;
  if (e == NULL) return;
  switch (notification->type) {
    case ma_device_notification_type_started:
    case ma_device_notification_type_interruption_ended:
      atomic_store_explicit(&e->a_device_present, 1, memory_order_relaxed);
      break;
    case ma_device_notification_type_stopped:
    case ma_device_notification_type_rerouted:
    case ma_device_notification_type_interruption_began:
      atomic_store_explicit(&e->a_device_present, 0, memory_order_relaxed);
      /* A latency measurement over a device that left is cancelled. */
      atomic_fetch_add_explicit(&e->a_device_losses, 1u, memory_order_relaxed);
      le_engine_note_callback_timeline_break(e);
      break;
    default:
      break;
  }
}

static void le_uninit_context(le_engine* engine) {
  if (engine->context_initialised) {
    ma_context_uninit(&engine->context);
    engine->context_initialised = 0;
  }
}

/* Releases any open device + context. Idempotent: safe on a partially-opened or
 * already-closed engine, so it is the cleanup path for open/configure/start
 * failures as well as the seam's close(). */
static void le_miniaudio_close(le_engine* engine) {
  if (engine->device_initialised) {
    /* Stop before uninit. miniaudio's ma_device_uninit has its "stop if started"
     * block compiled out (#if 0), so it only signals the worker's outer
     * wakeupEvent and joins — it does NOT wake a *running* data loop. On the ALSA
     * duplex backend the worker is then blocked in poll(-1) on the capture PCM
     * (only ma_device_stop -> onDeviceDataLoopWakeup writes the wakeup eventfd
     * that breaks it), so uninit-while-started dead­locks the join. This is
     * exactly the hang hit on every sample-rate / buffer change (which reopens
     * the device). ma_device_stop fires the wakeup and is a safe no-op on an
     * already-stopped device, so it is correct on every backend. */
    ma_device_stop(&engine->device);
    ma_device_uninit(&engine->device);
    engine->device_initialised = 0;
  }
  le_uninit_context(engine);
}

/* SEGNO_ALSA_PERIODS -> period count. The accepted range is [2, 8]: 2 is
 * miniaudio's default (the shipping desktop/JACK behaviour), 8 is the deepest
 * value validated on the bench rig (#734). An out-of-range value is CLAMPED to
 * the nearest bound and logged, never ignored: ignoring it kept the default of
 * 2 — the shallowest buffer, and the one configuration measured to drop
 * capture periods — so an operator sweeping upwards for headroom (say
 * SEGNO_ALSA_PERIODS=12) silently got the worst value and watched the drops
 * get worse (#736). Clamping keeps the request's direction; the stderr line
 * (journal on the appliance) is the only logging channel the engine has this
 * early in device open, and says what was asked vs what was used so a typo is
 * visible. Non-numeric garbage parses to 0 and clamps to 2 — same depth the
 * ignore path picked, but now it says so. Unset/empty keeps `fallback`
 * untouched (not clamped: it is our own code's default, not operator input).
 *
 * Compiled on every platform (the call site is Linux-gated) so the native test
 * suite pins the clamp on any host. */
uint32_t le_alsa_periods_from_env(const char* value, uint32_t fallback) {
  if (value == NULL || value[0] == '\0') return fallback;
  /* strtol, not atoi: atoi is undefined behaviour on input that overflows
   * int, and this is operator-typed text. strtol saturates to LONG_MIN/MAX,
   * which the clamp below folds to the right bound either way. */
  const long p = strtol(value, NULL, 10);
  uint32_t used;
  if (p < 2) {
    used = 2u;
  } else if (p > 8) {
    used = 8u;
  } else {
    used = (uint32_t)p;
  }
  if (p < 2 || p > 8) {
    fprintf(stderr,
            "segno/alsa SEGNO_ALSA_PERIODS=\"%s\" out of range [2,8]; "
            "using %u\n",
            value, used);
  }
  return used;
}

/* Opens (but does not start) the miniaudio device. On success fills *out with
 * the negotiated parameters and leaves engine->device / engine->context live;
 * on failure releases everything and returns an le_result error. */
static int32_t le_miniaudio_open(le_engine* engine, const le_config* config,
                                 le_device_open_result* out) {
  /* Capture and playback widths may differ (e.g. 2-in / 4-out). An unset (0)
   * count tells miniaudio to open the device's native channel count, so a
   * multichannel interface comes up with all its channels; the negotiated
   * counts are read back after init. */
  int in_channels = config->input_channels > 0 ? config->input_channels : 0;
  int out_channels = config->output_channels > 0 ? config->output_channels : 0;
  if (in_channels > LE_MAX_CHANNELS) in_channels = LE_MAX_CHANNELS;
  if (out_channels > LE_MAX_CHANNELS) out_channels = LE_MAX_CHANNELS;

  ma_device_config cfg = ma_device_config_init(ma_device_type_duplex);
  cfg.capture.format = ma_format_f32;
  cfg.capture.channels = (ma_uint32)in_channels;
  cfg.playback.format = ma_format_f32;
  cfg.playback.channels = (ma_uint32)out_channels;
  cfg.sampleRate = config->sample_rate > 0 ? (ma_uint32)config->sample_rate : 0;
  if (config->buffer_frames > 0) {
    cfg.periodSizeInFrames = (ma_uint32)config->buffer_frames;
    cfg.periods = 2;
#if defined(__linux__)
    /* Appliance tunable: buffer depth (period count) for the direct-ALSA duplex.
     * miniaudio starts capture immediately but leaves playback to auto-start once
     * start_threshold is buffered, on a buffer only `periods` deep. Upstream pins
     * that threshold at 2 periods however deep the ring is; the SEGNO patch (#809)
     * in ma_device_init_by_type__alsa raises it to half the ring, still floored at
     * the two periods full-duplex needs — so it only moves at all from `periods`
     * >= 5, and is 4 periods at the appliance's shipped 8. That is what makes this
     * knob buy a playback cushion and not capture depth alone.
     *
     * At tiny periods (64 frames) a 2-period buffer runs the playback write side
     * right at the underrun edge: on an unlucky startup phase the capture->playback
     * monitoring delay oscillates near-empty and sounds "robotic" (no XRUN — it
     * never quite underruns). A deeper buffer gives the write side a stable cushion
     * so writei always lands a clean full period, at the cost of a little (stable)
     * output latency. Env-gated so it can be swept live on the device; default 2
     * keeps the shipping desktop/JACK behaviour untouched. */
    {
      const char* periods_env = getenv("SEGNO_ALSA_PERIODS");
      cfg.periods =
          (ma_uint32)le_alsa_periods_from_env(periods_env, cfg.periods);
    }
#endif
  }
  cfg.dataCallback = data_callback;
  cfg.notificationCallback = notification_callback;
  cfg.pUserData = engine;
  /* Force plain readi/writei on ALSA (no MMAP). Only the ALSA backend reads this
   * field (ignored by JACK/CoreAudio/WASAPI). On the direct-ALSA appliance,
   * miniaudio's MMAP *duplex* read/write loop stalls in poll() — the device runs
   * (hardware pointer advances) but not one frame is read/written — whereas the
   * readi/writei path pumps correctly (verified against arecord). MMAP's only win
   * is a marginal CPU saving, irrelevant here. */
  cfg.alsa.noMMap = MA_TRUE;
#if defined(__linux__)
  /* Appliance (SEGNO_ALSA_ONLY): open the card EXCLUSIVELY (raw "hw:") rather
   * than miniaudio's default shared mode, which on ALSA routes through the dmix
   * (playback) / dsnoop (capture) plugins. Those plugins fail / misbehave for
   * this duplex USB interface ("dsnoop unable to open slave", capture avail stuck
   * at 0), whereas the raw hw device works perfectly (verified with speaker-test
   * + arecord). Single-app appliance, so exclusive access is correct anyway. Not
   * applied on macOS/Windows (there exclusive maps to WASAPI-exclusive / CoreAudio
   * hog mode, a behaviour change we don't want on the shipping desktop app). */
  if (getenv("SEGNO_ALSA_ONLY") != NULL) {
    cfg.capture.shareMode = ma_share_mode_exclusive;
    cfg.playback.shareMode = ma_share_mode_exclusive;
  }
#endif

  /* An explicit context lets us pick the backend (see below) and resolve a
   * pinned/loopback device id. We always open one; a detected loopback device
   * (use_loopback_capture) or a device pinned by id is resolved against it. */
  const int want_playback_pin = config->playback_device_id[0] != '\0';
  const int want_capture_pin = config->capture_device_id[0] != '\0';
  ma_context* pContext = NULL;
  engine->capture_id_set = 0;
  engine->playback_id_set = 0;

  /* Per-OS backend preference + pre-context-init hook. Linux prefers
   * {jack, pulseaudio, alsa} and forces the PipeWire quantum; every other
   * platform keeps miniaudio's default backend priority and does nothing here. */
  const ma_backend* p_backends = NULL;
  ma_uint32 backend_count = 0;
  le_platform_backends(&p_backends, &backend_count);
  le_platform_before_context_init(config);

  /* Always open a context so the backend preference takes effect (it is also
   * needed to resolve a pinned/loopback device id). */
  if (ma_context_init(p_backends, backend_count, NULL, &engine->context) ==
      MA_SUCCESS) {
    engine->context_initialised = 1;
    pContext = &engine->context;
    if (config->use_loopback_capture) {
      /* Loopback capture overrides an explicit capture device id. */
      le_loopback_info info;
      le_find_loopback(&engine->context, &info, &engine->capture_id);
      if (info.available && info.device_name[0] != '\0') {
        cfg.capture.pDeviceID = &engine->capture_id;
        engine->capture_id_set = 1;
      }
    } else if (want_capture_pin) {
      if (le_resolve_device_id(&engine->context, /*capture=*/1,
                               config->capture_device_id, &engine->capture_id)) {
        cfg.capture.pDeviceID = &engine->capture_id;
        engine->capture_id_set = 1;
      }
    }
    if (want_playback_pin) {
      if (le_resolve_device_id(&engine->context, /*capture=*/0,
                               config->playback_device_id,
                               &engine->playback_id)) {
        cfg.playback.pDeviceID = &engine->playback_id;
        engine->playback_id_set = 1;
      }
    }
  }

  /* Open the device in shared mode (miniaudio's default on every backend). */
  ma_result init_result = ma_device_init(pContext, &cfg, &engine->device);
  if (init_result != MA_SUCCESS) {
    le_uninit_context(engine);
    return LE_ERR_DEVICE;
  }
  engine->device_initialised = 1;
#if LE_CALLBACK_TELEMETRY
  /* Install the backend-dropout hook (#722) the moment a device exists and
   * before it can be started, so no -EPIPE recovery is ever missed. Idempotent
   * and never retracted — see le_miniaudio_install_xrun_hook. */
  le_miniaudio_install_xrun_hook();
#endif

  /* Negotiated parameters (they may differ from requested). Channel counts are
   * clamped to the mask width the rest of the engine routes within. */
  int32_t neg_in = (int32_t)engine->device.capture.channels;
  int32_t neg_out = (int32_t)engine->device.playback.channels;
  if (neg_in > LE_MAX_CHANNELS) neg_in = LE_MAX_CHANNELS;
  if (neg_out > LE_MAX_CHANNELS) neg_out = LE_MAX_CHANNELS;
  out->sample_rate = (int32_t)engine->device.sampleRate;
  out->input_channels = neg_in;
  out->output_channels = neg_out;
  out->buffer_frames =
      (int32_t)engine->device.playback.internalPeriodSizeInFrames;
  const uint32_t play_rate = engine->device.playback.internalSampleRate;
  uint32_t periods = engine->device.playback.internalPeriods;
  if (engine->device.pContext->backend == ma_backend_alsa && periods > 2) {
    /* The duplex loop holds the ring as full as it was when playback started:
     * two periods, or half of it (the start threshold, SEGNO PATCH #809). */
    periods = periods > 4 ? periods / 2 : 2;
  }
  out->output_latency_frames =
      play_rate > 0
          ? (int32_t)((uint64_t)engine->device.playback
                          .internalPeriodSizeInFrames *
                      periods * engine->device.sampleRate / play_rate)
          : 0;
  strncpy(out->device_name, engine->device.playback.name,
          sizeof(out->device_name) - 1);
  out->device_name[sizeof(out->device_name) - 1] = '\0';
  /* On ALSA miniaudio reads the name by opening the device a second time. That
   * fails while we hold it exclusively, and it then names every chosen card
   * "Playback Device" (SEG-316). The interface's settings are saved under this
   * name, so take the one the device list shows. */
  if (engine->device.pContext->backend == ma_backend_alsa &&
      engine->playback_id_set &&
      strcmp(out->device_name, "Playback Device") == 0) {
    FILE* cards = fopen("/proc/asound/cards", "r");
    if (cards != NULL) {
      le_alsa_card_name_for_uid(cards, engine->playback_id.alsa,
                                out->device_name, sizeof(out->device_name));
      fclose(cards);
    }
  }
  return LE_OK;
}

/* Starts the real-time callback. Publishes device-present + running on success;
 * on failure the caller (le_engine_start) invokes close() to release. */
static int32_t le_miniaudio_start(le_engine* engine) {
  /* Promote the (idle) audio worker to real-time before it starts, so its first
   * reads run at the right priority (see le_platform_after_device_open). */
  le_platform_after_device_open(engine);
  engine->rt_stack_ready = 0; /* the device thread prefaults its stack first */
  if (ma_device_start(&engine->device) != MA_SUCCESS) {
    return LE_ERR_DEVICE;
  }
  le_engine_mark_started(engine);
  return LE_OK;
}

/* Stops + fully releases the device. The running/present flags and the per-OS
 * teardown hook are reset by le_engine_stop above the seam. For miniaudio,
 * le_miniaudio_close stops (explicitly — see the note there) then releases, so
 * stop() and close() coincide and stop() just delegates. */
static int32_t le_miniaudio_stop(le_engine* engine) {
  le_miniaudio_close(engine);
  return LE_OK;
}

const le_device_backend le_miniaudio_backend = {
    .open = le_miniaudio_open,
    .start = le_miniaudio_start,
    .stop = le_miniaudio_stop,
    .close = le_miniaudio_close,
};
