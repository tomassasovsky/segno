/*
 * midi_backend_apple.c - CoreMIDI implementation of the MIDI-capture seam
 * (le_midi_backend.h).
 *
 * enumerate() walks MIDIGetSource(), reading kMIDIPropertyDisplayName for the
 * label and kMIDIPropertyUniqueID for the id (stable across replug/reboot).
 * open() creates a MIDI client + input port, connects the chosen source, and
 * the input read callback (run on CoreMIDI's own delivery thread) splits each
 * packet into messages and hands each to le_midi_input (the engine sink, then
 * the Note/CC/Program Dart ring), then calls le_midi_drain. Real-time bytes
 * (0xF8-0xFF) may sit between the bytes of another message or inside a
 * SysEx; they are delivered where they appear and skipped over.
 *
 * It uses the classic MIDIInputPortCreate / MIDIReadProc rather than the macOS
 * 11 MIDIInputPortCreateWithProtocol: the classic API is a plain C function
 * pointer (no Blocks runtime, no @available guard in a C TU) and delivers raw
 * MIDI 1.0 bytes directly, so it compiles cleanly at the pod's existing 10.14
 * deployment target. The only cost is a deprecation warning, which does not fail
 * the build.
 *
 * The whole file is wrapped in `#if defined(__APPLE__)`; off Apple it compiles
 * to a near-empty object, mirroring engine_apple.c.
 */
#if defined(__APPLE__)

#include <CoreFoundation/CoreFoundation.h>
#include <CoreMIDI/CoreMIDI.h>
#include <mach/mach_time.h>

#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h> /* clock_gettime */

#include "le_midi_backend.h"
#include "le_midi_port.h" /* LE_MIDI_DEVICE_CHARS */
#include "segno_engine_api.h"

typedef struct le_core_midi_state {
  MIDIClientRef client;
  MIDIPortRef port;
  MIDIEndpointRef source;
  le_midi* owner;
  uint32_t numer; /* mach timebase: ns = ticks * numer / denom */
  uint32_t denom;
} le_core_midi_state;

/* Reads a CFString endpoint property into a UTF-8 buffer (empty on failure). */
static void le_core_string_prop(MIDIObjectRef obj, CFStringRef prop, char* out,
                                size_t cap) {
  if (cap == 0) return;
  out[0] = '\0';
  CFStringRef s = NULL;
  if (MIDIObjectGetStringProperty(obj, prop, &s) == noErr && s != NULL) {
    CFStringGetCString(s, out, (CFIndex)cap, kCFStringEncodingUTF8);
    CFRelease(s);
  }
}

/* The persisted id for a source: its unique id as a decimal string, falling
 * back to the display name when the property is unavailable. */
static void le_core_source_id(MIDIEndpointRef src, char* out, size_t cap) {
  SInt32 uid = 0;
  if (MIDIObjectGetIntegerProperty(src, kMIDIPropertyUniqueID, &uid) == noErr) {
    snprintf(out, cap, "%d", (int)uid);
  } else {
    le_core_string_prop(src, kMIDIPropertyDisplayName, out, cap);
  }
}

/* The device behind an endpoint: a CoreMIDI source and destination have
 * unique ids of their own, so an input's says nothing of its output. A
 * virtual endpoint has no device; its display name stands in. */
static void le_core_device(MIDIEndpointRef end, char* out, size_t cap) {
  MIDIEntityRef entity = 0;
  MIDIDeviceRef device = 0;
  SInt32 uid = 0;
  if (MIDIEndpointGetEntity(end, &entity) == noErr && entity != 0 &&
      MIDIEntityGetDevice(entity, &device) == noErr && device != 0 &&
      MIDIObjectGetIntegerProperty(device, kMIDIPropertyUniqueID, &uid) ==
          noErr) {
    snprintf(out, cap, "device:%d", (int)uid);
    return;
  }
  char name[200];
  le_core_string_prop(end, kMIDIPropertyDisplayName, name, sizeof(name));
  snprintf(out, cap, "name:%s", name);
}

