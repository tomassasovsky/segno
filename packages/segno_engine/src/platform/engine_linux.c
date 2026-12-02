/*
 * engine_linux.c — Linux implementation of the engine platform seam
 * (engine_platform.h).
 *
 * Linux carries two real capabilities the portable core does not: a backend
 * preference (JACK first, since miniaudio's PulseAudio backend returns silent
 * capture under PipeWire's pulse emulation) plus PipeWire quantum forcing, and
 * JACK port-pinning that repins our ports to the user-selected interface. The
 * whole file is wrapped in `#if defined(__linux__)` so it compiles to a
 * near-empty object on macOS/Windows — a dummy typedef in the `#else` keeps the
 * translation unit non-empty (an entirely #if'd-out TU is UB in ISO C and warns
 * under -Wempty-translation-unit / -pedantic).
 */
#if defined(__linux__)

/* pthread_getattr_np (the audio thread's stack, le_prepare_thread_stack). */
#ifndef _GNU_SOURCE
#define _GNU_SOURCE 1
#endif

#include <dlfcn.h>
#include <link.h>      /* dl_iterate_phdr: the objects' .bss (rt prefault) */
#include <errno.h>
#include <pthread.h>   /* pthread_setschedparam, pthread_once, pthread_atfork */
#include <sched.h>     /* SCHED_FIFO, struct sched_param */
#include <stdatomic.h> /* the fork counter */
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>     /* madvise for the code and stack prefault */
#include <sys/stat.h>  /* stat() — probe /proc/asound/cardN pcm direction */
#include <unistd.h>    /* sysconf(_SC_PAGESIZE) */

#include <linux/futex.h> /* FUTEX_WAIT_PRIVATE, FUTEX_WAKE_PRIVATE (#1515) */
#include <sys/syscall.h> /* SYS_mlock2, SYS_futex */
#ifndef MLOCK_ONFAULT
#define MLOCK_ONFAULT 1 /* kernel ABI; older libc headers lack the name */
#endif

#include "engine_internal.h"  /* le_engine_process: a probe address in the engine */
#include "engine_platform.h"  /* the seam */
#include "engine_workers.h"   /* LE_FX_WORKER_PRIO */

/* The top of the audio thread's stack that is faulted in and locked before the
 * device starts. data_callback touches 256 KB below ITS frame
 * (engine_miniaudio.c), and that frame sits under miniaudio's worker and
 * thread-start frames, so the locked range reaches 64 KB further than the
 * touched one, which keeps every touched page inside it. */
#define LE_RT_STACK_LOCK_BYTES ((size_t)320 * 1024)
static void le_prepare_thread_stack(pthread_t thread, size_t bytes);
#include "engine_private.h"   /* struct le_engine, enumerate_devices, store_i32;
                               * le_config / le_device_info / LE_MAX_CHANNELS /
                               * LE_OK + ma_backend arrive transitively */

/* Test-only override of the pin below: <0 means "read the environment" (the
 * shipping behaviour, and the value in every non-test process). See
 * le_platform_set_alsa_only_for_test. */
static int g_alsa_only_override = -1;

/* The appliance sets SEGNO_ALSA_ONLY (via the kiosk launcher): a single app owns
 * the card with no PipeWire/JACK/Pulse in the image, so we drive ALSA directly
 * for the lowest latency and zero IPC, and skip all the PipeWire quantum plumbing.
 * Read once and cache — the env does not change over a process's life. */
static int le_alsa_only(void) {
  /* Checked BEFORE the cache, deliberately. The cache is a function-static
   * primed on the first call anywhere in the process, so by the time a test
   * wants the other value it is already frozen — putenv/setenv at that point is
   * a silent no-op, and so is setenv in a fork()ed child, which inherits the
   * primed cache. The override is the only way to ask this question twice. */
  if (g_alsa_only_override >= 0) return g_alsa_only_override;
  static int cached = -1;
  if (cached < 0) {
    const char* v = getenv("SEGNO_ALSA_ONLY");
    cached = (v != NULL && v[0] != '\0' && v[0] != '0') ? 1 : 0;
  }
  return cached;
}

void le_platform_set_alsa_only_for_test(int state) {
  g_alsa_only_override = state;
}

/* Force PipeWire's global graph quantum to `frames` (0 restores the dynamic
 * quantum). The per-app PIPEWIRE_QUANTUM env wins only on the first connection
 * and loses to another driver's quantum on a reopen, so we force it globally.
 * Best-effort: pw-metadata ships with PipeWire; if it is missing or fails, the
 * env remains the fallback, so a discarded result is intentional. */
static void le_pipewire_force_quantum(int frames) {
  char cmd[160];
  snprintf(cmd, sizeof(cmd),
           "pw-metadata -n settings 0 clock.force-quantum %d >/dev/null 2>&1",
           frames);
  (void)system(cmd);
}

/* JACK port flags (jack/types.h). */
#define LE_JACK_INPUT 0x1UL
#define LE_JACK_OUTPUT 0x2UL
#define LE_JACK_PHYSICAL 0x4UL
/* jack_client_open option: never auto-start a JACK server for a transient probe. */
#define LE_JACK_NO_START_SERVER 0x1
/* Well-known JACK metadata key (jack/metadata.h) — PipeWire publishes a node's
 * description here, giving us "Scarlett 4i4 USB" instead of the raw node id. */
#define LE_JACK_PRETTY_NAME "http://jackaudio.org/metadata/pretty-name"

/* The trailing decimal index of a port name (e.g. "…AUX10" -> 10), or -1 when it
 * has none — used to sort ports numerically rather than by registration order. */
static long le_trailing_int(const char* s) {
  size_t end = strlen(s);
  size_t i = end;
  while (i > 0 && s[i - 1] >= '0' && s[i - 1] <= '9') --i;
  return i < end ? strtol(s + i, NULL, 10) : -1;
}

/* Reconnects our `count` JACK ports (ppPorts) to the selected device's ports
 * whose name begins with `prefix` ("<name>:capture_" / ":playback_"), in order,
 * dropping miniaudio's aggregate auto-connections; the rest are left silent.
 * Returns the device's matching port count (so the caller can publish it as the
 * channel count). `flags` selects which device ports to match; `we_are_src`
 * is 1 for playback (our port -> device), 0 for capture (device -> our port). */
typedef const char** (*le_jack_get_ports_t)(void*, const char*, const char*,
                                            unsigned long);
typedef int (*le_jack_link_t)(void*, const char*, const char*);
typedef const char* (*le_jack_pname_t)(void*);
typedef const char** (*le_jack_conns_t)(void*, void*);
typedef void (*le_jack_free_t)(void*);

static int32_t le_jack_rewire(void* client, le_jack_get_ports_t get_ports,
                              le_jack_link_t connect_port,
                              le_jack_link_t disconnect_port,
                              le_jack_pname_t port_name,
                              le_jack_conns_t port_conns, le_jack_free_t jfree,
                              void** ppPorts, int32_t count, const char* prefix,
                              unsigned long flags, int we_are_src) {
  const char** all = get_ports(client, NULL, NULL, flags);
  if (all == NULL) return 0;
  const char* match[LE_MAX_CHANNELS];
  int32_t m = 0;
  const size_t plen = strlen(prefix);
  for (int k = 0; all[k] != NULL && m < LE_MAX_CHANNELS; ++k) {
    if (strncmp(all[k], prefix, plen) == 0) match[m++] = all[k];
  }
  /* jack_get_ports returns registration order, not numeric — sort by the port
   * name's trailing index (e.g. AUX2 before AUX10) so channel i maps to the i-th
   * physical channel. Names without a trailing number keep their order (stable
   * insertion sort), covering FL/FR-style ports. */
  for (int32_t a = 1; a < m; ++a) {
    const char* key = match[a];
    const long kn = le_trailing_int(key);
    int32_t b = a - 1;
    while (b >= 0 && le_trailing_int(match[b]) > kn) {
      match[b + 1] = match[b];
      --b;
    }
    match[b + 1] = key;
  }
  for (int32_t i = 0; i < count; ++i) {
    void* port = ppPorts[i];
    if (port == NULL) continue;
    const char* mine = port_name(port);
    const char** cur = port_conns(client, port);
    if (cur != NULL) {
      for (int j = 0; cur[j] != NULL; ++j) {
        if (we_are_src) {
          disconnect_port(client, mine, cur[j]);
        } else {
          disconnect_port(client, cur[j], mine);
        }
      }
      jfree((void*)cur);
    }
    if (i < m) {
      if (we_are_src) {
        connect_port(client, mine, match[i]);
      } else {
        connect_port(client, match[i], mine);
      }
    }
  }
  jfree((void*)all);
  return m;
}

/* miniaudio's JACK backend auto-connects our ports to ALL physical system ports
 * — every device PipeWire aggregates — so on a multi-device box our channels
 * land on the wrong hardware (a webcam mic on input 0, etc.). Rewire our ports
 * to connect ONLY to the user-selected device's "<name>:capture_*" /
 * ":playback_*" ports (skipping its monitor ports), in order, and publish that
 * device's channel count, so the mapping and the exposed channel count match the
 * interface like on CoreAudio. Best-effort: leaves the default auto-connections
 * if anything is unavailable. */
