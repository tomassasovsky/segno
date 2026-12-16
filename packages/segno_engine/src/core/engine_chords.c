/* engine_chords.c: the chords the Harmonizer's Auto mode sings on (SEG-85);
 * see engine_chords.h. */
#include "engine_chords.h"

#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#include "audio_ring.h"
#include "engine_fx_lx_chord.h"
#include "rt_alloc.h"
#include "segno_engine_api.h" /* LE_MAX_MIDI_PORTS */

/* About 0.7 s at 48 kHz: it only fills when the worker is starved. */
#define LE_CHORDS_RING (1u << 15)
#define LE_CHORDS_CHUNK 1024
/* Messages named at a time: together they cost less than one by one. */
#define LE_CHORDS_MSGS 256
_Static_assert(LE_MAX_MIDI_PORTS <= 8, "a note keeps a bit for each port");
/* How often the worker looks: while an input is heard, often enough to add
 * little to the time the chord itself takes; otherwise seldom. */
#define LE_CHORDS_BUSY_NS 2000000L
#define LE_CHORDS_IDLE_NS 20000000L

typedef struct le_chord_input {
  le_audio_ring ring;
  _Atomic uint32_t a_chord;
  /* The worker's. */
  float past[4]; /* the last four samples at the device's rate */
  double at;     /* how far past past[1] the next 48 kHz sample is */
  float block[LE_LX_CD_BLOCK];
  int fill;
  le_lx_chord_detector heard;
} le_chord_input;

struct le_chords {
  le_chord_input input[LE_CHORD_INPUTS];
  /* The audio thread's. */
  uint8_t ports[128]; /* the ports that hold each note, a bit each */
  /* The messages the chord is not named from yet, in order. */
  uint16_t msgs[LE_CHORDS_MSGS];
  int msg_count;
  le_lx_midi_chord midi;
  /* The worker's. */
  pthread_t thread;
  int running;
  _Atomic int a_stop;
  double step; /* device samples a 48 kHz sample */
  le_lx_chord_tables tables;
  float scratch[LE_LX_CD_LONG][2];
  float chunk[LE_CHORDS_CHUNK];
};

/* ---- the worker ---- */

/* The cubic through the four samples, [t] of the way from the second to the
 * third. The detector listens below 5 kHz, where this is flat at every
 * device rate; at 48 kHz [t] is 0 and the sample passes as it is. */
static float le_chords_between(const float p[4], float t) {
  const float c1 = 0.5f * (p[2] - p[0]);
  const float c2 = p[0] - 2.5f * p[1] + 2.0f * p[2] - 0.5f * p[3];
  const float c3 = 0.5f * (p[3] - p[0]) + 1.5f * (p[1] - p[2]);
  return ((c3 * t + c2) * t + c1) * t + p[1];
}

static void le_chords_hear(le_chords* c, le_chord_input* in, float x) {
  memmove(in->past, in->past + 1, 3 * sizeof(float));
  in->past[3] = le_chords_sample(x);
  for (; in->at < 1.0; in->at += c->step) {
    in->block[in->fill++] = le_chords_between(in->past, (float)in->at);
    if (in->fill == LE_LX_CD_BLOCK) {
      in->fill = 0;
      le_lx_chord_block(&in->heard, &c->tables, in->block, c->scratch);
      atomic_store_explicit(&in->a_chord, in->heard.word,
                            memory_order_relaxed);
    }
  }
  in->at -= 1.0;
}

static void* le_chords_main(void* arg) {
  le_chords* c = (le_chords*)arg;
  while (!atomic_load_explicit(&c->a_stop, memory_order_acquire)) {
    int any = 0;
    for (int i = 0; i < LE_CHORD_INPUTS; ++i) {
      le_chord_input* in = &c->input[i];
      size_t got;
      while ((got = le_audio_ring_pop(&in->ring, c->chunk,
                                      LE_CHORDS_CHUNK)) > 0) {
        any = 1;
        for (size_t k = 0; k < got; ++k) le_chords_hear(c, in, c->chunk[k]);
      }
    }
    const struct timespec ts = {0, any ? LE_CHORDS_BUSY_NS : LE_CHORDS_IDLE_NS};
    nanosleep(&ts, NULL);
  }
  return NULL;
}

/* ---- lifecycle ---- */