static int32_t le_core_midi_enumerate(le_midi_info* out, int32_t max,
                                      int32_t* count) {
  if (out == NULL || count == NULL || max <= 0) return LE_ERR_INVALID;
  *count = 0;
  const ItemCount n = MIDIGetNumberOfSources();
  for (ItemCount i = 0; i < n && *count < max; ++i) {
    MIDIEndpointRef src = MIDIGetSource(i);
    if (src == 0) continue;
    le_midi_info* info = &out[*count];
    memset(info, 0, sizeof(*info));
    le_core_string_prop(src, kMIDIPropertyDisplayName, info->name,
                        sizeof(info->name));
    le_core_source_id(src, info->id, sizeof(info->id));
    info->is_default = 0; /* CoreMIDI exposes no system-default input */
    (*count)++;
  }
  return LE_OK;
}

static MIDIEndpointRef le_core_find_source(const char* id) {
  const ItemCount n = MIDIGetNumberOfSources();
  for (ItemCount i = 0; i < n; ++i) {
    MIDIEndpointRef src = MIDIGetSource(i);
    if (src == 0) continue;
    char buf[256];
    le_core_source_id(src, buf, sizeof(buf));
    if (strcmp(buf, id) == 0) return src;
  }
  return 0;
}

static uint64_t le_core_ticks_to_ns(const le_core_midi_state* st,
                                    uint64_t ticks) {
  /* ns = ticks * numer / denom; widen to 128-bit to avoid overflow. */
  return (uint64_t)((unsigned __int128)ticks * st->numer / st->denom);
}

/* CLOCK_MONOTONIC in ns, the base of the engine's le_now_ns. */
static uint64_t le_core_monotonic_ns(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (uint64_t)ts.tv_sec * 1000000000ull + (uint64_t)ts.tv_nsec;
}

/* A packet's host time on the engine's CLOCK_MONOTONIC timeline. On macOS
 * CLOCK_MONOTONIC keeps counting through sleep while mach_absolute_time (the
 * packet clock) does not, so the two differ by an offset, taken here at
 * delivery. */
static uint64_t le_core_ts_to_ns(const le_core_midi_state* st,
                                 MIDITimeStamp ts) {
  const uint64_t now_ticks = mach_absolute_time();
  const uint64_t now_ns = le_core_monotonic_ns();
  if (ts == 0 || ts > now_ticks) return now_ns; /* 0 means "now" */
  return now_ns - le_core_ticks_to_ns(st, now_ticks - ts);
}

static void le_core_read_proc(const MIDIPacketList* pktlist, void* readRefCon,
                              void* srcRefCon) {
  (void)srcRefCon;
  le_core_midi_state* st = (le_core_midi_state*)readRefCon;
  if (st == NULL || pktlist == NULL) return;
  const MIDIPacket* pkt = &pktlist->packet[0];
  for (UInt32 i = 0; i < pktlist->numPackets; ++i) {
    le_midi_split(st->owner, pkt->data, pkt->length,
                  le_core_ts_to_ns(st, pkt->timeStamp));
    pkt = MIDIPacketNext(pkt);
  }
  le_midi_drain(st->owner);
}

static int32_t le_core_midi_close(le_midi* m) {
  le_core_midi_state* st = (le_core_midi_state*)le_midi_get_backend_state(m);
  if (st == NULL) return LE_OK; /* idempotent */
  if (st->port != 0 && st->source != 0) {
    MIDIPortDisconnectSource(st->port, st->source);
  }
  if (st->port != 0) MIDIPortDispose(st->port);
  if (st->client != 0) MIDIClientDispose(st->client);
  free(st);
  le_midi_set_backend_state(m, NULL);
  return LE_OK;
}