static void le_jack_pin_to_device(le_engine* engine, const le_config* config) {
  if (!engine->context_initialised ||
      engine->context.backend != ma_backend_jack) {
    return;
  }
  void* client = engine->device.jack.pClient;
  if (client == NULL) return;

  void* lib = dlopen("libjack.so.0", RTLD_NOW | RTLD_LOCAL);
  if (lib == NULL) lib = dlopen("libjack.so", RTLD_NOW | RTLD_LOCAL);
  if (lib == NULL) return;

  le_jack_get_ports_t get_ports =
      (le_jack_get_ports_t)dlsym(lib, "jack_get_ports");
  le_jack_link_t connect_port = (le_jack_link_t)dlsym(lib, "jack_connect");
  le_jack_link_t disconnect_port = (le_jack_link_t)dlsym(lib, "jack_disconnect");
  le_jack_pname_t port_name = (le_jack_pname_t)dlsym(lib, "jack_port_name");
  le_jack_conns_t port_conns =
      (le_jack_conns_t)dlsym(lib, "jack_port_get_all_connections");
  le_jack_free_t jfree = (le_jack_free_t)dlsym(lib, "jack_free");

  if (get_ports && connect_port && disconnect_port && port_name && port_conns &&
      jfree) {
    /* The selected device id IS the JACK client/node name (that is how
     * le_platform_enumerate_devices reports it), so the port prefix is just
     * "<id>:capture_" / "<id>:playback_" — no name resolution needed. An empty
     * id (system default) or a stale non-JACK id simply matches no ports, and
     * le_jack_rewire leaves miniaudio's default auto-connections in place. */
    char prefix[300];

    const char* cap_id = config->capture_device_id;
    if (cap_id != NULL && cap_id[0] != '\0') {
      snprintf(prefix, sizeof(prefix), "%s:capture_", cap_id);
      int32_t m = le_jack_rewire(
          client, get_ports, connect_port, disconnect_port, port_name,
          port_conns, jfree, (void**)engine->device.jack.ppPortsCapture,
          engine->in_channels, prefix, LE_JACK_OUTPUT, /*we_are_src=*/0);
      if (m > 0 && m <= engine->in_channels) {
        store_i32(&engine->a_in_channels, m);
      }
    }

    const char* play_id = config->playback_device_id;
    if (play_id != NULL && play_id[0] != '\0') {
      snprintf(prefix, sizeof(prefix), "%s:playback_", play_id);
      int32_t m = le_jack_rewire(
          client, get_ports, connect_port, disconnect_port, port_name,
          port_conns, jfree, (void**)engine->device.jack.ppPortsPlayback,
          engine->out_channels, prefix, LE_JACK_INPUT, /*we_are_src=*/1);
      if (m > 0 && m <= engine->out_channels) {
        store_i32(&engine->a_out_channels, m);
      }
    }
  }
  dlclose(lib);
}

/* ---- platform seam ---- */

/* JACK entry points used only for enumeration (opened transiently, separate from
 * the engine's own client). jack_client_open is variadic in the header, but we
 * pass no variadic args, so a fixed 3-arg pointer is ABI-correct. The metadata
 * trio is optional — older libjack lacks it — so each is NULL-guarded. */
typedef void* (*le_jack_open_t)(const char*, int, int*);
typedef int (*le_jack_close_t)(void*);
typedef char* (*le_jack_uuid_for_name_t)(void*, const char*);
typedef int (*le_jack_uuid_parse_t)(const char*, uint64_t*);
typedef int (*le_jack_get_prop_t)(uint64_t, const char*, char**, char**);

/* Resolve a JACK client/node's friendly name via its pretty-name metadata
 * (PipeWire publishes node.description there). Leaves out[0]='\0' if the
 * metadata API or the property is absent, so the caller can fall back. */
static void le_jack_pretty_name(void* client, const char* node,
                                le_jack_uuid_for_name_t uuid_for_name,
                                le_jack_uuid_parse_t uuid_parse,
                                le_jack_get_prop_t get_prop,
                                le_jack_free_t jfree, char* out, size_t cap) {
  out[0] = '\0';
  if (!uuid_for_name || !uuid_parse || !get_prop) return;
  char* uuid_str = uuid_for_name(client, node);
  if (uuid_str == NULL) return;
  uint64_t uuid = 0;
  if (uuid_parse(uuid_str, &uuid) == 0) {
    char* value = NULL;
    char* type = NULL;
    if (get_prop(uuid, LE_JACK_PRETTY_NAME, &value, &type) == 0 &&
        value != NULL) {
      strncpy(out, value, cap - 1);
      out[cap - 1] = '\0';
    }
    if (value) jfree(value);
    if (type) jfree(type);
  }
  jfree(uuid_str);
}

/* Lowest PCM device index on ALSA card `card` that has a stream in the requested
 * direction, or -1 if none — probed from /proc/asound/cardN/pcm<dev><c|p>. */
static int le_alsa_card_pcm_dev(int card, int capture) {
  const char suffix = capture ? 'c' : 'p';
  for (int dev = 0; dev < 8; ++dev) {
    char path[64];
    struct stat st;
    snprintf(path, sizeof(path), "/proc/asound/card%d/pcm%d%c", card, dev,
             suffix);
    if (stat(path, &st) == 0) return dev;
  }
  return -1;
}

/* ---- ALSA channel-count probe ----
 *
 * /proc/asound says a card EXISTS and which directions it has, but never how
 * WIDE it is: no file under /proc/asound/cardN carries a channel count for a
 * device that is not currently streaming. The count lives in the PCM's
 * hardware-parameter space, so the only way to learn it is to open the device
 * and ask it.
 *
 * libasound is dlopen'd rather than linked, exactly as this file already
 * reaches libjack and as miniaudio reaches its own ALSA backend — the Linux
 * engine link line is `-lpthread -lm -ldl` and this must not add to it. A
 * missing or unusable libasound leaves every count at 0 (UNKNOWN), which the
 * picker renders as "no readout" rather than as a zero.
 */

/* snd_pcm_stream_t values and the open mode we want (alsa/pcm.h). */
#define LE_SND_PCM_STREAM_PLAYBACK 0
#define LE_SND_PCM_STREAM_CAPTURE 1
#define LE_SND_PCM_NONBLOCK 0x00000001

/* snd_pcm_t / snd_pcm_hw_params_t are opaque to callers, so `void*` here is the
 * whole of their public shape — no ALSA headers needed to call through them. */
typedef int (*le_snd_open_t)(void**, const char*, int, int);
typedef int (*le_snd_close_t)(void*);
typedef int (*le_snd_hwp_malloc_t)(void**);
typedef void (*le_snd_hwp_free_t)(void*);
typedef int (*le_snd_hwp_any_t)(void*, void*);
typedef int (*le_snd_hwp_chan_max_t)(const void*, unsigned int*);
/* snd_lib_error_set_handler; NULL restores libasound's default handler. */
typedef void (*le_snd_err_fn_t)(const char*, int, const char*, int,
                                const char*, ...);
typedef int (*le_snd_err_set_t)(le_snd_err_fn_t);

/* The libasound entry points the probe needs. `lib == NULL` means "ALSA
 * unavailable" and makes every probe answer 0 — enumeration itself still
 * succeeds, since a card list without widths is strictly better than no card
 * list. */
typedef struct le_alsa_syms {
  void* lib;
  le_snd_open_t pcm_open;
  le_snd_close_t pcm_close;
  le_snd_hwp_malloc_t hwp_malloc;
  le_snd_hwp_free_t hwp_free;
  le_snd_hwp_any_t hwp_any;
  le_snd_hwp_chan_max_t hwp_chan_max;
  le_snd_err_set_t err_set; /* optional — probe still works without it */
} le_alsa_syms;

static void le_alsa_syms_resolve(le_alsa_syms* s) {
  memset(s, 0, sizeof(*s));
  s->lib = dlopen("libasound.so.2", RTLD_NOW | RTLD_LOCAL);
  if (s->lib == NULL) s->lib = dlopen("libasound.so", RTLD_NOW | RTLD_LOCAL);
  if (s->lib == NULL) return;
  s->pcm_open = (le_snd_open_t)dlsym(s->lib, "snd_pcm_open");
  s->pcm_close = (le_snd_close_t)dlsym(s->lib, "snd_pcm_close");
  s->hwp_malloc = (le_snd_hwp_malloc_t)dlsym(s->lib, "snd_pcm_hw_params_malloc");
  s->hwp_free = (le_snd_hwp_free_t)dlsym(s->lib, "snd_pcm_hw_params_free");
  s->hwp_any = (le_snd_hwp_any_t)dlsym(s->lib, "snd_pcm_hw_params_any");
  s->hwp_chan_max =
      (le_snd_hwp_chan_max_t)dlsym(s->lib, "snd_pcm_hw_params_get_channels_max");
  s->err_set = (le_snd_err_set_t)dlsym(s->lib, "snd_lib_error_set_handler");
  if (!s->pcm_open || !s->pcm_close || !s->hwp_malloc || !s->hwp_free ||
      !s->hwp_any || !s->hwp_chan_max) {
    dlclose(s->lib);
    memset(s, 0, sizeof(*s)); /* partial resolve == unusable, same as absent */
  }
}

/* Resolved once and kept for the life of the process — deliberately never
 * dlclosed. snd_pcm_open builds libasound's global config tree (it parses
 * alsa.conf) and caches it behind a library global; unloading the library drops
 * that global without freeing the tree, so a dlopen/dlclose per enumeration
 * would orphan a fresh copy on every pass. Holding the handle keeps ALSA's
 * cache alive to be reused instead, and also skips re-relocating the library. */
