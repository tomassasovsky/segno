# Ableton Live device presets on the pedal — brainstorm

<!-- cspell:words unmodulated urandom allpasses Portamento vDSP unipolar bipolar fmaf multiply-adds decimates FIR adv adg Lfo Vec Wavetable wavetables ADSR BLEP BLAMP wavefolder crossfading prewarp Modwheel detuned unnormalized Clob Sallen linearised transconductance kModBy kCarriers Celesta transconductances autocorrelation tfz unmeasured retriggered isolations Geigerzaehler Bellatine Keystrike Numan uncentred dfit Grimer Perc Tesseract Tesseract's auxenv fdrive fltkey keyscale lfofree minatt noteoff penv penvd rndpan Basscycle spr Floot Halfstep fenv restruck fmdrive oscvol unsmoothed circ nornd Cardano baselined prewarped Horner ulp Cytomic diodeshaper buffershaper mt19937 Simper polyBLEP polyBLAMP unnormalised powf Gaussians Padé automatable sincos fma twiddle Nyquist opvol lfob nointerp opbass tess allpass -->

**Date:** 2026-11-24
**Issue:** SEG-109 (related: SEG-57, Segno's own instrument voices)
**Status:** decisions locked with the owner (2026-11-24); Drift's behavior
described (2026-11-25), with the open items listed; ready for `/plan`.

## Problem / motivation

The owner has Live 12 Suite's device library
(`~/Documents/Ableton Live Devices`: 2,214 presets) and wants to play those
instruments and effects on the Segno pedal. A preset holds only parameter
values. The sound comes from Live's devices, so Segno needs its own devices
that behave like Live's, plus a reader that turns a preset into settings for
them. Instruments come first, starting with Drift.

## What a preset is

- `.adv` (one device) and `.adg` (a rack) are gzip-compressed XML, schema
  `MajorVersion="5" MinorVersion="12.0_12203"`, written by Live 12.2.
- The root holds one element named for the device (`<Drift>`, `<Pedal>`,
  `<Operator>` ...). Each parameter is an element with a `<Manual Value=...>`
  (the stored value in the parameter's own unit: Hz, seconds, 0..1, an enum
  index or a boolean) and usually a `<MidiControllerRange>` with its min and
  max. Enums are stored as bare indices; their names live in Live.
- The library by folder: 11 instruments with presets (Operator 331, Wavetable
  270, Tension 107, Drift 89, Meld 84, Sampler 76, Analog 58, Simpler 38,
  Collision 33, Electric 17, Impulse 13), 45 audio effect folders and 11 MIDI
  effect folders. Sampler, Simpler and Impulse presets reference sample files
  that are not in this folder.

### Drift's parameters (all 89 presets)

80 parameters in ten groups: `Oscillator1_*` (Type 0..6, Shape, ShapeMod,
ShapeModSource, Transpose -2..3 octaves), `Oscillator2_*` (Type 0..4, Detune
-7..7, Transpose -3..2), `Mixer_*` (two oscillator gains and noise, 0..+6 dB
as 0..1.995 linear, on switches), `Filter_*` (low-pass Type 0..1, Frequency
20 Hz..20 kHz, Resonance 0..1.01, high-pass 10 Hz..20.5 kHz, key Tracking,
two mod sources and amounts, per-source filter routing), `Envelope1_*` and
`Envelope2_*` (ADSR, attack 0..60 s, decay 5 ms..60 s, release 10 ms..60 s),
`CyclingEnvelope_*` (Mode 0..3, Rate 0.17..1700 Hz, Ratio, Time, SyncedRate
0..21, MidPoint, Hold), `Lfo_*` (Mode 0..3, Shape 0..8, Rate, Ratio, Time,
SyncedRate, Amount, mod source and amount, Retrigger), `PitchModulation_*`
and `ModulationMatrix_*` (three slots of source 0..7, target 0..11 (presets use up to 10), amount
-1..1), and `Global_*` (VoiceMode Poly / Mono / Stereo / Unison, VoiceCount
0..4, depth per mode, DriftDepth, Glide 0..2 s, Legato, PitchBendRange,
VolVelMod, Volume, Transpose -48..48, Envelope2Mode, ResetOscillatorPhase,
HiQuality).

The full table, with every range and the values the presets use, comes from
a script that reads the presets; it is reproduced in the plan, not committed
with preset data.

## How the match is checked

Each device is Segno's own code, written from the behavior description in
this doc. The check is a null test: the same preset values and notes are
rendered in Live 12.2.7 and in Segno, one render is subtracted from the
other, and the level of what is left is the score. A render that runs the
same arithmetic cancels Live's to the float floor. Live's renders are the
check, not a source of fitted parameters: a value found by measuring the
renders is tagged **[measured]** where it appears, and nothing else is
fitted to them.

### Boundary

Segno's code is its own. A table that follows a rule is built from that
rule; a table or constant set with no rule behind it, which an exact match
needs, is kept as data, and it reproduces Live's device. No Ableton presets
are committed or shipped; Segno reads presets from the user's own copy.

Each device's behavior is written as a description (this doc), and the code
cites the description.

## Drift: behavior

Described 2026-12-02 and checked against every fit and held-out render of
Live 12.2.7's Drift. Tags: **[data]** a table or constant set with no rule
behind it, kept as data, which reproduces Live's device; **[host]** a
property of how Live's renders were made, not of the device. Segno's code
(`drift_voice.c`) follows this description in a fixed operation order and
precision: a step that is one fused multiply-add is `fmaf`, every other
operation is separate, the f64 steps run in f64, and contraction is off for
the file.

### Rates and structure

- 32 voices in 8 blocks of 4 lanes; one call of the voice tick renders one
  sample of a block's four lanes. The tick has one variant for each
  combination of oscillator 1's type, oscillator 2's type, the filter and
  three switches: Envelope 2 cycling, the cycling envelope in Ratio mode and
  the LFO in Ratio mode.
- A host buffer is cut into chunks of at most 32 samples; parameter events
  are applied at their sample (ramps linear in f64), MIDI at its sample,
  then one output sample. Segno applies changed values at each 32-sample
  chunk counted from init, or at once at a note-on or note-off. Tempo
  changes apply when they arrive (Live takes them between buffers), and
  pitch bend and the other expression at their sample, as MIDI.
- A block whose lanes are all free (Env 1 at most 0.001, stage 0, gate off)
  does not tick: only its LFO phases advance. An active block ticks all four
  lanes, free ones included (their whole chain runs).
- HiQuality: the device would tick twice per sample below 50 kHz and
  decimate with a halfband, but the flag that turns the decimator on is set
  only when the new rate exceeds the rate in force, and Live's renders run
  at the host rate with HiQuality on (no halfband delay; they null at the
  host rate). Segno runs at the host rate and stores HiQuality without
  effect.

### Shared approximations

- exp2: x + 127 clamped to 0..255, integer part to the exponent, a
  fourth-order Horner polynomial of fused steps for the fraction
  (0x3c5cfc5e, 0x3d55b4ee, 0x3e771411, 0x3f316bbb, 1); exact at integers.
  Used for every pitch, gain and modulation factor.
- log2: exponent plus a rational form of the mantissa (m (m (m a + b) + c))
  / (m + d) with a = 0xbd1d6217, b = 0x3ec6d2bb, c = 0x4007a7e2, d =
  0x3fbc1962.
- A one-pole coefficient 1 - 0.001^(1 / (rate T)): x = (ln 0.001 / (rate T))
  log2 e, then 1 - 2^x with 2^x rounded to the nearest integer and a cubic
  for the rest, in f32 (glide, the 1 ms fade), and the same in f64 with its
  own cubic for decay and release.
- Sine: an odd seventh-order polynomial on [-pi/2, pi/2] (0xb93fba43,
  0x3c0810f6, 0xbe2aa62a, 0x3f7fffe4), for the LFO, the noise, the
  pulse's bumps and the pan law.
- The two-word xorshift (shifts 10, 13, 10), its output's top 23 bits a
  uniform in [-1, 1).

### Parameters

A preset stores each parameter in its display unit. Live turns it into a
position 0..1 on the parameter's curve, in f32, through the parameter's
converter; the device receives that position unchanged and maps it back in
f32. The saved values are the converters' own output: Live writes 19999.9961
for Frequency at its top, which is exp2f(a + b) with a = log2f(20), b =
log2f(20000) - a. Each position is clamped to 0..1 (`t < 0 ? 0 : min(t,
1)`). Segno runs both halves in this order:

- linear: `v = (x - min) / (max - min)`; back `fma(v, max - min, min)`.
- power: `v = powf((x - min) / (max - min), 1 / k)`; back `fma(powf(v, k),
  max - min, min)` (Attack, Decay, Release k = 5, Time k = 3.45, Glide k =
  4, Volume k = 1).
- bipolar power (the amounts k = 3.33, Osc 2 Detune k = 3 over -7..7): with
  h = range x 0.5, c = min + h, s = 2 / range, for x < c `v = fma(powf((c -
  x) s, 1/k), -0.5, 0.5)`, else `v = powf((x - c) s, 1/k) x 0.5 + 0.5`
  (multiply, then add); back `fma(powf(2 (v - 0.5), k), h, c)` or `c -
  powf(fma(v, -2, 1), k) h`.
- two power segments joined at position q: below mid `v = fma(1 - t, 0, q
  t)` with `t = powf((x - min) / (mid - min), 1/k1)`, else `v = fma(1 - t,
  q, t)` with `t = powf((x - mid) / (max - mid), 1/k2)`; back `t = v / q` or
  `(v - q) / (1 - q)`, `t = fma(1 - t, 0, t)`, `fma(powf(t, k), …)`. The LFO
  and cycling rates: 0.17..20..1700 Hz, q = 0.5, k = 3 and 3.5. The mixer
  gains: 0..0.0079432823 (-42 dB)..1.995268 (+6 dB), q = 0.1, k = 1 and 2.
- exp2: `v = (log2f(x) - a) / b`; back `exp2(fma(v, b, a))` through the exp2
  above.

The divisions are f32 divisions, `1 / k` included; log2f and powf are the
platform's. Live's renders come from macOS, whose log2f and powf are not
correctly rounded, so on Linux a rare value can land an ulp away. Integers
round, switches are `v >= 0.5`. The non-automatable ones (Voice Mode, Voice
Count, Pitch Bend Range, Serial Number, HiQuality) change at buffer starts.

### Pitch

- A note's frequency: exp2((n - 69) / 12) x 440 through the exp2 above.
- Drift Depth's per-key tuning: for notes 24..83 the frequency blends toward
  a target per key, r = ((1 - w) f + w T[n]) / f with w = depth x 1.7241380
  (no clamp); T is **[data]**, 60 floats. The target enters the glide's Hz
  and semitone targets, not the note gain or the Key source.
- Drift Depth's per-voice offsets: an mt19937 seeded with the Serial Number,
  restarted at every change of the serial or the depth; per block three
  draws of four lanes (two outputs make a double in [0, 1), low word first,
  rounded to f32, then 2 (x - 0.5)); osc 1 2^(r1 x 0.0192 depth), osc 2 that
  times 2^(r2 x 0.0012 depth), the cutoff 2^(r3 x 0.0192 depth). This
  replaces the measured per-voice tables: serials 0, 2217915 and 8388607
  come out at the values measured from Live's renders (round 17, 20).
- Glide: a one-pole in Hz and one in semitones, coefficient 1 - 0.001^(1 /
  (rate T)), T = Glide's seconds; on only in Mono while a second key is
  held.
- The oscillators' step: Transpose ratio x (bend x (glided Hz / rate)),
  times the pitch modulation; osc 1 x its octave ratio x (Unison detune x
  drift 1); osc 2 x ((its octave x detune ratio) x (detune x drift 2)) x the
  matrix's Osc 2 Detune factor, each clamped to +-0.49999988.
- Pitch bend: 2^(bend x PBR / 12) for every voice.

### Oscillators

Phase accumulators with a shared phase offset (the pitch slots in phase
mode, clamped to +-0.99999988); the waveform reads the phase from before the
step plus the last offset; band-limiting uses the unclamped effective step:

- Saw: hard-synced, slave ratio 1 + 10 shape, polyBLEP at the slave's
  jump with the width scaled by the ratio.
- Shark Tooth: w = s + 0.1 (1 - s); a falling ramp inside a window of
  width w centred on 0.75, the triangle outside, polyBLAMP corners, a
  polyBLEP at the window's end.
- Triangle: polyBLAMP corners, gain 1 + 7 shape, six asymmetric folds
  (4.22, -5.75, 2.31, -2.73, 1, -1).
- Rectangle: width 0.5 + 0.49 shape (shape not clamped, so below 0 it
  narrows), two polyBLEPs.
- Pulse: slave ratio 1 + 10 s, duty 0.2 + 0.79 s, a band-limited pulse
  crossfading into half-sine bumps, windowed (1 - (x - 1)/(k - 1))^2.
- Sine: a parabolic sine through a fold, gain 1 + 4 shape.
- Saturated: clamp((shape + 0.25) tri, +-0.25) through a parabola, x 0.65
  (shape not clamped).
- Osc 2 runs the same code with shape 0.
- Noise: two xorshift steps per sample, Box-Muller (radius
  sqrt(-2 ln u) through log2, angle sin(pi/2 u)), clamped to +-10.

### Mixer and filters

- Each oscillator x (On ? its gain modulation : 0) x its gain.
- The noise x (On ? its gain modulation : 1) x g, with g = sqrt(rate /
  48000) x 0.25667 x max(On ? level : 0, 1e-4). So the noise is never off:
  switched off, or at level 0, it plays at -80 dB below full level,
  unmodulated. Routed sources sum into the filter path, clamped to
  -1.6..+0.8 and x 0.25; the bypass is (all - routed) x 0.12821534.
- Filter I: two trapezoidal one-poles at g/sqrt(3.3) and g sqrt(3.3), each G
  = g/(1 + g) clamped to 1e-5..0.998; feedback k = max(r', 0.001)(1 +
  1/3.3), r' held back above resonance 1 and 0.075 of the rate; the
  zero-delay loop solved in closed form (Cardano, an exp2/log2 cube root and
  one Newton step), the feedback through v - 2(0.55032 v)^3, output 1.5 x
  the same curve of the clamped node; input x 2.5 / 1.5; three Gaussians of
  injected noise per sample (2e-5 at the output node, a rumble 0.6 fc / (fc +
  10)^2 at the input, a tenth of that at the second); x 0.31622776 into the
  high-pass.
- Filter II: two sections of an MS-20 style Sallen-Key model built from its
  components (2.2 nF, 10 uF / 10 kOhm couplings, 300 K, 5.1 V), two
  linearised passes per sample, the second section's feedback (0.7 r + 0.5
  (1 - r)) of the first's, input x 3, output x 2/9; the diode and buffer
  curves are cubic splines, **[data]** 32 x 4 floats (domain -3..3) and 24 x
  4 (-6.8..9), each with its header. A filter at rest starts from its
  zero-input operating point (eight passes).
