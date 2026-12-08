# Ableton Live device presets on the pedal — brainstorm

<!-- cspell:words unmodulated powf Gaussians Horner ulp Cytomic diodeshaper buffershaper fmaf mt19937 Simper polyBLEP polyBLAMP adv adg Lfo Vec Wavetable wavetables ADSR BLEP BLAMP wavefolder crossfading prewarp Modwheel detuned unnormalised Clob Sallen linearised transconductance retriggered isolations Bellatine Keystrike Numan uncentred dfit Grimer Floot Halfstep restruck Cardano baselined prewarped urandom automatable -->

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