static le_alsa_syms le_alsa_syms_resolved;

static void le_alsa_syms_once(void) {
  le_alsa_syms_resolve(&le_alsa_syms_resolved);
}

static const le_alsa_syms* le_alsa_syms_get(void) {
  /* Once, under pthread_once: device open calls it on the control thread,
   * and the interface-input calls (#1646) on a Dart worker thread. */
  static pthread_once_t once = PTHREAD_ONCE_INIT;
  pthread_once(&once, le_alsa_syms_once);
  return &le_alsa_syms_resolved;
}

/* Swallows the probe's own ALSA diagnostics. Installed only around the open and
 * removed straight after, so the engine's real device opens keep the default
 * handler and still report failures. */
static void le_alsa_quiet(const char* file, int line, const char* function,
                          int err, const char* fmt, ...) {
  (void)file;
  (void)line;
  (void)function;
  (void)err;
  (void)fmt;
}

/* The widest channel count hw:<card>,<dev> can carry in `capture`'s direction,
 * or 0 when the card cannot be asked. Opens real hardware — go through
 * le_alsa_channels_cached rather than calling this per enumeration. */
static int32_t le_alsa_pcm_channels_max(const le_alsa_syms* s, int card,
                                        int dev, int capture) {
  if (s->lib == NULL) return 0;
  /* hw: — the raw device, the same one the id ":<card>,<dev>" opens. Going
   * through plughw/default would answer about a conversion plugin's arbitrary
   * capabilities, not about the hardware the user picked. */
  char name[32];
  snprintf(name, sizeof(name), "hw:%d,%d", card, dev);

  void* pcm = NULL;
  const int stream =
      capture ? LE_SND_PCM_STREAM_CAPTURE : LE_SND_PCM_STREAM_PLAYBACK;
  /* Non-blocking, so a card someone else already holds fails fast with -EBUSY
   * instead of parking enumeration on it. On the appliance that other holder is
   * our OWN engine, and a running engine already publishes its negotiated count
   * through the status snapshot — so the picker has a count either way, and the
   * probe only has to answer for cards that are idle.
   *
   * A busy card is an ordinary, expected outcome here, not a fault, so mute
   * libasound's default handler across the open — it would otherwise write an
   * "open ... failed: Device or resource busy" line to stderr for the streaming
   * card every time the list is refreshed. Restored (NULL = default) straight
   * after, so this never hides a failure on the engine's own open path. */
  if (s->err_set != NULL) s->err_set(le_alsa_quiet);
  const int rc = s->pcm_open(&pcm, name, stream, LE_SND_PCM_NONBLOCK);
  if (s->err_set != NULL) s->err_set(NULL);
  if (rc < 0) return 0;

  int32_t channels = 0;
  void* params = NULL;
  if (s->hwp_malloc(&params) >= 0) {
    unsigned int value = 0;
    /* _any fills params with the device's FULL capability space, nothing
     * narrowed down yet — which is the question being asked here: how wide can
     * this card go, not how wide some stream happens to be configured. */
    if (s->hwp_any(pcm, params) >= 0 && s->hwp_chan_max(params, &value) >= 0) {
      /* A driver that answers with more channels than any device could have
       * (the ALSA "unlimited" placeholder is 10000, and plugin devices do use
       * it) has told us nothing, so keep 0 = UNKNOWN rather than print it.
       * MA_MAX_CHANNELS is also the ceiling test_enumerate_devices_runs holds
       * enumeration to, so bounding here keeps that invariant true by
       * construction on this path. */
      if (value > 0 && value <= MA_MAX_CHANNELS) channels = (int32_t)value;
    }
    s->hwp_free(params);
  }
  s->pcm_close(pcm);
  return channels;
}

/* ---- width memo ----
 *
 * The picker re-enumerates on a 1s timer, through a synchronous FFI call on the
 * UI isolate, in both directions per tick. Probing from there unconditionally
 * would open every card's /dev/snd node ~2N times a second on that thread — a
 * recurring stall on a Pi, where a USB card's open path runs control transfers,
 * and a repeated intrusion on the very device the engine is streaming.
 *
 * A card's width cannot change while the card is present, so it is asked once
 * and remembered. Identity is (card, dev, direction) PLUS the card's name,
 * because ALSA reuses card indices: unplugging one interface and plugging
 * another can hand index 1 back with different hardware behind it, and the name
 * change is what catches that.
 *
 * UNKNOWN (0) is cached too — otherwise the busy streaming card, the exact case
 * the storm was worst for, would be re-probed on every tick forever. It is
 * retried every LE_ALSA_RETRY_EVERY passes so a card that was merely busy
 * becomes knowable once the engine lets go, without a clock and at ~1/64 of the
 * cost. In the meantime the running device's count still reaches the UI through
 * the engine's status snapshot.
 */
#define LE_ALSA_MEMO_MAX 16
#define LE_ALSA_RETRY_EVERY 64

typedef struct le_alsa_memo {
  int used;
  int card;
  int dev;
  int capture;
  char name[64];
  int32_t channels;
  unsigned probed_at; /* le_alsa_enum_seq when this was last probed */
} le_alsa_memo;

/* Bumped once per enumeration pass; the only "time" the retry rule needs. */
static unsigned le_alsa_enum_seq;

static int32_t le_alsa_channels_cached(const le_alsa_syms* s, int card, int dev,
                                       int capture, const char* name) {
  static le_alsa_memo memo[LE_ALSA_MEMO_MAX];
  le_alsa_memo* slot = NULL;
  for (int i = 0; i < LE_ALSA_MEMO_MAX; ++i) {
    if (!memo[i].used) {
      if (slot == NULL) slot = &memo[i]; /* first free, in case we miss */
      continue;
    }
    if (memo[i].card == card && memo[i].dev == dev &&
        memo[i].capture == capture) {
      if (strncmp(memo[i].name, name, sizeof(memo[i].name) - 1) != 0) {
        slot = &memo[i]; /* index reused by different hardware — re-probe */
        break;
      }
      /* A known width is final; an UNKNOWN gets another chance periodically. */
      if (memo[i].channels > 0 ||
          le_alsa_enum_seq - memo[i].probed_at < LE_ALSA_RETRY_EVERY) {
        return memo[i].channels;
      }
      slot = &memo[i];
      break;
    }
  }

  const int32_t channels = le_alsa_pcm_channels_max(s, card, dev, capture);
  /* More cards than slots is not expected; such a card simply goes unmemoized
   * rather than evicting a live entry. */
  if (slot != NULL) {
    slot->used = 1;
    slot->card = card;
    slot->dev = dev;
    slot->capture = capture;
    strncpy(slot->name, name, sizeof(slot->name) - 1);
    slot->name[sizeof(slot->name) - 1] = '\0';
    slot->channels = channels;
    slot->probed_at = le_alsa_enum_seq;
  }
  return channels;
}

/* Appliance ALSA enumeration: one clean entry per real sound card from
 * /proc/asound/cards (e.g. "Scarlett 4i4 USB"), NOT the ALSA PCM-hint namespace
 * (default, sysdefault, plughw, dmix, front, surround40, samplerate, speex, ...)
 * which is the clutter miniaudio would otherwise surface. The id is
 * ":<card>,<dev>", which is exactly the token miniaudio's simplified ALSA
 * enumeration produces for that hardware device, so le_resolve_device_id still
 * pins it and it opens the raw device directly. Cards without a PCM in the
 * requested direction (HDMI has no capture, say) are skipped. */
static int le_alsa_enumerate_cards(le_device_info* out, int32_t max,
                                   int32_t* count, int capture) {
  *count = 0;
  FILE* f = fopen("/proc/asound/cards", "r");
  if (f == NULL) return 0;

  /* Process-lifetime handle; the memo below keeps the actual probing rare. */
  const le_alsa_syms* alsa = le_alsa_syms_get();
  ++le_alsa_enum_seq;

  char line[512];
  int32_t n = 0;
  while (n < max && fgets(line, sizeof(line), f) != NULL) {
    /* Card header lines start with the index: " 2 [USB    ]: USB-Audio - Name".
     * The indented continuation line (the longname) has no leading digit. */
    const char* p = line;
    while (*p == ' ') ++p;
    if (*p < '0' || *p > '9') continue;
    const int card = (int)strtol(p, NULL, 10);
    if (card < 0) continue;

    /* Card name = text after " - " (the driver's card name, e.g. the friendly
     * interface name), trimmed. */
    char* name = strstr(line, " - ");
    if (name == NULL) continue;
    name += 3;
    size_t len = strlen(name);
    while (len > 0 && (name[len - 1] == '\n' || name[len - 1] == '\r' ||
                       name[len - 1] == ' ')) {
      name[--len] = '\0';
    }
    if (len == 0) continue;

    /* Drop the SoC HDMI audio outputs — a live-looping appliance routes through
     * its audio interface, not the display's HDMI audio, so they are only clutter
     * in the picker. Matched by the vc4-hdmi card name. */
    if (strstr(line, "vc4-hdmi") != NULL || strstr(line, "vc4hdmi") != NULL) {
      continue;
    }

    const int dev = le_alsa_card_pcm_dev(card, capture);
    if (dev < 0) continue; /* no PCM in this direction on this card */

    le_device_info* d = &out[n];
    memset(d, 0, sizeof(*d));
    snprintf(d->id, sizeof(d->id), ":%d,%d", card, dev);
    strncpy(d->name, name, sizeof(d->name) - 1);
    d->name[sizeof(d->name) - 1] = '\0';
    /* Only the direction being enumerated — this card was listed because it has
     * a PCM in that direction, and it says nothing about the other one here.
     * Mirrors what the portable miniaudio path fills in device_info_copy. */
    if (capture) {
      d->input_channels =
          le_alsa_channels_cached(alsa, card, dev, capture, name);
    } else {
      d->output_channels =
          le_alsa_channels_cached(alsa, card, dev, capture, name);
    }
    ++n;
  }

  fclose(f);
  *count = n;
  return n > 0 ? 1 : 0;
}