- Cutoff = Frequency x (drift C x key tracking) x 2^(10 x modulation),
  clamped to 10..20000 Hz; resonance + the matrix's sum, clamped to 0..1.3.
  Key tracking 1 + (F / 440 - 1) x Tracking, F the note's target Hz.
- High-pass: a linear trapezoidal state-variable filter, damping 0.6802721,
  20..20000 Hz.
- Resets: an idle block's first note starts its low-passes at rest (filter I
  1e-4 in both states) and keeps the high-pass; a stored resonance above
  0.99 kicks them with an impulse; Reset Oscillator Phase on a silent lane
  resets that lane's oscillators, low-pass and high-pass.

### Output

- Each lane: (bypass + high-pass) clamped to +-L, L falling from 0.34 to
  0.27 as the louder oscillator's gain goes from -1.5 to 3, x the amplitude
  (Env 1 x (1 - VV + VV vel) x Main Volume's gain), x the note gain, x
  3.1622686.
- Note gain: 1 % of the ISO 226:2003 40-phon contour relative to 20 Hz,
  interpolated at tenth-decade points; Segno computes the contour from the
  standard, rounded to hundredths, which gives Live's 29 values bit for bit.
- Modes: Poly sums the lanes; Stereo sends even and odd lanes to mid and
  side (side x Spread); Unison weights the lanes (gain -6.5 dB,
  constant-power pan at -1, -0.5, 0.5, 1, detunes **[data]** 0x3f83249b,
  0x3f818fda, 0x3f7ce9f0, 0x3f79dd5b, both blended by Strength); Mono runs
  block 0 at 0, -12, -12, -24 semitones with Thickness gains (-1 dB). The
  sum x Volume (linear).

### Modulation

- Envelopes: stage 0 is release and idle, 1 attack (linear from the level it
  starts at, N = rate x Attack samples), 2 decay and sustain, -1 the 1 ms
  fade a waiting note gets; y = clamp(y + ((T - y) k + i)).
- Cycling envelope: a triangle peaking at MidPoint over the middle 60 %
  of the knob, crossfading into a quartic spike, Hold scaling 1/(0.05 h
  + 1 - h); its phase restarts at every note.
- LFO: shapes 0..8; start phases 0.25, 0.25, 0.5, 0.5, then 0; Sample & Hold
  and Wander step their generator every tick; Amount x its mod source's
  gain; the step clamped to +-0.49999988.
- Sources: Env 1, Env 2 or the cycling envelope, LFO, Key
  (log2(f / 440) / 10), velocity, mod wheel, pressure, slide (the last
  three and velocity through 20 ms ramps); bipolar and unipolar views.
- The matrix's eleven targets with the gain form (1 - |a|) + |a| u (or
  1 - u); pitch ranges 4, 4, 2, 10, 4, 2, 2, 2 octaves; the LFO in Ratio
  mode on a pitch slot (and the cycling envelope cycling in Ratio mode)
  moves the oscillators' phase instead.