le_chords* le_chords_create(int32_t sample_rate) {
  if (sample_rate <= 0) return NULL;
  /* The audio thread writes the MIDI state in this struct: from the
   * fork-shielded, prefaulted allocator (rt_alloc.h). */
  le_chords* c = (le_chords*)le_rt_alloc_prefaulted(sizeof(le_chords));
  if (c == NULL) return NULL;
  memset(c, 0, sizeof(le_chords));
  c->step = (double)sample_rate / LE_LX_CHORD_RATE;
  le_lx_chord_tables_init(&c->tables);
  le_lx_midi_chord_init(&c->midi);
  int ok = 1;
  for (int i = 0; i < LE_CHORD_INPUTS; ++i) {
    le_lx_chord_init(&c->input[i].heard);
    ok = ok && le_audio_ring_alloc(&c->input[i].ring, LE_CHORDS_RING);
  }
  c->running = ok && pthread_create(&c->thread, NULL, le_chords_main, c) == 0;
  if (!c->running) {
    le_chords_destroy(c);
    return NULL;
  }
  return c;
}

void le_chords_destroy(le_chords* c) {
  if (c == NULL) return;
  if (c->running) {
    atomic_store_explicit(&c->a_stop, 1, memory_order_release);
    pthread_join(c->thread, NULL);
  }
  for (int i = 0; i < LE_CHORD_INPUTS; ++i) {
    le_audio_ring_release(&c->input[i].ring);
  }
  le_rt_free(c);
}

/* ---- the audio thread ---- */

void le_chords_push(le_chords* c, int source, const float* in, int32_t stride,
                    float trim, int32_t n) {
  if (c == NULL) return;
  float part[128];
  for (int32_t at = 0; at < n; at += 128) {
    const int32_t k = n - at < 128 ? n - at : 128;
    for (int32_t i = 0; i < k; ++i) part[i] = in[(at + i) * stride] * trim;
    (void)le_audio_ring_push_frame(&c->input[source].ring, part, (size_t)k);
  }
}

/* Names MIDI's chord from the messages that wait. */
static void le_chords_name(le_chords* c) {
  le_lx_midi_chord_run(&c->midi, c->msgs, c->msg_count);
  c->msg_count = 0;
}

static void le_chords_msg(le_chords* c, int msg) {
  c->msgs[c->msg_count++] = (uint16_t)msg;
  if (c->msg_count == LE_CHORDS_MSGS) le_chords_name(c);
}

/* [port] holds [note] or not: its message. A note that several ports hold
 * counts once, and is let go when the last of them does. */
static int le_chords_hold(le_chords* c, int32_t port, int note, int on) {
  const int before = c->ports[note];
  const int now = (before & ~(1 << port)) | on << port;
  c->ports[note] = (uint8_t)now;
  return note | (on ? LE_LX_CHORD_MSG_ON : 0) |
         ((before != 0) != (now != 0) ? LE_LX_CHORD_MSG_HOLD : 0);
}

/* Lets go of what [port] holds: 1 when it held any note. */
static int le_chords_let_go(le_chords* c, int32_t port) {
  int any = 0;
  for (int at = 0; at < 128; at += 8) { /* eight notes at a time */
    uint64_t eight;
    memcpy(&eight, c->ports + at, sizeof eight);
    if (!(eight & (0x0101010101010101ull << port))) continue;
    any = 1;
    for (int note = at; note < at + 8; ++note) {
      if (c->ports[note] >> port & 1) {
        le_chords_msg(c, le_chords_hold(c, port, note, 0));
      }
    }
  }
  return any;
}

void le_chords_midi(le_chords* c, int32_t port, uint8_t status, uint8_t data1,
                    uint8_t data2) {
  const int kind = status & 0xF0;
  if (kind != 0x90 && kind != 0x80 && (kind != 0xB0 || data1 != 123)) return;
  if (c == NULL || port < 0 || port >= LE_MAX_MIDI_PORTS || data1 > 127) return;
  if (kind == 0xB0) {
    (void)le_chords_let_go(c, port);
    le_chords_msg(c, LE_LX_CHORD_MSG_NAME);
    return;
  }
  const int on = kind == 0x90 && data2 > 0;
  le_chords_msg(c, le_chords_hold(c, port, data1, on) | LE_LX_CHORD_MSG_NAME);
}

void le_chords_midi_gone(le_chords* c, int32_t port) {
  if (c == NULL || port < 0 || port >= LE_MAX_MIDI_PORTS) return;
  if (le_chords_let_go(c, port)) le_chords_msg(c, LE_LX_CHORD_MSG_NAME);
}

uint32_t le_chords_now(le_chords* c) {
  if (c == NULL) return 0;
  le_chords_name(c);
  uint32_t chords = c->midi.word << (LE_CHORD_BITS * LE_CHORD_MIDI);
  for (int i = 0; i < LE_CHORD_INPUTS; ++i) {
    chords |= atomic_load_explicit(&c->input[i].a_chord, memory_order_relaxed)
              << (LE_CHORD_BITS * i);
  }
  return chords;
}