static int le_jack_enumerate_devices(le_device_info* out, int32_t max,
                                     int32_t* count, int capture) {
  *count = 0;
  void* lib = dlopen("libjack.so.0", RTLD_NOW | RTLD_LOCAL);
  if (lib == NULL) lib = dlopen("libjack.so", RTLD_NOW | RTLD_LOCAL);
  if (lib == NULL) return 0; /* no JACK/PipeWire -> defer to ALSA enumeration */

  le_jack_open_t jopen = (le_jack_open_t)dlsym(lib, "jack_client_open");
  le_jack_close_t jclose = (le_jack_close_t)dlsym(lib, "jack_client_close");
  le_jack_get_ports_t get_ports =
      (le_jack_get_ports_t)dlsym(lib, "jack_get_ports");
  le_jack_free_t jfree = (le_jack_free_t)dlsym(lib, "jack_free");
  le_jack_uuid_for_name_t uuid_for_name =
      (le_jack_uuid_for_name_t)dlsym(lib, "jack_get_uuid_for_client_name");
  le_jack_uuid_parse_t uuid_parse =
      (le_jack_uuid_parse_t)dlsym(lib, "jack_uuid_parse");
  le_jack_get_prop_t get_prop =
      (le_jack_get_prop_t)dlsym(lib, "jack_get_property");

  if (!jopen || !jclose || !get_ports || !jfree) {
    dlclose(lib);
    return 0;
  }

  int status = 0;
  void* client = jopen("segno-enum", LE_JACK_NO_START_SERVER, &status);
  if (client == NULL) {
    dlclose(lib); /* server not running -> defer to ALSA enumeration */
    return 0;
  }

  /* One entry per real interface. capture wants the device's OUTPUT ports (it
   * produces audio into the graph), playback its INPUT ports; physical-only
   * keeps it to hardware, not app/monitor nodes. Group ports by their
   * "<node>:" prefix — that prefix is the id le_jack_pin_to_device pins by.
   * Grouping also yields the channel count for free: one physical port IS one
   * channel, so the size of each group is the device's width in this direction,
   * which is why the loop below counts as well as names. */
  const unsigned long flags =
      (capture ? LE_JACK_OUTPUT : LE_JACK_INPUT) | LE_JACK_PHYSICAL;
  const char** ports = get_ports(client, NULL, NULL, flags);

  int32_t n = 0;
  for (int k = 0; ports != NULL && ports[k] != NULL && n < max; ++k) {
    const char* colon = strchr(ports[k], ':');
    if (colon == NULL) continue;
    const size_t plen = (size_t)(colon - ports[k]);
    if (plen == 0 || plen >= sizeof(out[0].id)) continue;

    int32_t found = -1;
    for (int32_t d = 0; d < n; ++d) {
      if (strncmp(out[d].id, ports[k], plen) == 0 && out[d].id[plen] == '\0') {
        found = d;
        break;
      }
    }
    if (found >= 0) {
      if (capture) {
        out[found].input_channels++;
      } else {
        out[found].output_channels++;
      }
      continue;
    }

    le_device_info* dev = &out[n];
    memset(dev, 0, sizeof(*dev));
    memcpy(dev->id, ports[k], plen);
    dev->id[plen] = '\0';
    if (capture) {
      dev->input_channels = 1;
    } else {
      dev->output_channels = 1;
    }
    le_jack_pretty_name(client, dev->id, uuid_for_name, uuid_parse, get_prop,
                        jfree, dev->name, sizeof(dev->name));
    if (dev->name[0] == '\0') {
      strncpy(dev->name, dev->id, sizeof(dev->name) - 1);
      dev->name[sizeof(dev->name) - 1] = '\0';
    }
    ++n;
  }

  if (ports != NULL) jfree((void*)ports);
  jclose(client);
  dlclose(lib);

  if (n == 0) return 0; /* JACK up but no hardware ports -> let ALSA try */
  *count = n;
  return 1;
}

/* ---- library-presence probes (#649) ----
 *
 * le_linux_enum_route_pick (engine_devices.c, where the id-consistency
 * rationale lives) needs to know which of libjack/libpulse exist BEFORE any
 * enumerator runs: "libjack absent" routes differently from "libjack present
 * but the server declined" (only the former may fall through to the ALSA
 * cards list), and le_jack_enumerate_devices collapses both into a 0 return.
 *
 * A probe is one dlopen/dlclose pair — the same call le_jack_enumerate_devices
 * already makes on every tick — and is deliberately NOT cached across ticks:
 * a session that gains PipeWire/JACK mid-run (a package install starting the
 * service) must switch to JACK ids on the next poll, because the OPEN backend
 * order (le_platform_backends) would reach JACK too, and cards ids cannot
 * resolve there. dlopen of an absent library fails in microseconds against
 * the ld.so cache; of a present one it bumps a refcount. Nothing here runs
 * under the appliance pin (see le_platform_enumerate_devices).
 *
 * Test-only overrides, same pattern and reason as g_alsa_only_override: >= 0
 * pins the answer, < 0 probes for real. */
static int g_jack_present_override = -1;
static int g_pulse_present_override = -1;

static int le_lib_present(const char* soname, const char* fallback) {
  void* lib = dlopen(soname, RTLD_NOW | RTLD_LOCAL);
  if (lib == NULL) lib = dlopen(fallback, RTLD_NOW | RTLD_LOCAL);
  if (lib == NULL) return 0;
  dlclose(lib);
  return 1;
}

static int le_jack_present(void) {
  if (g_jack_present_override >= 0) return g_jack_present_override;
  return le_lib_present("libjack.so.0", "libjack.so");
}

static int le_pulse_present(void) {
  if (g_pulse_present_override >= 0) return g_pulse_present_override;
  /* The same sonames miniaudio's PulseAudio backend dlopens, so "present" here
   * means "the open would land on Pulse", mirroring the backend order. */
  return le_lib_present("libpulse.so.0", "libpulse.so");
}

void le_platform_set_enum_libs_for_test(int jack_present, int pulse_present) {
  g_jack_present_override = jack_present;
  g_pulse_present_override = pulse_present;
}

int le_platform_enumerate_devices(le_device_info* out, int32_t max,
                                  int32_t* count, int capture) {
  /* The pin is read first and short-circuits the library probes, so the
   * appliance tick is byte-identical to what it was before #649: one
   * le_alsa_enumerate_cards call, no dlopen traffic.
   * test_enum_seam_fallthrough_and_appliance_pin pins this. */
  const int alsa_only = le_alsa_only();
  const le_linux_enum_route route = le_linux_enum_route_pick(
      alsa_only, alsa_only ? 0 : le_jack_present(),
      alsa_only ? 0 : le_pulse_present());
  switch (route) {
    case LE_LINUX_ENUM_ALSA_CARDS:
      /* Appliance pin, or the pure-ALSA desktop fall-through (#649) — the
       * route table in engine_devices.c argues why the cards ids resolve on
       * the ALSA backend the open lands on. Declines (0) when no card has a
       * PCM in this direction, and the portable miniaudio backstop takes it —
       * the pinned unplugged-appliance behaviour (enumerate_devices). */
      return le_alsa_enumerate_cards(out, max, count, capture);
    case LE_LINUX_ENUM_JACK:
      /* Clean names + only real interfaces on PipeWire/JACK desktops. Still
       * declines at runtime (server down, zero hardware ports) to miniaudio —
       * that is a JACK-present host, so the cards fall-through must NOT catch
       * it: its open could land on JACK, where cards ids cannot resolve. */
      return le_jack_enumerate_devices(out, max, count, capture);
    case LE_LINUX_ENUM_MINIAUDIO:
    default:
      /* libpulse without libjack: miniaudio's probe and the open both land on
       * Pulse, ids match, and Pulse enumeration has no hint-clutter cost. */
      *count = 0;
      return 0;
  }
}

void le_platform_backends(const ma_backend** out_list, ma_uint32* out_count) {
  /* Appliance (SEGNO_ALSA_ONLY): drive the card directly through ALSA — lowest
   * latency, zero IPC, and the image ships no PipeWire/JACK/Pulse anyway.
   * Elsewhere (desktop Linux) miniaudio's PulseAudio backend returns silent
   * capture buffers under PipeWire's pulse emulation (verified on a Clarett+
   * 8Pre: pulse = silence, JACK = full multichannel capture), so prefer JACK
   * (PipeWire ships a JACK server), then PulseAudio, then ALSA. */
  static const ma_backend k_alsa_only[] = {ma_backend_alsa};
  static const ma_backend k_backends[] = {
      ma_backend_jack, ma_backend_pulseaudio, ma_backend_alsa};
  if (le_alsa_only()) {
    *out_list = k_alsa_only;
    *out_count = 1;
  } else {
    *out_list = k_backends;
    *out_count = 3;
  }
}