### Voices

- Busy: Env 1 above 0.001, or a stage, or the gate. Allocation (Poly,
  Stereo, Unison slots of 1, 2, 4 lanes): the same note on a busy slot
  reuses it; else the first free slot from the one allocated last, round
  robin over the first n; else the oldest stamp. A slot is stamped only
  when allocated, so a same-note reuse keeps its place in the steal order.
  Voice counts 4, 8, 16, 24, 32 lanes.
- Mono's held-note stack takes 32 notes; a note-off removes every entry of
  that note, and if it was the sounding note the top of the stack starts
  again. A release during a waiting note's 1 ms fade drops the waiting note.
- Reset Oscillator Phase: a note on a busy lane waits for the 1 ms fade.
- A note start sets the gate, velocity (ramped if the lane sounded), Key,
  note gain, per-key tuning, the LFO's retrigger (lane 0's two draws),
  Legato's envelope restart and the cycling phase.
- A voice mode change resets every block and the allocator.
- A preset load fades the voices (Cut) before it sets its values: a voice
  mode change, and a filter type change's rest of the low-passes, wait
  until no lane is in its 1 ms fade, or for the next note-on, so the fade
  runs out in the old mode and filter.
- Segno's engine semantics stay on top: origins, sustain contributors,
  Cut (Live's 1 ms fade), the engine's voice limit. Mono's stack drops a
  released origin's entries all at once (one restart, and another origin's
  same note plays on); a full stack lets go of its oldest entry. The
  engine's voice limit caps Mono's lanes as it caps a slot's, and its
  budget fades the voice struck longest ago. A limit below Mono's sounding
  lanes fades the highest first (3, then 2, then 1); the note stays held
  on the rest. In Poly, Stereo and Unison a same-note reuse needs the
  slot's origin too, so another origin striking a note already sounding
  takes a slot of its own and its release leaves the first one held.

