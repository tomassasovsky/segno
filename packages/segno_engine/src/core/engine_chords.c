/* engine_chords.c: the chords the Harmonizer's Auto mode sings on (SEG-85);
 * see engine_chords.h. */
#include "engine_chords.h"

#include <math.h>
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
  uint64_t notes[LE_MAX_MIDI_PORTS][2]; /* the notes each port holds */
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
  if (!isfinite(x)) x = 0.0f;
  x = x > 8.0f ? 8.0f : x < -8.0f ? -8.0f : x;
  memmove(in->past, in->past + 1, 3 * sizeof(float));
  in->past[3] = x;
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

static void le_chords_notes_changed(le_chords* c) {
  uint8_t held[128];
  int n = 0;
  for (int half = 0; half < 2; ++half) {
    uint64_t on = 0;
    for (int p = 0; p < LE_MAX_MIDI_PORTS; ++p) on |= c->notes[p][half];
    for (int i = 0; on != 0; ++i, on >>= 1) {
      if (on & 1u) held[n++] = (uint8_t)(64 * half + i);
    }
  }
  le_lx_midi_chord_update(&c->midi, held, n);
}

void le_chords_midi(le_chords* c, int32_t port, uint8_t status, uint8_t data1,
                    uint8_t data2) {
  if (c == NULL || port < 0 || port >= LE_MAX_MIDI_PORTS || data1 > 127) return;
  uint64_t* half = &c->notes[port][data1 >> 6];
  const uint64_t bit = (uint64_t)1 << (data1 & 63);
  switch (status & 0xF0u) {
    case 0x90u:
      if (data2 > 0) {
        *half |= bit;
      } else {
        *half &= ~bit;
      }
      break;
    case 0x80u:
      *half &= ~bit;
      break;
    case 0xB0u:
      if (data1 != 123) return;
      c->notes[port][0] = c->notes[port][1] = 0;
      break;
    default:
      return;
  }
  le_chords_notes_changed(c);
}

void le_chords_midi_gone(le_chords* c, int32_t port) {
  if (c == NULL || port < 0 || port >= LE_MAX_MIDI_PORTS) return;
  if ((c->notes[port][0] | c->notes[port][1]) == 0) return;
  c->notes[port][0] = c->notes[port][1] = 0;
  le_chords_notes_changed(c);
}

uint32_t le_chords_now(const le_chords* c) {
  if (c == NULL) return 0;
  uint32_t chords = c->midi.word << (LE_CHORD_BITS * LE_CHORD_MIDI);
  for (int i = 0; i < LE_CHORD_INPUTS; ++i) {
    chords |= atomic_load_explicit(&c->input[i].a_chord, memory_order_relaxed)
              << (LE_CHORD_BITS * i);
  }
  return chords;
}