void le_platform_probe_backends(const ma_backend** out_list,
                                ma_uint32* out_count) {
  /* Appliance only. The image has no PulseAudio server, and miniaudio's DEFAULT
   * order tries ma_backend_pulseaudio before ma_backend_alsa, so every probe
   * attempted a connection that could only fail — and each failure leaked a
   * memfd (#721). Excluding Pulse here is the whole fix.
   *
   * Desktop Linux deliberately gets (NULL, 0), NOT the streaming preference: a
   * probe context opened on JACK enumerates one synthetic default device per
   * direction instead of the real cards, and le_find_loopback's "monitor of"
   * match is a PulseAudio-only string that a JACK context can never produce.
   * The streaming path still prefers JACK — that is a different question, asked
   * of a device that is about to be opened, not of a list being read. */
  static const ma_backend k_alsa_only[] = {ma_backend_alsa};
  if (le_alsa_only()) {
    *out_list = k_alsa_only;
    *out_count = 1;
  } else {
    *out_list = NULL;
    *out_count = 0;
  }
}

void le_platform_before_context_init(const le_config* config) {
  /* ALSA takes its period directly from ma_device_config (periodSizeInFrames),
   * so the appliance needs none of the PipeWire quantum plumbing. */
  if (le_alsa_only()) return;
  /* JACK/PipeWire takes its buffer size (quantum) from the server and ignores
   * our requested period, so the in-app buffer selector would otherwise have no
   * effect on Linux latency. Two steps make it stick:
   *   1. export PIPEWIRE_QUANTUM before the JACK client connects (wins on the
   *      first connection);
   *   2. force the graph quantum globally via pw-metadata — a later reopen can
   *      otherwise inherit another driver's larger quantum (e.g. a webcam mic),
   *      and a per-app request loses to it. Best-effort: pw-metadata ships with
   *      PipeWire; if absent the env in (1) is the fallback. le_engine_destroy
   *      restores the dynamic quantum. */
  /* setenv is POSIX, not ISO C; declare it so a strict -std=c11 build (the
   * device-free test harness) sees it — the CMake build uses gnu11. */
  extern int setenv(const char* name, const char* value, int overwrite);
  /* Default to 256 frames (~5 ms) when no buffer is selected, instead of the
   * PipeWire server default (often 1024 / ~21 ms). */
  const int q_rate = config->sample_rate > 0 ? config->sample_rate : 48000;
  const int q_frames =
      config->buffer_frames > 0 ? (int)config->buffer_frames : 256;
  char quantum[32];
  snprintf(quantum, sizeof(quantum), "%d/%d", q_frames, q_rate);
  setenv("PIPEWIRE_QUANTUM", quantum, /*overwrite=*/1);
  le_pipewire_force_quantum(q_frames);
}

/* Appliance only: put the miniaudio worker thread (which runs the ALSA duplex
 * read/write loop and calls the audio callback, so it is the thread that must
 * meet the period deadline) on SCHED_FIFO 80 — above all normal work, with
 * headroom below for the USB sound-card IRQ thread (raised higher by the rtirq
 * service) so the interrupt delivering a period always preempts the thread
 * consuming it. Cross-thread setschedparam is fine. Needs LimitRTPRIO/MEMLOCK on
 * segno.service; without them it EPERMs and is a harmless no-op. */
/* Whether the audio runs real-time: the ALSA appliance, opted in with
 * SEGNO_RT_AUDIO=1 (set by the kiosk launcher once the ALSA path is
 * validated). Gated so a misbehaving audio loop cannot hard-starve the machine
 * at SCHED_FIFO before it has been proven to sleep between periods. */
static int le_rt_audio(void) {
  if (!le_alsa_only()) return 0;
  const char* rt = getenv("SEGNO_RT_AUDIO");
  return rt != NULL && rt[0] == '1';
}

static void le_alsa_set_rt_priority(le_engine* engine) {
  if (!engine->device_initialised || !le_rt_audio()) return;
  struct sched_param sp;
  memset(&sp, 0, sizeof(sp));
  sp.sched_priority = 80;
  (void)pthread_setschedparam(engine->device.thread, SCHED_FIFO, &sp);
}

/* Pins the callback thread to the core le_engine_set_fx_workers names for it
 * (#1515): the workers take their own cores, so none of them ever queues
 * behind the callback. */
static void le_pin_callback(le_engine* engine) {
  const int32_t core = engine->fx_cores[0];
  if (core < 0 || !engine->device_initialised ||
      engine->device.thread == (ma_thread)0) {
    return;
  }
  cpu_set_t set;
  CPU_ZERO(&set);
  CPU_SET(core, &set);
  const int rc = pthread_setaffinity_np(engine->device.thread, sizeof(set),
                                        &set);
  if (rc != 0) {
    fprintf(stderr, "segno/rt: the audio thread could not be pinned to core "
                    "%d (error %d)\n",
            (int)core, rc);
  }
}

int le_platform_rt_audio(void) { return le_rt_audio(); }

int le_platform_fx_worker_setup(int32_t core, int rt) {
  /* Its whole stack, faulted in and locked like the callback's top: a fault
   * on it would take the mm lock (#710). */
  le_prepare_thread_stack(pthread_self(), LE_FX_WORKER_STACK_BYTES);
  if (core >= 0) {
    cpu_set_t set;
    CPU_ZERO(&set);
    CPU_SET(core, &set);
    if (pthread_setaffinity_np(pthread_self(), sizeof(set), &set) != 0) {
      return 0;
    }
  }
  if (rt) {
    struct sched_param sp;
    memset(&sp, 0, sizeof(sp));
    sp.sched_priority = LE_FX_WORKER_PRIO;
    if (pthread_setschedparam(pthread_self(), SCHED_FIFO, &sp) != 0) return 0;
  }
  return 1;
}

void le_platform_fx_wait(_Atomic uint32_t* word, uint32_t seen) {
  (void)syscall(SYS_futex, (uint32_t*)word, FUTEX_WAIT_PRIVATE, seen, NULL,
                NULL, 0);
}

void le_platform_fx_wake(_Atomic uint32_t* word, int n) {
  if (n <= 0) return;
  (void)syscall(SYS_futex, (uint32_t*)word, FUTEX_WAKE_PRIVATE, n, NULL, NULL,
                0);
}

void le_platform_name_thread(const char* name) {
  (void)pthread_setname_np(pthread_self(), name);
}

void le_platform_after_device_open(le_engine* engine) {
  /* Appliance: promote the audio thread to real-time BEFORE it starts reading,
   * while it is still idle, so it never runs its deadline-critical first reads
   * at normal priority (which overruns the capture at tiny buffers). */
  le_alsa_set_rt_priority(engine);
  le_pin_callback(engine);
  /* Named from here, not from the callback, so the audio thread makes no
   * system call for it (le_platform_name_thread says why it is named). */
  if (engine->device_initialised && engine->device.thread != (ma_thread)0) {
    (void)pthread_setname_np(engine->device.thread, "segno-audio");
  }
  /* And map in, and lock, the code it is about to run and the top of its
   * stack (engine_platform.h). */
  le_platform_prefault_audio_code();
  /* Only a backend miniaudio drives from its own worker thread has one: an
   * asynchronous one (JACK) calls back on the server's thread and leaves
   * device.thread zero, which pthread_getattr_np would dereference. */
  if (engine->device_initialised && engine->device.thread != (ma_thread)0) {
    le_prepare_thread_stack(engine->device.thread, LE_RT_STACK_LOCK_BYTES);
  }
}

void le_platform_after_device_start(le_engine* engine, const le_config* config) {
  /* Repin JACK ports to the selected interface (overriding miniaudio's connect-
   * to-every-physical-port default), so channels map to that device only. No-op
   * unless the JACK backend is active, so it does nothing on the ALSA appliance. */
  le_jack_pin_to_device(engine, config);
}

void le_platform_on_engine_teardown(void) {
  if (le_alsa_only()) return; /* no PipeWire quantum was forced */
  le_pipewire_force_quantum(0); /* restore PipeWire's dynamic quantum */
}

static _Atomic unsigned g_fork_count = 0;

/* Runs in the parent, on the forking thread, just before fork(). An ordinary
 * thread context, so stdio is fine; the count is what the bench and tests
 * read. */
static void le_on_fork_prepare(void) {
  const unsigned n = atomic_fetch_add_explicit(&g_fork_count, 1u,
                                               memory_order_relaxed) + 1u;
  if (n <= 8u || (n & (n - 1u)) == 0u) {
    fprintf(stderr,
            "segno/rt: fork #%u from the app process; helpers must start with "
            "posix_spawn (#1367)\n",
            n);
  }
}

static void le_watch_forks_once(void) {
  if (pthread_atfork(le_on_fork_prepare, NULL, NULL) != 0) {
    fprintf(stderr, "segno/rt: pthread_atfork failed; forks are not counted\n");
  }
}

void le_platform_watch_forks(void) {
  static pthread_once_t once = PTHREAD_ONCE_INIT;
  pthread_once(&once, le_watch_forks_once);
}

unsigned le_platform_fork_count(void) {
  return atomic_load_explicit(&g_fork_count, memory_order_relaxed);
}

#ifndef MADV_POPULATE_READ
#define MADV_POPULATE_READ 22 /* kernel ABI (5.14+); older headers lack it */
#endif
#ifndef MADV_POPULATE_WRITE
#define MADV_POPULATE_WRITE 23
#endif