### What cannot null, and why

- The noise source, filter I's injected noise, Sample & Hold and Wander are
  seeded per instance from the operating system (`/dev/urandom`, eight words
  per generator and block), so two of Live's own renders of a patch differ.
  Segno seeds its own generators.
- Because the noise never switches off (Mixer above), every Drift
  render carries that OS-seeded noise at least at the 1e-4 floor: about
  -92 dB of white noise into the mixer, shaped by the low-pass. That is
  the floor of every render, filter II included: Live's residual has
  the noise path's spectrum 89 dB down even with Noise off, and on
  every filter II render it matches the difference between two of
  Segno's own draws within 0.5 dB, so no deterministic error is left
  that the renders can show. Filter I adds its own injected noise on
  top (its floor is about -75 dB).
- Chaotic patches amplify that floor: held-out `v-rogue` (filter II at
  resonance 0.82 in Mono, with glide) nulls to -107 dB for 4.1 s, then
  in the release the difference grows by about 17 dB every 500 samples,
  from 1e-6 to the signal's size; two of Segno's draws part the same
  way.
- **[host]** Live's renders start 5120 samples after the device's reset (ten
  512-sample buffers), which free-running LFOs show (Segno's check runs that
  long first).
- **[host]** In longer note sequences (`dk-*`, `dv-poly-hi2`, `free-tie-*`)
  Live starts some notes exactly one sample late, and the render is exactly
  0 on the sample before, so the note reached the device a sample later; in
  `dk-*` notes 2, 4, 7, 9, 12, 14, 17 and 19 of every 20 (0.34, 1.02, 2.04,
  2.72 … beats). No rounding of the beat times (floor, ceil or nearest of
  beat x 24000, in f64 or f32, absolute or relative to any buffer size and
  phase up to 4096) gives that set, so the rule is in Live's sequencer and
  is not known; Segno's check places notes at the nearest sample.

## Operator: behavior

What Segno's Operator does, written 2026-12-02 and checked by nulling
Segno's renders against Live 12.2.7's renders of the same presets: a part
that matches cancels Live's render to −100 dB or better. Tags:
**[measured]** where a render settled a detail; **[open]** not settled.
Segno's implementation is `operator_voice.c`, written from this
description.

### Precision and rates

- Everything per voice runs in single precision; some multiply-adds are
  fused, where Segno calls `fmaf`, and nowhere else (the file is built
  with contraction off). The voices are summed in
  double.
- Operator's resolution is one sample: envelope segments last whole
  samples, rounded to nearest. Modulation moves on a 16-sample tick
  (ModulationResolution 2): an operator's modulation level, the output
  gains and the Clean filter's coefficients ramp linearly over a tick.