static int32_t le_core_midi_open(le_midi* m, const char* id) {
  if (id == NULL || id[0] == '\0') return LE_ERR_DEVICE;

  le_core_midi_state* st =
      (le_core_midi_state*)calloc(1, sizeof(le_core_midi_state));
  if (st == NULL) return LE_ERR_DEVICE;
  st->owner = m;
  mach_timebase_info_data_t tb;
  mach_timebase_info(&tb);
  st->numer = tb.numer;
  st->denom = (tb.denom != 0) ? tb.denom : 1;
  le_midi_set_backend_state(m, st);

  st->source = le_core_find_source(id);
  if (st->source == 0) {
    le_core_midi_close(m);
    return LE_ERR_DEVICE;
  }
  char device[LE_MIDI_DEVICE_CHARS];
  le_core_device(st->source, device, sizeof(device));
  le_midi_set_device(m, device);
  if (MIDIClientCreate(CFSTR("segno"), NULL, NULL, &st->client) != noErr) {
    le_core_midi_close(m);
    return LE_ERR_DEVICE;
  }
  if (MIDIInputPortCreate(st->client, CFSTR("segno MIDI in"),
                          le_core_read_proc, st, &st->port) != noErr) {
    le_core_midi_close(m);
    return LE_ERR_DEVICE;
  }
  if (MIDIPortConnectSource(st->port, st->source, st) != noErr) {
    le_core_midi_close(m);
    return LE_ERR_DEVICE;
  }
  return LE_OK;
}

static int32_t le_core_midi_connected(le_midi* m) {
  const le_core_midi_state* st =
      (const le_core_midi_state*)le_midi_get_backend_state(m);
  const ItemCount n = MIDIGetNumberOfSources();
  for (ItemCount i = 0; i < n; ++i) {
    if (MIDIGetSource(i) == st->source) return 1;
  }
  return 0;
}

static const le_midi_backend kLeCoreMidiBackend = {
    le_core_midi_enumerate,
    le_core_midi_open,
    le_core_midi_close,
    le_core_midi_connected,
};

const le_midi_backend* le_midi_apple_backend(void) {
  return &kLeCoreMidiBackend;
}

/* ===== MIDI output (CoreMIDI) ============================================== *
 *
 * The send-side counterpart: enumerate the host's *destinations*
 * (MIDIGetDestination), open one through our own output port, and push raw
 * bytes — short messages and complete SysEx alike — as a single MIDIPacketList
 * via MIDISend. No client read callback, no ring: output is synchronous from
 * the caller's view (CoreMIDI queues the packet list and returns).
 *
 * Uses the classic MIDIPacketList API (MIDIPacketListInit / MIDIPacketListAdd /
 * MIDISend) for the same reason the input side uses MIDIInputPortCreate: it is
 * plain C with no Blocks/@available guard and compiles at the pod's 10.14
 * deployment target (the macOS-11 MIDIEventList API would not). The identity
 * helpers (le_core_string_prop / le_core_source_id) read endpoint properties and
 * work on a destination endpoint exactly as on a source. */

typedef struct le_core_midi_out_state {
  MIDIClientRef client;
  MIDIPortRef port;
  MIDIEndpointRef dest;
} le_core_midi_out_state;

static MIDIEndpointRef le_core_find_dest(const char* id) {
  const ItemCount n = MIDIGetNumberOfDestinations();
  for (ItemCount i = 0; i < n; ++i) {
    MIDIEndpointRef dst = MIDIGetDestination(i);
    if (dst == 0) continue;
    char buf[256];
    le_core_source_id(dst, buf, sizeof(buf));
    if (strcmp(buf, id) == 0) return dst;
  }
  return 0;
}

static int32_t le_core_midi_out_enumerate(le_midi_info* out, int32_t max,
                                          int32_t* count) {
  if (out == NULL || count == NULL || max <= 0) return LE_ERR_INVALID;
  *count = 0;
  const ItemCount n = MIDIGetNumberOfDestinations();
  for (ItemCount i = 0; i < n && *count < max; ++i) {
    MIDIEndpointRef dst = MIDIGetDestination(i);
    if (dst == 0) continue;
    le_midi_info* info = &out[*count];
    memset(info, 0, sizeof(*info));
    le_core_string_prop(dst, kMIDIPropertyDisplayName, info->name,
                        sizeof(info->name));
    le_core_source_id(dst, info->id, sizeof(info->id));
    info->is_default = 0; /* CoreMIDI exposes no system-default output */
    (*count)++;
  }
  return LE_OK;
}