/* Locks [lo, hi) on fault: pages that are in stay in, pages faulted in later
 * stay in once they are. Only ranges the callback uses are ever locked, never
 * the process: the Dart VM and glibc's arenas return memory with
 * MADV_DONTNEED, which the kernel refuses on locked memory. Needs
 * CAP_IPC_LOCK (the appliance runs as root) or room under RLIMIT_MEMLOCK;
 * returns 0 when refused. */
static int le_lock_range(uintptr_t lo, uintptr_t hi) {
  return syscall(SYS_mlock2, (void*)lo, (size_t)(hi - lo), MLOCK_ONFAULT) == 0;
}

/* Maps every page of [lo, hi) in: read access for code and read-only data,
 * write access for a private writable segment (whose pages the callback may
 * write, such as libasound's state). Content-preserving either way. */
static void le_populate_range(uintptr_t lo, uintptr_t hi, int writable) {
  if (madvise((void*)lo, hi - lo,
              writable ? MADV_POPULATE_WRITE : MADV_POPULATE_READ) == 0) {
    return;
  }
  const long page = sysconf(_SC_PAGESIZE);
  const uintptr_t step = page > 0 ? (uintptr_t)page : 4096u;
  for (uintptr_t a = lo; a < hi; a += step) { /* kernels before 5.14 */
    if (writable) {
      __atomic_fetch_add((unsigned char*)a, (unsigned char)0, __ATOMIC_RELAXED);
    } else {
      (void)*(volatile const unsigned char*)a;
    }
  }
}

/* The shared objects whose code the callback runs besides the engine itself,
 * matched by file name: libc and libm (the DSP's memcpy, expf, sinf...), and
 * libasound, which miniaudio dlopens at context init — which is why this runs
 * at device start and not at engine create. */
static int le_is_audio_library(const char* path) {
  static const char* const names[] = {"/libc.so", "/libm.so", "/libasound.so"};
  for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); ++i) {
    if (strstr(path, names[i]) != NULL) return 1;
  }
  return 0;
}

typedef struct le_audio_bss {
  uintptr_t probe; /* an address inside the engine */
  uintptr_t locked;
  int refused;
} le_audio_bss;

/* dl_iterate_phdr callback: maps in, writable, and locks the zero-filled
 * tail of every writable segment of the engine and the audio libraries
 * (their .bss past the last page of the file). The loader maps that tail as
 * anonymous memory, so it has no path in /proc/self/maps and the walk there
 * does not find it. Its pages stay unmapped until first touched, so the
 * callback's first read or write of a static there that nothing else had
 * touched would be a page fault. */
static int le_prefault_audio_bss(struct dl_phdr_info* info, size_t size,
                                 void* arg) {
  (void)size;
  le_audio_bss* b = (le_audio_bss*)arg;
  int wanted = info->dlpi_name != NULL && le_is_audio_library(info->dlpi_name);
  for (int i = 0; !wanted && i < info->dlpi_phnum; ++i) {
    const ElfW(Phdr)* ph = &info->dlpi_phdr[i];
    const uintptr_t lo = (uintptr_t)(info->dlpi_addr + ph->p_vaddr);
    wanted = ph->p_type == PT_LOAD && b->probe >= lo &&
             b->probe < lo + (uintptr_t)ph->p_memsz;
  }
  if (!wanted) return 0;
  const long page = sysconf(_SC_PAGESIZE);
  const uintptr_t mask = (uintptr_t)(page > 0 ? page : 4096) - 1u;
  for (int i = 0; i < info->dlpi_phnum; ++i) {
    const ElfW(Phdr)* ph = &info->dlpi_phdr[i];
    if (ph->p_type != PT_LOAD || !(ph->p_flags & PF_W) ||
        ph->p_memsz <= ph->p_filesz) {
      continue;
    }
    const uintptr_t start = (uintptr_t)(info->dlpi_addr + ph->p_vaddr);
    /* The page holding the end of the file's data is file-backed, and the
     * /proc/self/maps walk has it; the anonymous pages start after it. */
    const uintptr_t lo = (start + (uintptr_t)ph->p_filesz + mask) & ~mask;
    const uintptr_t hi = (start + (uintptr_t)ph->p_memsz + mask) & ~mask;
    if (hi <= lo) continue;
    le_populate_range(lo, hi, 1);
    if (le_lock_range(lo, hi)) {
      b->locked += hi - lo;
    } else if (b->refused == 0) {
      b->refused = errno != 0 ? errno : -1;
    }
  }
  return 0;
}

void le_platform_prefault_audio_code(void) {
  /* The engine is found by an address inside it, wherever it is linked: the
   * app's plugin library, or a test binary. */
  const uintptr_t probe = (uintptr_t)&le_engine_process;
  char engine_path[256] = {0};
  uintptr_t locked = 0;
  int refused = 0; /* the errno of the first refusal, 0 if none */
  FILE* f = fopen("/proc/self/maps", "r");
  if (f == NULL) return;
  char line[512];
  while (fgets(line, sizeof(line), f) != NULL) {
    unsigned long lo = 0, hi = 0;
    char path[256] = {0};
    if (sscanf(line, "%lx-%lx %*s %*s %*s %*s %255s", &lo, &hi, path) == 3 &&
        probe >= lo && probe < hi) {
      snprintf(engine_path, sizeof(engine_path), "%s", path);
      break;
    }
  }
  rewind(f);
  /* the end of the last writable segment of a wanted object: the anonymous
   * mapping that starts there is its .bss, which has no path in the maps */
  uintptr_t data_end = 0;
  while (fgets(line, sizeof(line), f) != NULL) {
    unsigned long lo = 0, hi = 0;
    char perms[8] = {0};
    char path[256] = {0};
    const int fields =
        sscanf(line, "%lx-%lx %7s %*s %*s %*s %255s", &lo, &hi, perms, path);
    if (fields == 3 && lo == data_end && perms[0] == 'r' && perms[1] == 'w') {
      /* a wanted object's .bss: its statics are written by the callback */
      le_populate_range(lo, hi, 1);
      if (le_lock_range(lo, hi)) {
        locked += hi - lo;
      } else if (refused == 0) {
        refused = errno != 0 ? errno : -1;
      }
      data_end = 0;
      continue;
    }
    data_end = 0;
    if (fields != 4) continue;
    const int wanted = le_is_audio_library(path) ||
                       (engine_path[0] != '\0' && strcmp(path, engine_path) == 0);
    if (!wanted || perms[0] != 'r') continue; /* skip guard mappings */
    le_populate_range(lo, hi, perms[1] == 'w' && perms[3] == 'p');
    if (perms[1] == 'w') data_end = hi;
    if (le_lock_range(lo, hi)) {
      locked += hi - lo;
    } else if (refused == 0) {
      refused = errno != 0 ? errno : -1;
    }
  }
  fclose(f);
  le_audio_bss bss = {probe, 0, 0};
  dl_iterate_phdr(le_prefault_audio_bss, &bss);
  locked += bss.locked;
  if (refused == 0) refused = bss.refused;
  static int reported = 0; /* once per process: device restarts repeat this */
  if (!reported) {
    reported = 1;
    if (refused) {
      fprintf(stderr, "segno/rt: audio code not locked (mlock2 errno %d); it "
                      "can be reclaimed under memory pressure\n", refused);
    } else {
      fprintf(stderr, "segno/rt: audio code and data locked (%lu KB of the "
                      "engine, libc, libm and libasound)\n",
              (unsigned long)(locked >> 10));
    }
  }
}

/* Faults in and locks the top [bytes] of [thread]'s stack, from this thread,
 * while that thread is idle. The callback's frames live there; locking them
 * from the control thread keeps the mlock call (which takes mmap_lock) off
 * the audio thread. */
static void le_prepare_thread_stack(pthread_t thread, size_t bytes) {
  pthread_attr_t attr;
  if (pthread_getattr_np(thread, &attr) != 0) return;
  void* base = NULL;
  size_t size = 0;
  if (pthread_attr_getstack(&attr, &base, &size) == 0 && base != NULL &&
      size > 0) {
    const long page = sysconf(_SC_PAGESIZE);
    const uintptr_t mask = (uintptr_t)(page > 0 ? page : 4096) - 1u;
    const uintptr_t top = ((uintptr_t)base + size) & ~mask;
    if (bytes > size) bytes = size;
    const uintptr_t lo = (top - bytes) & ~mask;
    (void)madvise((void*)lo, top - lo, MADV_POPULATE_WRITE);
    (void)le_lock_range(lo, top);
  }
  pthread_attr_destroy(&attr);
}

/* ---- the interface's routing: loopback channels (#1541) and pass-through
 * (#1046) ----
 *
 * ALSA gives capture channels no labels, but a Focusrite interface's
 * `scarlett2` mixer names the source of every capture channel and every
 * hardware output: control "PCM NN Capture Enum" (NN = the 1-based channel)
 * reads "Analogue 1", "Mix A", ... or "PCM <n>", the host's own playback
 * stream n. The rules that read and set them are the adapters' routing
 * tables, portable and tested (le_own_interface_routing,
 * le_interface_loopback_mask in engine_interface.c); this file gives them one
 * card's controls. A card no routing table describes (anything but scarlett2
 * and Scarlett 1st Gen, whose routing is only read) is left alone and
 * excludes nothing.
 *
 * Through libasound's control API, dlopen'd like the channel probe above: the
 * engine's link line, and the native tests', do not carry libasound. */