- A tick runs in two parts. At its sample the event envelopes step and
  the filter's modulation takes the LFO's output so far. After that
  sample the LFO's output from it reaches the other destinations, and the
  operators' levels and the output gains ramp from the next sample.
  **[measured: the LFO destination B renders on volume, pan, an
  operator's volume and the LFO rate null to the bit]**

### Shared tables

- 2^x for x in −32..32 at 512 points a unit, `exp2f(i/512 − 32)`, read
  cubically for pitch (`440 · 2^((p − 69)/12)`) and linearly for key and
  level scaling, envelope time factors and pitch-envelope ratios. The
  cubic is a four-point form with fused steps.
- The Sync LFO's Hz back to a note: tables of `12 log2(f/440) + 69` over
  1..22050 Hz (5512 points) and 0.001..10 Hz (2048 points).

### Operators and the kernel

- A wave is a 4096-sample table and a guard sample. Additive waves (Sine,
  Saw N, Square N, Triangle, User) come from their harmonic series by
  inverse FFT, harmonic k entering as an imaginary part of −amplitude/2;
  Sine 4/8 Bit truncate to 2^(bits−1) steps a unit before the table is
  peak-normalized, the peak kept as the wave's gain. Saw N's amplitudes
  are `0.63661975/k` and Square N's `1.2732395/k` in single precision;
  Triangle's `±(8/(π·π))/k²` with π rounded to float first.
  **[measured: every wave render nulls to the bit]**
- The FFT is 4096 points, every rounding fixed: the real signal is a
  2048-point complex one (even samples real, odd imaginary), the half
  spectrum folded in before the inverse and unfolded after the forward
  with fused multiply-adds on `cos(kπ/2048)` and the sine from the same
  sincos call; the inverse runs the forward complex transform on the
  spectrum with real and imaginary parts swapped. The complex transform
  is 2048 = 16 × 8 × 16: 128 16-point transforms, a twiddle `W2048^(j0 q)`
  by fused multiply-adds, 16 8-point transforms with `W128^(b k)` folded
  into their coefficients, and 128 16-point transforms. A 16-point
  transform is two 4-point passes, the first with `W16^(p q)` folded in
  for every group but the first (which adds and subtracts), the second
  adding and subtracting. A folded-in coefficient makes each output a
  chain of fused multiply-adds over the inputs in order, real then
  imaginary, from +0; the 8-point transforms take their four input pairs
  starting at a pair that depends on b (a stored 16-entry table) and
  going round. Coefficients are double-precision `cos` and `sin` rounded
  to float. **[measured: the dense FM chains alg-00..09 and fm-b null to
  the bit, from −80..−90 dB]**
- A band-limited copy (Antialias) is the full table's forward FFT halved
  and divided by 4096, the bins above its limit and the Nyquist bin
  cleared, and the inverse.
- Saw D falls from 1 in 4095 steps of 2/4095, each sample one fused
  multiply-add `fma(i, −2/4095, 1)`, its last sample 1 again; Square D is
  +1 for the first half. **[measured: wave-10 and the Saw D filter-envelope
  renders null to the bit]**
- Noise Looped: op-05's fixed-seed table (seed 0x275B6ACF), frequency ×1/64.
  Noise White reads its own fixed table (seed 0x1D3EC3F7) one sample per
  engine sample and jumps to a random place every tick, from a per-voice
  generator.
- An operator's increment is `(f_voice · ratio) · (multiplier · 4096 / rate)`,
  in fixed mode `Hz · (multiplier · 4096 / rate)`, times the LFO's and
  pitch envelope's factor (1 when neither runs). The LFO at full amount
  takes the factor below 0 and the phase runs backwards. **[measured:
  lfo-zero and lz renders, from +3 dB to below −108 dB]**
- Ratio: Coarse (0 means 0.5), plus `vc · (vel/127 · 16)` with
  VelCoarseScale, rounded when quantized, kept within 0.5..48; then
  `r + Fine/1000 · r` (fused). Fixed: Frequency × the decade ladder, the
  velocity scaling through the exp2 table, rounded to whole multiples when
  quantized, Spread's detune as a ratio.
- The voice's kernel: all four operators each sample,
  each reading the buses of the previous sample (or its own last output),
  so every modulation path is one sample late; outputs add to the buses
  A, B, C, D in that order. Per operator: `y = (x0 b0 + b1 x1 + b2 x2) −
  a1 y`; `p = phase + (inc + y)`; index `(int)p & 4095`; `phase = frac +
  index`; the sample (truncated, or interpolated `t0 + (t1 − t0) frac`);
  `env = a + env · b`; `out = amp · (sample · env)`. **[measured: fm-b01 nulls at −124 dB
  with the late path, −51 without]**
- Routing per algorithm: the bus each operator reads and writes.
- Tone sets the input filter of every operator that reads a bus: Tone's
  0..1 maps to 30 Hz..22 kHz on a log scale (double precision), at most
  half the engine rate; `t = tan(π fc / rate)`, `b0 = −8192/(1/t + 1)`,
  `b2 = −b0`, `a1 = (1 − 1/t)/(1/t + 1)`. A feedback operator's filter is
  the FIR `k·(0.75, −0.5, −0.25)`, `k = fb · 4096 · −2`, fb = (Feedback
  route × Feedback)/100 × 0.3333 (not a third).
- Level: `gv · (gk · Volume)`, gv = `4 g²` with `g = vs (vel − 0.5) + 0.5`
  (fused), gk from the exp2 table at `ks (key − 60)/12`. The operator's
  envelope scale is `wave gain · level`, 0 when the operator is off.
- Phase at the note: `(int)(Phase/100 · 4096)`, or a random draw with
  Retrigger off; the input histories clear.
- Antialias doubles the engine rate (increments and envelope times), picks
  the richest band-limited copy whose limit × the whole increment stays
  under 2048, and decimates through two first-order allpass pairs, the
  second path a sample late, each allpass `x₁ + c (x − y₁)` fused,
  coefficients an order-4 half-band set (0.079866424, 0.54535365 |
  0.28382933, 0.8344119), stored as data (owner-approved, SEG-109).
  **[measured: aa-saw nulls to the bit]**

### Envelopes

- The shared ADSR: states attack, decay, loop return, sustain, release,
  fast fade, off. It steps once a sample, or (an event envelope) once a
  modulation tick of 16 samples. Each state's length in steps is
  `round(time · rate/1000 / step · F_vel · F_glob · F_mod)`, at least the
  step's size (so an event envelope's state lasts at least 16 ticks);
  sustain's settle and the fast fade take 1 ms, at least 32 steps. At a
  state's end a timer moves it on, on the tick grid.
- An event envelope (the filter envelope, and the pitch envelope's copy
  that drives destination B) starts at the note, passes its start on, and
  computes its next value; each tick a state that has run its time moves
  on first, then it passes on the value it computed the tick before and
  computes the next. A note-off at a tick's own sample does not count that
  tick.