static int32_t le_core_midi_out_close(le_midi_out* m) {
  le_core_midi_out_state* st =
      (le_core_midi_out_state*)le_midi_out_get_backend_state(m);
  if (st == NULL) return LE_OK; /* idempotent */
  if (st->port != 0) MIDIPortDispose(st->port);
  if (st->client != 0) MIDIClientDispose(st->client);
  free(st);
  le_midi_out_set_backend_state(m, NULL);
  return LE_OK;
}

static int32_t le_core_midi_out_open(le_midi_out* m, const char* id) {
  if (id == NULL || id[0] == '\0') return LE_ERR_DEVICE;

  le_core_midi_out_state* st =
      (le_core_midi_out_state*)calloc(1, sizeof(le_core_midi_out_state));
  if (st == NULL) return LE_ERR_DEVICE;
  le_midi_out_set_backend_state(m, st);

  st->dest = le_core_find_dest(id);
  if (st->dest == 0) {
    le_core_midi_out_close(m);
    return LE_ERR_DEVICE;
  }
  char device[LE_MIDI_DEVICE_CHARS];
  le_core_device(st->dest, device, sizeof(device));
  le_midi_out_set_device(m, device);
  if (MIDIClientCreate(CFSTR("segno"), NULL, NULL, &st->client) != noErr) {
    le_core_midi_out_close(m);
    return LE_ERR_DEVICE;
  }
  if (MIDIOutputPortCreate(st->client, CFSTR("segno MIDI out"), &st->port) !=
      noErr) {
    le_core_midi_out_close(m);
    return LE_ERR_DEVICE;
  }
  return LE_OK;
}

static int32_t le_core_midi_out_send(le_midi_out* m, const uint8_t* data,
                                     int32_t len) {
  le_core_midi_out_state* st =
      (le_core_midi_out_state*)le_midi_out_get_backend_state(m);
  if (st == NULL || st->port == 0 || st->dest == 0) return LE_ERR_DEVICE;
  /* One packet list carrying the whole message. Frames are tiny (a state frame
   * is well under 256 B); reject anything that would not fit one packet. */
  if (len > 512) return LE_ERR_INVALID;
  Byte storage[512 + sizeof(MIDIPacketList)];
  MIDIPacketList* pktlist = (MIDIPacketList*)storage;
  MIDIPacket* cur = MIDIPacketListInit(pktlist);
  cur = MIDIPacketListAdd(pktlist, sizeof(storage), cur, 0, (ByteCount)len,
                          (const Byte*)data);
  if (cur == NULL) return LE_ERR_DEVICE;
  if (MIDISend(st->port, st->dest, pktlist) != noErr) return LE_ERR_DEVICE;
  return LE_OK;
}

static int32_t le_core_midi_out_connected(le_midi_out* m) {
  const le_core_midi_out_state* st =
      (const le_core_midi_out_state*)le_midi_out_get_backend_state(m);
  const ItemCount n = MIDIGetNumberOfDestinations();
  for (ItemCount i = 0; i < n; ++i) {
    if (MIDIGetDestination(i) == st->dest) return 1;
  }
  return 0;
}

static const le_midi_out_backend kLeCoreMidiOutBackend = {
    le_core_midi_out_enumerate,
    le_core_midi_out_open,
    le_core_midi_out_close,
    le_core_midi_out_send,
    le_core_midi_out_connected,
};

const le_midi_out_backend* le_midi_apple_out_backend(void) {
  return &kLeCoreMidiOutBackend;
}

#else
typedef int segno_midi_apple_tu_unused; /* keep the TU non-empty off Apple */
#endif