#define LE_SND_CTL_ELEM_IFACE_MIXER 2
#define LE_SND_CTL_NONBLOCK 0x0001

typedef struct le_alsa_ctl_syms {
  int (*ctl_open)(void**, const char*, int);
  int (*ctl_close)(void*);
  int (*id_malloc)(void**);
  void (*id_free)(void*);
  void (*id_set_interface)(void*, int);
  void (*id_set_name)(void*, const char*);
  int (*info_malloc)(void**);
  void (*info_free)(void*);
  void (*info_set_id)(void*, const void*);
  int (*info)(void*, void*);
  int (*info_get_type)(const void*);
  unsigned int (*info_get_items)(const void*);
  void (*info_set_item)(void*, unsigned int);
  const char* (*info_get_item_name)(const void*);
  int (*value_malloc)(void**);
  void (*value_free)(void*);
  void (*value_clear)(void*);
  void (*value_set_id)(void*, const void*);
  int (*elem_read)(void*, void*);
  int (*elem_write)(void*, void*);
  unsigned int (*value_get_enumerated)(const void*, unsigned int);
  void (*value_set_enumerated)(void*, unsigned int, unsigned int);
  long (*value_get_boolean)(const void*, unsigned int);
  void (*value_set_boolean)(void*, unsigned int, long);
  /* The card's control list and identity (#1646). */
  int (*list_malloc)(void**);
  void (*list_free)(void*);
  int (*list)(void*, void*);
  int (*list_alloc_space)(void*, unsigned int);
  void (*list_free_space)(void*);
  unsigned int (*list_get_used)(const void*);
  unsigned int (*list_get_count)(const void*);
  int (*list_get_interface)(const void*, unsigned int);
  const char* (*list_get_name)(const void*, unsigned int);
  int (*card_info_malloc)(void**);
  void (*card_info_free)(void*);
  int (*card_info)(void*, void*);
  const char* (*card_info_get_components)(const void*);
} le_alsa_ctl_syms;

static le_alsa_ctl_syms le_alsa_ctl_syms_resolved;
static int le_alsa_ctl_syms_usable = 0;

static void le_alsa_ctl_syms_once(void) {
  le_alsa_ctl_syms syms;
  memset(&syms, 0, sizeof(syms));
  void* lib = le_alsa_syms_get()->lib;
  if (lib == NULL) return;
#define LE_CTL_SYM(field, name) \
  syms.field = (__typeof__(syms.field))dlsym(lib, name)
  LE_CTL_SYM(ctl_open, "snd_ctl_open");
  LE_CTL_SYM(ctl_close, "snd_ctl_close");
  LE_CTL_SYM(id_malloc, "snd_ctl_elem_id_malloc");
  LE_CTL_SYM(id_free, "snd_ctl_elem_id_free");
  LE_CTL_SYM(id_set_interface, "snd_ctl_elem_id_set_interface");
  LE_CTL_SYM(id_set_name, "snd_ctl_elem_id_set_name");
  LE_CTL_SYM(info_malloc, "snd_ctl_elem_info_malloc");
  LE_CTL_SYM(info_free, "snd_ctl_elem_info_free");
  LE_CTL_SYM(info_set_id, "snd_ctl_elem_info_set_id");
  LE_CTL_SYM(info, "snd_ctl_elem_info");
  LE_CTL_SYM(info_get_type, "snd_ctl_elem_info_get_type");
  LE_CTL_SYM(info_get_items, "snd_ctl_elem_info_get_items");
  LE_CTL_SYM(info_set_item, "snd_ctl_elem_info_set_item");
  LE_CTL_SYM(info_get_item_name, "snd_ctl_elem_info_get_item_name");
  LE_CTL_SYM(value_malloc, "snd_ctl_elem_value_malloc");
  LE_CTL_SYM(value_free, "snd_ctl_elem_value_free");
  LE_CTL_SYM(value_clear, "snd_ctl_elem_value_clear");
  LE_CTL_SYM(value_set_id, "snd_ctl_elem_value_set_id");
  LE_CTL_SYM(elem_read, "snd_ctl_elem_read");
  LE_CTL_SYM(elem_write, "snd_ctl_elem_write");
  LE_CTL_SYM(value_get_enumerated, "snd_ctl_elem_value_get_enumerated");
  LE_CTL_SYM(value_set_enumerated, "snd_ctl_elem_value_set_enumerated");
  LE_CTL_SYM(value_get_boolean, "snd_ctl_elem_value_get_boolean");
  LE_CTL_SYM(value_set_boolean, "snd_ctl_elem_value_set_boolean");
  LE_CTL_SYM(list_malloc, "snd_ctl_elem_list_malloc");
  LE_CTL_SYM(list_free, "snd_ctl_elem_list_free");
  LE_CTL_SYM(list, "snd_ctl_elem_list");
  LE_CTL_SYM(list_alloc_space, "snd_ctl_elem_list_alloc_space");
  LE_CTL_SYM(list_free_space, "snd_ctl_elem_list_free_space");
  LE_CTL_SYM(list_get_used, "snd_ctl_elem_list_get_used");
  LE_CTL_SYM(list_get_count, "snd_ctl_elem_list_get_count");
  LE_CTL_SYM(list_get_interface, "snd_ctl_elem_list_get_interface");
  LE_CTL_SYM(list_get_name, "snd_ctl_elem_list_get_name");
  LE_CTL_SYM(card_info_malloc, "snd_ctl_card_info_malloc");
  LE_CTL_SYM(card_info_free, "snd_ctl_card_info_free");
  LE_CTL_SYM(card_info, "snd_ctl_card_info");
  LE_CTL_SYM(card_info_get_components, "snd_ctl_card_info_get_components");
#undef LE_CTL_SYM
  le_alsa_ctl_syms_usable = syms.ctl_open && syms.ctl_close && syms.id_malloc &&
      syms.id_free && syms.id_set_interface && syms.id_set_name &&
      syms.info_malloc && syms.info_free && syms.info_set_id && syms.info &&
      syms.info_get_type && syms.info_get_items && syms.info_set_item &&
      syms.info_get_item_name && syms.value_malloc && syms.value_free &&
      syms.value_clear && syms.value_set_id && syms.elem_read &&
      syms.elem_write && syms.value_get_enumerated &&
      syms.value_set_enumerated && syms.value_get_boolean &&
      syms.value_set_boolean && syms.list_malloc && syms.list_free &&
      syms.list && syms.list_alloc_space && syms.list_free_space &&
      syms.list_get_used && syms.list_get_count && syms.list_get_interface &&
      syms.list_get_name && syms.card_info_malloc && syms.card_info_free &&
      syms.card_info && syms.card_info_get_components;
  le_alsa_ctl_syms_resolved = syms;
}

/* Resolved once from the process-lifetime libasound handle; NULL when ALSA or
 * any entry point is missing. Under pthread_once: device open and the
 * interface-input calls (#1646) run on different threads. */
static const le_alsa_ctl_syms* le_alsa_ctl_syms_get(void) {
  static pthread_once_t once = PTHREAD_ONCE_INIT;
  pthread_once(&once, le_alsa_ctl_syms_once);
  return le_alsa_ctl_syms_usable ? &le_alsa_ctl_syms_resolved : NULL;
}

/* One card's open control handle and scratch objects: the le_mixer the
 * routing rules read and write. */
typedef struct le_alsa_mixer {
  const le_alsa_ctl_syms* s;
  void* ctl;
  void* id;
  void* info;
  void* value;
  char item[64];
  /* The card's control list, read at the first le_alsa_mixer_control_name:
   * `list` and the positions of its mixer controls. */
  void* list;
  unsigned* mixer_at;
  unsigned mixer_count;
  char name[64];
} le_alsa_mixer;

/* Points the scratch id and info at mixer control `name`; 1 when the card has
 * it. */
static int le_alsa_mixer_lookup(le_alsa_mixer* c, const char* name) {
  const le_alsa_ctl_syms* s = c->s;
  s->id_set_interface(c->id, LE_SND_CTL_ELEM_IFACE_MIXER);
  s->id_set_name(c->id, name);
  s->info_set_id(c->info, c->id);
  return s->info(c->ctl, c->info) >= 0;
}

static int le_alsa_mixer_find(void* ctx, const char* name, int* type,
                              unsigned* items) {
  le_alsa_mixer* c = (le_alsa_mixer*)ctx;
  if (!le_alsa_mixer_lookup(c, name)) return 0;
  *type = c->s->info_get_type(c->info);
  *items = *type == LE_MIXER_ENUMERATED ? c->s->info_get_items(c->info) : 0;
  return 1;
}

static const char* le_alsa_mixer_item_name(void* ctx, const char* name,
                                           unsigned item) {
  le_alsa_mixer* c = (le_alsa_mixer*)ctx;
  const le_alsa_ctl_syms* s = c->s;
  if (!le_alsa_mixer_lookup(c, name)) return NULL;
  s->info_set_item(c->info, item);
  if (s->info(c->ctl, c->info) < 0) return NULL;
  const char* source = s->info_get_item_name(c->info);
  if (source == NULL) return NULL;
  strncpy(c->item, source, sizeof(c->item) - 1);
  c->item[sizeof(c->item) - 1] = '\0';
  return c->item;
}

