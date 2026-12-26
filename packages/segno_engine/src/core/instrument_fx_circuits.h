/*
 * instrument_fx_circuits.h — the analogue filters that the Auto Filters after
 * an instrument take (SEG-109): four circuits, each worked out as the network
 * it is, a frame at a time. In double throughout.
 */
#ifndef SEGNO_INSTRUMENT_FX_CIRCUITS_H
#define SEGNO_INSTRUMENT_FX_CIRCUITS_H

#include <stdint.h>

typedef enum fx_circuit_kind {
  FX_CIRCUIT_OSR,
  FX_CIRCUIT_MS2,
  FX_CIRCUIT_SMP, /* low-pass and high-pass only */
  FX_CIRCUIT_PRD
} fx_circuit_kind;

/* What it passes, in the order the filters' own types have. */
enum { FX_PASS_LOW, FX_PASS_HIGH, FX_PASS_BAND, FX_PASS_NOTCH, FX_PASS_MORPH };

/* The weights of low, band and high for a pass; `x`, for the morph, runs from
 * low over band, high and notch back to low, 0..4. */
void fx_pass_weights(int pass, float x, float weights[3]);

/* How much a resonance of `r` rings, 1 on the edge of ringing for good. */
static inline float fx_ringing(float r) {
  const float over = r > 1.0f ? r - 1.0f : 0.0f;
  return 4.0f * r / (3.0f * r + 1.0f) + 4.0f * over * over;
}

typedef struct fx_circuit_shape {
  fx_circuit_kind kind;
  int pass;
  int steep; /* 24 dB an octave, not 12 */
  double rate;
  float weights[3];
  double taps[5]; /* how the ladder's stages add up */
} fx_circuit_shape;

/* Its capacitors, and the voltages it was at last. */
typedef struct fx_circuit_section {
  double s[7];
  double at[7];
} fx_circuit_section;

/* One channel. All zeros is one that starts from rest. */
typedef struct fx_circuit {
  int32_t runs;
  fx_circuit_section section[2];
} fx_circuit;

void fx_circuit_shape_set(fx_circuit_shape* shape, fx_circuit_kind kind, int pass, int steep,
                          float morph, double rate);

/* A frame with the filter at `hz` and the resonance at `r`. */
double fx_circuit_run(const fx_circuit_shape* shape, fx_circuit* c, double x, float hz, float r);

#endif /* SEGNO_INSTRUMENT_FX_CIRCUITS_H */