- Operator and LFO envelopes use the linear/one-pole generator: slope 0
  steps `a = (target − y)/n, b = 1`; slope 1 runs `b = 1 − c, a = c ·
  target`, `c = 1e−12 − ln(ε/max(2ε, |y − target|))/max(n, 10)`, ε =
  10^−4.2 (fused); any other slope keeps the coefficients it had, so the
  value holds.
- Pitch and filter envelopes use the curved generator: a straight line
  weighted 1 − |s| plus a shape weighted |s| read from 4096-point integer
  tables of `e^−x` and `1 − e^(x − 4.2 ln 10)` over x in 0..3.95 ln 10,
  normalized 1..0, with a 30-bit phase.
- At the note the attack starts at the initial level, or the decay at the
  peak when the attack is the minimal 0.1 ms; the decay starts at the peak;
  sustain at the sustain level. Release and steal start from the current
  value.
- A carrier's envelope ends early: below −60 dB of its scale at note-off it
  fades at once, and an exponential release ends where it crosses that
  level; then a 1 ms linear fade, then off. The voice ends at the sample its last carrier goes off.
- Once every carrier has begun that fade, each modulator still sounding
  starts the same 1 ms fade from its current level. **[measured: the FM
  renders' last millisecond; fm-b1-c6 nulls to the bit]**
- Levels at the −70 dB floor reach the envelope as 0 (the parameter's
  −inf). **[measured: the sine render's release, −74 dB with the floor
  kept, −90 with it zeroed]**
- Time factors: velocity `2^(−8 v (vel − 70)/127)`, EnvTime and key
  `2^(3 (E − 2 K (key − 70)/127))`, both through the exp2 table.
- Beat and Sync retrigger the attack from the current value every period
  (Sync on the sixteenth grid) unless releasing.

### LFO and pitch envelope

- Rate as a note: `LfoRate − 104 (Low) + key scaling`, Sync's Hz turned
  back to a note; × `2^(8 m)` for the rate route.
- Shapes: 512-point tables (sine `sin(i · 2π/512)`, square, triangle, saw
  up and down falling over 511 steps). The table reads with the
  operators' interpolation; a bilinear one-pole at `max(16 f, 200)` Hz
  designed at 44.1 kHz whatever the rate; S&H steps twice a cycle;
  noise is ×4 white through an octave band-pass at `max(f, 5)` Hz.
- `L = shape · lfo_env`, the envelope's scale `4 (0.5 + s (vel − 0.5))²`
  × the LFO Amount route;
  destination A takes `L · 2 · Amount² · AmountA/100`, added to the
  increment factor `1 + L_A` of each LFO-switched operator.
- Retrigger off starts the shape at the free-running phase.
- The pitch envelope's levels are ratios `2^(level · amount · A/100 /
  12)` through the exp2 table; the operators read the previous sample's
  ratio.

### Voices and output

- Pitch: `((note + detune) + Transpose) + bend · range`, within −127..256.
- Glide: from the last note (in mono legato from the voice's current
  pitch), a step every 32 samples, the first 32 after the note; `n =
  max(Time · rate · 0.001 / 32, 1)` steps of `(to − from)/n`, then the
  target. A new voice's glide in poly mode does not
  null yet (its start pitch). **[open]**
  Pan `(K (key − 60)/64 + Panorama) + R · 2r`, clamped to ±1, then
  `√2 cos θ` and `√2 cos(π/2 − θ)` in double, θ = `q · π/4 + π/4`
  (fused), floored at 10^−5, q the pan with its route; the gain
  `(Volume route × Volume) × pan`.
- A stolen voice's envelopes fade 1 ms; the note that took it starts the
  sample that voice ends (48 samples later at 48 kHz).
- With the filter on, once every carrier has begun its last fade (or the
  voice is stolen) the output gains take their tick's targets and fall to
  0 over 1 ms (at least 32 samples) **[measured: the filtered renders'
  last 48 samples]**. With the filter off the voice adds `x · g` per
  channel.

### Filter and shaper

- Clean: per section `g = tan(π min(fc, 0.48 fs)/fs)`, `k = 2 (1 − q)`,
  `q = 4r/(3r + 1)` for r within 0..0.9, the second 24 dB section at q/2;
  each ramped over the tick. Per sample `h = g/(g (g + k) + 1)`, `e = (x +
  x1) − 2 l`, `b' = b + h e − (g + k) 2h b`, `l' = l + g h e + 2h b`; LP
  l', BP b', HP `(x − k b') − l'`, Notch `l' + HP`, Morph `wL l' + wB b' +
  wH HP`.
- Cutoff, once a tick: `Frequency · 2^(clamp((vel term + (key term + env ·
  amount · 1.08 + LFO) + route)/12, ±31))`, 70 the reference key and
  velocity; env the filter envelope's event output, amount its route's
  value. The LFO's input (`24 L_A`) and the Filter Freq route each run
  through a bilinear one-pole at the tick rate (3 kHz), at the LFO's
  smoothing frequency: 200 Hz, for LFOs from 25 Hz `200 − 185 (f −
  25)/35`, at least 15 Hz. Both settle on their input at the note; the
  route's steps only when its value moves. The filter takes a tick's
  cutoff from the next sample, its coefficients ramped over the tick and
  stepped before each sample's use.
- The shaper: Soft is linear below 0.7079 and above it `sign(x) · (1.5589
  b³ − 0.2274 b⁴ − 4.0289 b² + 4.6832 b − 1.0843)`, b = min(|x|, 2)
  (fused); Hard `0.6797507 atan(10 x)`; Sine `sin(x π
  / 2)` within ±9, ±1 beyond; 4-Bit a triangle of period 4 rounded to
  eighths. Each is sampled at 4096 + 3 points over ±21.849 (4-Bit ±21)
  and read linearly. The input goes 2x through two paths of two
  first-order allpasses (`y = x₁ + c (x − y₁)`, fused), each sample is
  shaped `dry · u + wet · curve(pre · u)`, and two more paths decimate,
  the second taking the last sample's second half; pre `10^(drive/20)`,
  wet `mix · 10^((6 − (drive + 12)/2)/20)`, dry `1 − mix`. The half-band
  pair is a second order-4 set (0.12073212, 0.66320205 | 0.39036217,
  0.8907868), stored as data.
- OSR, MS2, SMP and PRD are circuit models solved per sample in double
  precision. Each takes the tick's cutoff (30 Hz to the smaller of 18.5
  kHz and 0.48 of the rate), resonance and drive gain (`0.5 · 10^(drive/20)`,
  PRD × 0.275 more; OSR's morph ignores drive) and moves them linearly over
  the tick; the output is × 2 (PRD 2/0.275). The resonance maps to
  `q = 4r/(3r + 1) + 4e²`, e = max(r − 1, 0), r at most 2 (PRD: r at most
  1.25, `q = r + 4e²`, for 12 dB at most `4r/(7 − 3r)`), then limited near
  the cutoff's top: `d = min(b, fc/fs) − b`, b = min(10⁴/fs + ¼, ½),
  `q ≤ 1 + d³ (1 − max(q, 1))/b³`. The prewarp is `tan` by the Padé
  `a (1.00111 − 0.075021 a²)/(1 − 0.405097 a²)`, a = π·fc/fs (π as
  3.14159) within ±1.54.
- The parts: an input op-amp (an odd curve of |x| over 0..10, 24 cubic
  segments of the ratio y/x), OTAs with h(z) = z (1 − z²/4 + z|z|/16)
  (z within ±2, the ratio in single precision; PRD's high-pass cells use
  `1 + 0.10447673 z² + 0.04944041 z |z|`, unclamped), buffers and a
  feedback diode as curves of 24 and 32 cubic segments (straight lines
  beyond their range), capacitors as trapezoidal companions, 10 µF / 10 kΩ
  couplings at the input and output. Each sample the network is
  linearised about the last estimates and solved twice; at a voice's
  start each circuit begins from its rest point (eight passes; PRD's
  high-pass in closed form). The coefficient sets for the curves are data.
- MS2: a Sallen-Key low-pass (2.2 nF, input gain 2.69154, feedback 0.91351
  q, the OTA scale 1.02038/κ), its high-pass the same parts rearranged
  (2.37138, 1.00923/κ); 24 dB is two sections in series, the second at
  half the feedback. SMP: the same parts in another Sallen-Key
  arrangement (1 nF, 2.47474 and 0.904249; high-pass 2.41841 and
  0.914414), its output AC-coupled. OSR: a state-variable pair with a
  diode in the damping loop (1 nF, input 2.59076, damping 2(1 − q) −
  0.01, the second 24 dB section at 1 − q/2), outputs band, high and low,
  notch as high + low, morph through `(|4m − 1.5| − 0.5, √(1 − (lp +
  hp)²), 1.5 − |4m − 2.5|)` each within 0..1, ramped per sample. PRD: a
  four-stage ladder behind a differential pair biased at 2.5 V with small
  offsets per stage (−0.00312967, 0.0299215, 0.0217053, −0.0135, input
  pair 0.0210892), the feedback 4.04 q, output from stage 2 (12 dB) or 4
  (24 dB); its high-pass is a ladder of high-pass cells (feedback 4 q ×
  1.03, a Padé tanh on the input). Their renders null against Live's at
  −105..−150 dB.

### Modulation routes

- Every route destination is one of the generic modulation
  destinations: it starts from its base (its parameter where the
  parameter feeds it, else its reset value) and combines its connected
  sources in turn. A sum adds `mul · (v · a + add)` per source (fused);
  a product multiplies by `(1 − |a|) + |a| · v` (`1 − v` for a negative
  amount, fused) and then takes `(add + it) · mul`; the result is clamped
  where both limits are set. A destination that wants a unipolar source
  maps a bipolar one `(v + 1)/2`; one that wants a bipolar source maps a
  unipolar one `(v − 0.5) · 2`. The amount is its percentage / 100.
- The destinations (reset, add, mul, limits, kind; ⊗ a product, U wants
  unipolar, B bipolar, ~ smoothed): operator volumes 1, 0, 1, 0..1 ⊗U~;
  crossfades 0, 0, 1, ±1 B~; Feedback 1, 0, 1, 0..1 ⊗U; Fixed Frequency 0,
  0, 1, ±1 B~; FM Drive 1, 0, 1, 0..1 ⊗U~; Filter Freq 0, 0, 48; Filter Q
  1, 0, 1, 0.3..10 ⊗U~; Res 1, 0, 1, 0..1.25 ⊗U~ on the parameter; Morph
  0, 0, 1 ~ on the parameter; Drive 0, 0, 1, 0..24 ⊗U~ on the parameter;
  Envelope Amount 1, 0, 1, ±100 ⊗U on the parameter; Shaper Drive 0, 0,
  12, ±12 on the parameter; LFO Rate 0, 0, 1 B; LFO Amount and the pitch
  envelope's amount 1, 0, 1, 0..1 ⊗U; Volume 1, 0, 1 ⊗U~; Panorama 0, 0,
  1, ±1 B~; Tone 1, 0, 1 ⊗U on the parameter; Time 0, 0, 100, ±100 on
  EnvTime.
- Sources: velocity `2 (vel − 64)/127` and the key `2 (key − neutral)/127`
  within ±1, bipolar; aftertouch and the mod wheel unipolar, pitch bend
  bipolar, all three resting at 0; the LFO `L` within ±1 each tick, its
  amount `(destination amount × LFO Amount)/100`; the pitch envelope's
  event copy on its levels / 48, its amount `(destination amount ×
  (Amount × its amount route))/100`.
  Segno combines a destination's sources in this order: velocity, key,
  the three controllers, the LFO, the pitch envelope. A source drives a
  destination once: its second route to a destination its first already
  drives does nothing. **[open: no render has two sources, or one source
  twice, on one destination]**
- A smoothed destination takes a value at once at the note and whenever
  a moving source (the LFO, the envelope) drives it; otherwise a change
  glides in four steps, one a tick.
- What takes the values: an operator's level is `(volume route × FM Drive
  for a modulator) × (1 − x_AC)` for A (`x + 1` for C, B/D alike); Fixed
  Frequency multiplies a fixed operator's frequency by `2^(v/0.18897638)`;
  Time adds to EnvTime before its factor; the others as above.

### Changes on a held note

- Pitch bend, the bend range and Transpose retune a sounding note at
  once: every operator that is not fixed or noise takes the new pitch's
  increment and table, as at a note-on.
- Wave tunes its operator again at once (increment, table, gain, Tone or
  feedback filter). On rescales the operator's envelope toward
  level × gain, or toward 0, over what is left of its segment.
- Algorithm resets each operator's input filter (Tone, or feedback where
  the new algorithm feeds an operator back) and which envelopes end the
  voice, and takes the new levels: a level ramps over the tick where a
  moving source drives the operator's volume, its crossfade or (for a
  modulator) FM Drive, and is set at once otherwise.
- Filter Freq with no moving source on it: a change steps the filter's
  one-pole once, then once a tick until it is within 0.01 of the target,
  where it lands on it. When the last moving source stops, the same
  settling runs if it is more than 0.01 away.
- The pitch envelope's copy for destination B does not start when the
  envelope is switched on during a note; switched off, it stops at 0 and
  stops moving its destination.
- A User wave is built on the thread that sets the values and handed to
  the audio thread without a lock; a voice playing it tunes again to the new
  table at its next render.

### Where it stands

Null against Live's renders: 331 of 568 fit renders below −60 dB, 319
below −90 and 309 below −100; the held-out set 22, 18 and 13 of 183
(before User waves were built with the values, 320, 309 and 303; 20, 15
and 10; before that round 307, 281 and 260; 18, 12 and 5). The wave tables, the
dense FM chains, the LFO's destination B and the Saw D, Antialias and
filter-envelope renders null to the bit or below −180 dB; the circuits,
the routes, the shaper and glide to −100..−150 dB where nothing else is in
play. What does not null:

- An operator Volume stored as a round number reaches the voice a unit in
  the last place off: 0.5 as 0.50000006, 0.1 as 0.100000009, 0.25 a unit
  or two low, 0.3 exact. With those levels opvol-05, key-tone-50,
  vel-tone-50, cr-tone, cr-fmdrive, lfob-tone and nointerp-fm-c4 null to
  the bit; the conversion that yields them is **[open]**. The same kind of
  conversion of the filter Frequency is the likeliest source of the OSR
  self-oscillation residual (−68 and −54 dB at 300 Hz and 1 kHz): the OSR
  circuit matches Live's sample by sample on the same input and settings,
  and the render's first samples fit a cutoff about 1.4 × 10^−7 above
  300 Hz.
- tess: the first sample already differs by 5 × 10^−4 relative, ahead of
  the filter (which matches Live's on the same input); opbass: a drift
  from sample 8 that sharpens at sample 40, with the LFO-to-filter path
  ruled out; both **[open]**.
- Everything random per instance (random pan, random phases, S&H, noise,
  Noise White).

## Decisions

| Decision | Proposal | State |
| --- | --- | --- |
| Where Drift renders | A new engine module beside `synth_voice.c`, with its own voice pool, behind the same instrument slots, note rings and MIDI routing (SEG-57 Part 2). An instrument is either a Segno patch or a device. | open |
| Mono or stereo | Instrument buses become stereo now, for every instrument (Segno patches fill both channels with the same signal). Drift's Stereo mode and unison spread render as Live does. | owner, 2026-11-24 |
| Preset reader | A pure Dart package (`packages/ableton_preset`): gunzip (`dart:io`), XML (`package:xml`), device kind plus a typed parameter map, and a list of what it could not read. | proposed |
| What a session stores | The parameter values Segno uses, not the `.adv` file, so a session never depends on the preset staying on the drive. | proposed |
| Where presets come from | The user's own copy: a USB drive or a folder copied to Internal. Nothing from Ableton ships in the image. | proposed |
| UI: where presets appear | A separate Ableton section of the Instruments sound library, by device and then Live's folder names, apart from the 19 Segno patches. Needs a Penpot change (pen section 54). | owner, 2026-11-24 |
| UI: editing | Drift's parameters are editable on the console, starting from the loaded preset; an edited sound is saved with the session. Needs a Drift editor screen in Penpot. | owner, 2026-11-24 |
| Order after Drift | Operator, Wavetable, Analog, Meld, Tension, Collision, Electric; Simpler, Sampler and Impulse need the preset's sample files. | proposed |
| CPU | Measured with `bench_instruments` at 96 kHz / 64 frames against the 667 µs period, as SEG-57 Part 1 did. A Drift voice costs more than a Segno patch voice; the voice limit follows the measurement. | proposed |

## Stereo buses and recording

Today an instrument slot is one mono source in the same index space as the
interface's input channels (`LE_INSTRUMENT_SOURCE_BASE + k`,
`le_instrument_source_sample`), and a take is a clean mono take plus the
heard image: the input chain's output in stereo (`LE_HEARD_PLANES`,
`engine_heard.c`). Effect chains are stereo in and stereo out.

Proposed shape for the plan: an instrument bus is a stereo pair; it feeds
its input chain in stereo, so the heard image records Drift's stereo as
played; the clean take records the mono sum. Re-running effects from the
clean take after an edit (SEG-50's replay) then loses the instrument's own
stereo spread, which the plan states as a known limit unless the owner
wants a stereo clean take for instrument lanes (a larger change to the
layer pool, sessions and mixdown).

## Owner's answers (2026-11-24)

1. Stereo instrument buses now.
2. Ableton presets get their own section of the sound library.
3. Drift's parameters are editable on the console.