static int le_alsa_mixer_read(void* ctx, const char* name, unsigned* value) {
  le_alsa_mixer* c = (le_alsa_mixer*)ctx;
  const le_alsa_ctl_syms* s = c->s;
  if (!le_alsa_mixer_lookup(c, name)) return -1;
  const int type = s->info_get_type(c->info);
  s->value_clear(c->value);
  s->value_set_id(c->value, c->id);
  if (s->elem_read(c->ctl, c->value) < 0) return -1;
  *value = type == LE_MIXER_BOOLEAN
               ? (unsigned)(s->value_get_boolean(c->value, 0) != 0)
               : s->value_get_enumerated(c->value, 0);
  return 0;
}

static int le_alsa_mixer_write(void* ctx, const char* name, unsigned value) {
  le_alsa_mixer* c = (le_alsa_mixer*)ctx;
  const le_alsa_ctl_syms* s = c->s;
  if (!le_alsa_mixer_lookup(c, name)) return -1;
  const int type = s->info_get_type(c->info);
  s->value_clear(c->value);
  s->value_set_id(c->value, c->id);
  if (type == LE_MIXER_BOOLEAN) {
    s->value_set_boolean(c->value, 0, (long)value);
  } else {
    s->value_set_enumerated(c->value, 0, value);
  }
  return s->elem_write(c->ctl, c->value) < 0 ? -1 : 0;
}

/* Reads the card's control list into c->list and c->mixer_at; 0 when it
 * cannot. */
static int le_alsa_mixer_list(le_alsa_mixer* c) {
  const le_alsa_ctl_syms* s = c->s;
  if (s->list_malloc(&c->list) < 0) {
    c->list = NULL;
    return 0;
  }
  if (s->list(c->ctl, c->list) < 0) return 0;
  const unsigned count = s->list_get_count(c->list);
  if (count == 0) return 1;
  if (s->list_alloc_space(c->list, count) < 0) return 0;
  if (s->list(c->ctl, c->list) < 0) return 0;
  const unsigned used = s->list_get_used(c->list);
  c->mixer_at = (unsigned*)malloc(sizeof(unsigned) * (used > 0 ? used : 1));
  if (c->mixer_at == NULL) return 0;
  for (unsigned i = 0; i < used; ++i) {
    if (s->list_get_interface(c->list, i) == LE_SND_CTL_ELEM_IFACE_MIXER) {
      c->mixer_at[c->mixer_count++] = i;
    }
  }
  return 1;
}

static const char* le_alsa_mixer_control_name(void* ctx, unsigned index) {
  le_alsa_mixer* c = (le_alsa_mixer*)ctx;
  if (c->list == NULL && !le_alsa_mixer_list(c)) return NULL;
  if (index >= c->mixer_count) return NULL;
  const char* name = c->s->list_get_name(c->list, c->mixer_at[index]);
  if (name == NULL) return NULL;
  strncpy(c->name, name, sizeof(c->name) - 1);
  c->name[sizeof(c->name) - 1] = '\0';
  return c->name;
}

/* The card's USB ids from its components string ("USB1235:8212", which
 * snd-usb-audio adds); 0 for any other card. */
static void le_alsa_mixer_identity(le_alsa_mixer* c, le_mixer* m) {
  const le_alsa_ctl_syms* s = c->s;
  void* info = NULL;
  if (s->card_info_malloc(&info) < 0 || info == NULL) return;
  if (s->card_info(c->ctl, info) >= 0) {
    const char* components = s->card_info_get_components(info);
    const char* usb = components != NULL ? strstr(components, "USB") : NULL;
    unsigned vendor = 0;
    unsigned product = 0;
    if (usb != NULL && sscanf(usb, "USB%4x:%4x", &vendor, &product) == 2) {
      m->usb_vendor = vendor;
      m->usb_product = product;
    }
  }
  s->card_info_free(info);
}

/* Opens control device `card` ("hw:2") as an le_mixer; 0 (nothing to close)
 * when it cannot, or there is no libasound. */
static int le_alsa_mixer_open(const char* card, le_alsa_mixer* c,
                              le_mixer* m) {
  memset(c, 0, sizeof(*c));
  c->s = le_alsa_ctl_syms_get();
  if (c->s == NULL) return 0;
  if (c->s->ctl_open(&c->ctl, card, LE_SND_CTL_NONBLOCK) < 0) return 0;
  if (c->s->id_malloc(&c->id) < 0 || c->s->info_malloc(&c->info) < 0 ||
      c->s->value_malloc(&c->value) < 0) {
    if (c->value != NULL) c->s->value_free(c->value);
    if (c->info != NULL) c->s->info_free(c->info);
    if (c->id != NULL) c->s->id_free(c->id);
    c->s->ctl_close(c->ctl);
    return 0;
  }
  memset(m, 0, sizeof(*m));
  m->ctx = c;
  m->control_name = le_alsa_mixer_control_name;
  m->find = le_alsa_mixer_find;
  m->item_name = le_alsa_mixer_item_name;
  m->read = le_alsa_mixer_read;
  m->write = le_alsa_mixer_write;
  le_alsa_mixer_identity(c, m);
  return 1;
}

static void le_alsa_mixer_close(le_alsa_mixer* c) {
  if (c->list != NULL) {
    c->s->list_free_space(c->list);
    c->s->list_free(c->list);
  }
  free(c->mixer_at);
  c->s->value_free(c->value);
  c->s->info_free(c->info);
  c->s->id_free(c->id);
  c->s->ctl_close(c->ctl);
}

/* Sets `roles` of one card's routing to pass-through and logs what that
 * took. */
static void le_own_card_routing(const char* card, int roles) {
  le_alsa_mixer c;
  le_mixer m;
  if (!le_alsa_mixer_open(card, &c, &m)) return;
  le_routing_report r;
  le_own_interface_routing(&m, roles, &r);
  le_alsa_mixer_close(&c);
  if (r.failed > 0) {
    fprintf(stderr,
            "segno/audio: %s routing not pass-through: %d of %d controls not "
            "set, first '%s'\n",
            card, r.failed, r.controls, r.first_failed);
  } else if (r.changed > 0) {
    fprintf(stderr,
            "segno/audio: %s routing set to pass-through (%d of %d controls "
            "changed)\n",
            card, r.changed, r.controls);
  }
}

void le_platform_own_interface_routing(const char* capture_uid,
                                       const char* playback_uid) {
  /* The capture card's inputs, so the loopback slots set here are the ones
   * le_platform_excluded_input_mask reads; the playback card's outputs. */
  char capture[64];
  char playback[64];
  const int has_capture =
      le_alsa_ctl_name_from_uid(capture_uid, capture, sizeof(capture));
  const int has_playback =
      le_alsa_ctl_name_from_uid(playback_uid, playback, sizeof(playback));
  if (has_capture && has_playback && strcmp(capture, playback) == 0) {
    le_own_card_routing(capture, LE_ROUTING_OUTPUTS | LE_ROUTING_INPUTS);
    return;
  }
  if (has_capture) le_own_card_routing(capture, LE_ROUTING_INPUTS);
  if (has_playback) le_own_card_routing(playback, LE_ROUTING_OUTPUTS);
}

uint32_t le_platform_excluded_input_mask(const char* uid, int channel_count) {
  char card[64];
  le_alsa_mixer c;
  le_mixer m;
  if (!le_alsa_ctl_name_from_uid(uid, card, sizeof(card)) ||
      !le_alsa_mixer_open(card, &c, &m)) {
    return 0;
  }
  const uint32_t mask = le_interface_loopback_mask(&m, channel_count);
  le_alsa_mixer_close(&c);
  return mask;
}

/* ---- the interface's input switches (#1646) ----
 *
 * The adapters are portable and tested (engine_interface.c); this
 * gives them the card behind the capture id, opened for the one call. */

void le_platform_interface_inputs_read(const char* uid,
                                       le_interface_inputs* out) {
  char card[64];
  le_alsa_mixer c;
  le_mixer m;
  if (!le_alsa_ctl_name_from_uid(uid, card, sizeof(card)) ||
      !le_alsa_mixer_open(card, &c, &m)) {
    return;
  }
  le_interface_inputs_scan(&m, out);
  le_alsa_mixer_close(&c);
}

int32_t le_platform_interface_input_set(const char* uid, int32_t control,
                                        int32_t index, int32_t value) {
  char card[64];
  le_alsa_mixer c;
  le_mixer m;
  /* No card behind the id has no switches; a card that will not open is a
   * device failure. */
  if (!le_alsa_ctl_name_from_uid(uid, card, sizeof(card))) {
    return LE_ERR_INVALID;
  }
  if (!le_alsa_mixer_open(card, &c, &m)) return LE_ERR_DEVICE;
  const int32_t result = le_interface_inputs_write(&m, control, index, value);
  le_alsa_mixer_close(&c);
  if (result != LE_OK) {
    fprintf(stderr,
            "segno/audio: %s input switch %d of %d not set to %d (%d)\n", card,
            control, index, value, result);
  }
  return result;
}

void le_platform_device_id_to_str(const ma_device_id* id, char* out,
                                  size_t cap) {
  /* ALSA/PulseAudio/JACK device ids are NUL-terminated char strings. */
  if (cap == 0) return;
  strncpy(out, (const char*)id, cap - 1);
  out[cap - 1] = '\0';
}

#else
typedef int segno_engine_linux_tu_unused; /* keep the TU non-empty off Linux */
#endif
