/* The Looper X's dynamics effects (SEG-129): its compressor, its transient
 * shaper, and the high-pass and gate behind its HP/Gate. Each matches the
 * Looper X: against the rig's captures the compressor scores -137 dB, the
 * transient shaper -128 dB and the HP/Gate -137 dB. Each runs in float32,
 * every operation in a fixed order, which is what holds the match at that
 * level.
 *
 * Each effect's settings are its own controls, each 0..1 (`set`). The
 * controls the racks never move keep the values the racks give them. Every
 * effect runs one sample at a time (`tick`); the compressor and the
 * high-pass glide their settings on their own sample counts. */
#ifndef ENGINE_FX_LX_DYNAMICS_H
#define ENGINE_FX_LX_DYNAMICS_H

#include <stdint.h>

/* The compressor. Settings: 0 threshold (0 to -60 dB), 1 ratio
 * (1 / (1 - 0.99 v)), 2 attack (0.1 to 300 ms), 3 release (10 to 4000 ms),
 * 4 make-up (the Looper X's 0..30 dB control, which applies 0 to 21.08 dB).
 * The knee is 15 dB and the mix all wet, as every rack sets them.
 *
 * The louder side's level feeds a one-pole envelope (attack above it,
 * release below), read in octaves through a 4097-point table of log2. The
 * static curve is three quadratics in octaves (below the knee, the knee,
 * above it); its coefficients and the make-up glide toward their settings
 * every 8 samples. Both sides take the same gain. */
typedef struct le_lx_comp {
  float fs, inv_fs;
  float p[5];
  float ratio;     /* 1 / (1 - 0.99 v) */
  float threshold; /* octaves (log2 of a level) */
  float knee;      /* octaves */
  float attack, release; /* the envelope's coefficients */
  float makeup;          /* octaves, the target */
  float glide;           /* the share of the way a glide covers: 265 / fs */
  /* The curve's targets: where the knee starts, its width, and the three
   * regions' quadratics (a, b, c: c + (b + a v) v). */
  float knee_lo, knee_span;
  float curve[9];
  /* What runs: the same, gliding */
  float makeup_now, knee_lo_now, knee_span_now;
  float curve_now[9];
  int32_t count; /* samples to the next glide step */
  float env;
} le_lx_comp;

/* The transient shaper. Settings: 0 attack, 1 attack length, 2 sustain
 * (each 50 % neutral). The rest are the Looper X's defaults: its envelopes'
 * speeds, its detector's 100 Hz high-pass, its curve, a 0 dB output and
 * the clip at full scale.
 *
 * A two-state high-pass splits off the input's highs; their level, held
 * and smoothed, feeds two pairs of one-poles. Each pair's ratio, while the
 * two are apart, sets a gain: the attack pair's on the highs, the sustain
 * pair's on the whole. */
typedef struct le_lx_transient_side {
  float x1; /* the last input plus the filter's offset */
  float s0, s1, h;
} le_lx_transient_side;

typedef struct le_lx_transient {
  float inv_fs;
  float p[3];
  int32_t cut_attack, cut_sustain; /* the setting under 50 %: a cut */
  float attack_amount, sustain_amount;
  float attack_fast, attack_slow;   /* the attack pair's coefficients */
  float sustain_fast, sustain_slow; /* the sustain pair's */
  float smooth;                     /* the held level's fall */
  float curve; /* how much of a ratio over 2 counts */
  float g1, g2, damp, out_coef; /* the high-pass */
  float level;                  /* the held level */
  float af, as, sf, ss;         /* the four envelopes */
  le_lx_transient_side side[2];
} le_lx_transient;

/* The high-pass. Setting 0 the corner (1000^v Hz on the Looper X's law;
 * its -3 dB point sits at about 0.55 of that). Resonance is 0, as the racks
 * set it. The corner glides toward its setting every millisecond. At its
 * lowest the filter still runs: flat within 0.16 dB to 20 kHz. */
typedef struct le_lx_hp_side {
  float x1; /* the last input plus the filter's offset */
  float s0, s1, h;
} le_lx_hp_side;

typedef struct le_lx_hp {
  float fs;
  float p;
  float corner, corner_now; /* cycles per sample */
  int32_t count, period;    /* samples to the next glide step, and between */
  float g, out_coef;
  le_lx_hp_side side[2];
} le_lx_hp;

/* The gate. Settings: 0 threshold (-120 to 0 dB), 1 release (the time it
 * takes to fall 20 dB, 1 to 3000 ms). Its attack (0.18 ms), its hold
 * (250 ms) and its depth (-120 dB) are the racks'. The level is the mean of
 * the two sides' |x|; above the threshold the hold restarts, and while it
 * runs the gain ramps up and the gate closes only 6 dB lower; once it runs
 * out the gain falls to the depth.
 *
 * With a detector time (ms > 0, segno's own: the Looper X has no such
 * control) the gate keys on that level's mean square over the time instead,
 * and a single sample 10 dB over the threshold opens it at once; such a
 * gate starts shut. */
typedef struct le_lx_gate {
  float fs;
  float p[2];
  float open, close; /* the thresholds */
  float thr;         /* the one in force */
  float floor;
  float rise; /* the attack's gain step a sample */
  float fall; /* the release's factor a sample */
  int32_t hold;
  int32_t count; /* hold samples left; under 0 once it ran out */
  float gain;
  int32_t rms;      /* the detector on */
  float env_coef;   /* its one-pole */
  float env;        /* the mean square */
  float crest;      /* a single sample this high opens it */
} le_lx_gate;

/* The high-pass into the gate, which keys on the high-passed signal. */
typedef struct le_lx_hp_gate {
  le_lx_hp hp;
  le_lx_gate gate;
} le_lx_hp_gate;

void le_lx_comp_prepare(le_lx_comp* c, float fs, const float* p);
void le_lx_comp_set(le_lx_comp* c, int param, float v);
void le_lx_comp_tick(le_lx_comp* c, float* l, float* r);

void le_lx_transient_prepare(le_lx_transient* t, float fs, const float* p);
void le_lx_transient_set(le_lx_transient* t, int param, float v);
void le_lx_transient_tick(le_lx_transient* t, float* l, float* r);

void le_lx_hp_prepare(le_lx_hp* h, float fs, float corner);
void le_lx_hp_set(le_lx_hp* h, float corner);
void le_lx_hp_tick(le_lx_hp* h, float* l, float* r);

void le_lx_gate_prepare(le_lx_gate* g, float fs, const float* p,
                        float detector_ms);
void le_lx_gate_set(le_lx_gate* g, int param, float v);
/* The detector: [detector_ms] for the RMS one, 0 for none. The gain and
 * the hold carry on; a detector switched on starts from silence. */
void le_lx_gate_detector(le_lx_gate* g, float detector_ms);
void le_lx_gate_tick(le_lx_gate* g, float* l, float* r);

/* The engine's per-sample entries (its kinds' kprocess), on a state that
 * starts with an le_lx_comp, an le_lx_transient or an le_lx_hp_gate: the
 * input through fx_sanitize, then the tick. Defined beside the ticks so
 * each one inlines its tick and keeps the pair in registers. */
void le_lx_comp_kprocess(void* ks, float* l, float* r);
void le_lx_transient_kprocess(void* ks, float* l, float* r);
void le_lx_hp_gate_kprocess(void* ks, float* l, float* r);

#endif
