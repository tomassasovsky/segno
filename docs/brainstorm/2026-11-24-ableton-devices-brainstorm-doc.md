# Ableton Live device presets on the pedal — brainstorm

<!-- cspell:words adv adg Lfo Vec Wavetable wavetables ADSR BLEP BLAMP wavefolder crossfading prewarp Modwheel detuned unnormalised Clob Sallen linearised transconductance kModBy kCarriers Celesta transconductances Bandpass Bitgrunge Csound Drivetime Extratone Filther Lofi Lowpass Megatripolis Minnaert Sawstyle Starchestra polyBLEP Metalic Formant formants Barney Asym quintic Wurli MKII Schroeder Fretless Balafon Glockenspiel Perc halvings Inharmonicity travelled Inharmonics atan Freq bilinearly penv mvol retrigger retriggers unsynced Quantizer autocorrelation tfz unmeasured retriggered isolations filt voicecut Unisono pul Geigerzaehler Bellatine Keystrike Numan uncentred dfit Grimer Tesseract Tesseract's auxenv fdrive fltkey keyscale lfofree minatt noteoff penvd rndpan Bassic Bitgrunge's Catchem Filther's Kaneda Werkstuecktraeger Whley Whley's filt nloop avel fleg unmodulated retunes Basscycle rvol mnoise lr spr ccg Clav restruck restrikes restrike prewarping Floot Halfstep Gametal Plucks Neurotimbre sqperc unstepped unnormalized fenv scalings fmdrive oscvol unsmoothed relc colfm rand elwork sidebands rescaling lphp circ nornd Detuned Cardano baselined prewarped wavenumbers preroll Lagrange fitp multimode nulled nulls tanf ulp routings trunc sincos sinf cosf modf ldexpf logf nepers sqrt retune fmaf multiply-adds decimates FIR powf Horner Cytomic diodeshaper buffershaper mt19937 Simper polyBLAMP Gaussians allpasses Portamento vDSP unipolar bipolar urandom automatable macOS meldfit arm64 Calcs Calc Csound's HIIR unfused Padé DSP's glibc libm expf expm sinhf tanhf atanf sincosf cbrt acos sinh cosh tanh subnormals clang Ubuntu denormals NaNs Hyperglass Polyplucks fma twiddle Nyquist opvol lfob nointerp opbass tess allpass -->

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

### The math functions (2026-12-02)

Live runs on macOS, so every exponential, logarithm, power, sine and
arctangent its devices compute comes from macOS's libm, and a device that
runs the same arithmetic must take the same values. The pedal's glibc
returns another last bit on some inputs of every function the devices call,
and 914 of the 4910 verification renders came out different on the pedal.
Compiler rewrites added more differences: Apple clang turns `pow(10, x)`
into exp10, fuses a sine and a cosine of one argument into one sincos call
(whose results can differ from the two separate calls), reduces
`powf(x, 1)`, `powf(x, 2)` and `powf(x, 0.5)` to x, x x and sqrt x, and
folds a call with constant arguments at compile time; Ubuntu clang, which
builds the pedal's engine, keeps some of those calls.

So the devices call Segno's own functions, `core/le_math.c` (an `le_`
prefix): in float `expf`, `exp2f`, `exp10f`, `expm1f`, `logf`, `log2f`,
`log10f`, `sinf`, `cosf`, `sincosf`, `tanf`, `tanhf`, `sinhf`, `atanf`,
`atan2f` and `powf`; in double `exp`, `exp10`, `log`, `log2`, `log10`,
`cbrt`, `sin`, `cos`, `sincos`, `tan`, `atan`, `acos`, `sinh`, `cosh`,
`tanh` and `pow`. Each computes what macOS's libm computes: the same
table-driven reduction, polynomial and rounding steps, every fused multiply-add
written out and the file built without contraction. They were checked
against it on all 2^32 inputs of each one-argument float function (both
halves of `sincosf` included), on `powf` with each exponent the devices
use over all 2^32 bases and on 1.66e9 random pairs, and on 1.0e9 to 1.5e9
arguments of each other function, weighted to the devices' call sites,
with every range, subnormals and the edge cases: identical everywhere, a
NaN result's bits included. Their tables are built from their rules
(2^(j/128), reciprocals of 1 + i/128 and their logarithms, the bits of
1/pi); the few reciprocal tables with no rule behind them are kept as data.
Where Apple clang changed a call, the device writes what it made of it:
`le_exp10`, `le_sincos`, the square, the square root.

The result: every verification render of the seven devices is the same on
the pedal as on the Mac, bit for bit, and the Mac's renders did not move.
On the pedal the functions cost 5 to 27 ns a call: most as fast as
glibc's or faster, `expm1f` 1.5 times its time and `powf`, `pow` and `exp`
1.2 to 1.4 times. The devices' renders take the same CPU time as before:
878 s for all 4910 cases, before and after. On x86 a
NaN argument can come back with another sign or payload, because its fused
multiply-add propagates NaNs by other rules; no device result depends on
it.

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

## Meld: behavior

Written 2026-11-25 for Live 12.2.7's Meld, then measured against 316 Live
renders of single-change patches and 21 factory presets. **[measured]**
marks what the renders settled, **[Segno]** a table rebuilt by Segno's own
rule, **[open]** what is still unsettled. Segno's implementation is
`meld_voice.c`, `meld_osc.c`, `meld_filter.c` and `meld_mix.c`.

### Structure

- A note takes one voice of 1 to 3 unison copies; each copy runs two
  engines, A and B. An engine is an oscillator, its Amp envelope (applied
  before the filter), a filter, and a tone filter, volume and pan; the
  copy sums both engines, then the voice's drive and limiter.
- The device's output is 0.5 x Volume (linear) x the sum of the voices;
  copies sum at 1/sqrt(N). Engine volume is dB, pan constant power (sine
  law, -3 dB a side at centre). **[measured]** (Live over
  Segno 1.0000 in every round; an earlier note here had it 0.0206 dB
  lower, a measurement against a build with the wrong output gain)
- The Mod envelopes, both LFOs and the matrix run once per 16 samples; the
  oscillators, filters and Amp envelopes every sample. Macros and gains
  glide over 5 ms.
- Engine B starts (pitch, phase, envelopes) after Engine B Delay, floored to
  16 samples. A voice ends when every Amp envelope is idle and its output
  has stayed at or below 0.0002 for 10 ms. Measured on
  nloop-55-notes, where one voice plays five notes and its Noise Loop
  generator runs on from note to note, so each note's noise shows how many
  samples the note before ran: the count starts on the Amp envelope's last
  release step, the level is 0.0001 x Volume on the output's |L + R| (0.0002
  before the device's 0.5), and the oscillators stop on
  the sample the 480th quiet sample ends, not at the end of a 16-sample
  tick. Live's notes ran 26878, 26998, 26878, 26878 and 26878 samples (the
  second's tail crosses the level 120 samples late); Segno's now do, and
  every note matches Live's to the sample. **[measured]** Round 12's
  nloop-55-vol05 (Volume 0.5) ends each note on the same samples, so the
  level scales with Volume, and nloop-55-u2 (two copies) ends each note on
  Live's sample too. **[measured]**

### Oscillators

All 25 types are built. Each takes the frequency and two macros; the FM
types, Noisy Shapes, Squelch, Tarp and Extratone run at min(rate, 44.1 kHz),
Chip at min(rate, 10.05 kHz), all read back through a 4-point Hermite.

- Basic Shapes: sine, triangle, saw, pulse crossfaded by Macro 1; Macro 2
  folds the sine (a sine of a sine, its mean taken out) and the triangle,
  adds a second saw half a cycle along, narrows the pulse to 0.05 %.
  polyBLEP/BLAMP edges. **[measured]**
- Dual Basic Shapes: two of the plain shapes, the second up to an octave
  above (2^M2), fading out between rate/8 and rate/4.
- Noisy Shapes: two triangle-saw-square oscillators beating up to +-2 Hz,
  each with a high-passed noise burst in its first tenth, locked together
  below Macro 2 = 0.5, then driven into an anti-aliased sine.
- Square Sync: two squares hard-synced to the note, the first 2 kHz M1^2
  above, the second 2 kHz (M1^2 + M2^2). **[measured]** (the
  second slave's law)
- Square 5th: a pulse with two notches that morph a square at f into one at
  3f, then 3f into 9f; Macro 2 skews the width and notches.
- Sub: two coupled-form ("magic circle") sines, one an octave down and one
  two octaves down, with no table and no phase. At every control tick
  (the note's first sample, then every 16 samples) the frequency is sent
  again and both states are rescaled to x^2 + y^2 = 1. The recursion keeps
  x^2 + y^2 - e x y instead, so each rescale steps the amplitude by up to
  about e/4: lines at |n f/2 - 3000 Hz| on high notes. Macro 1 drives K =
  1 + 64 (M1/3)^2 into a saturator on K (sine + 0.3), sign(v) 0.92167 a
  (2 - a) with a = min(0.625 |v|, 1), flat beyond 1.6, and mixes it in at
  M1 through a 5 Hz bilinear high-pass whose state runs on from note to
  note. Macro 2 adds the lower sine at 2 M2^2.5 (Meld's fast pow) after
  both. The macros ramp over 5 ms in N - 1 steps; the saturator takes the
  value from before each step, so a ramp ends a step short. A note starts
  both sines at (cos, sin) of its phase. The A6 renders (sub-m032, -m064 and
  -m100-n93) now match Live's to the sample, tf 8 to 20 dB to 0.00.
  **[measured]**
- Swarm Sine/Triangle/Saw/Square: 2 x 12 voices at the ratios of 9 voicing
  stacks crossfaded by Macro 2, each drifting in pitch by up to 0.13 M1^2 +
  0.002 over 0.32..0.65 s segments, random phases at each note, x 1/sqrt 12.
  The stacks first followed counts of unison, octave, fifth, fourth and
  third entries **[Segno]**; they are now the values Live's Meld uses
  (below).
- Harmonic FM (and Fold FM's core): an entry's modulator is the oscillator
  of its parity, so when Macro 2 crosses an entry the ratio it keeps runs
  on and the one it brings in takes the phase of the one it drops.
  **[measured]** (tr-rich-n-reich, an LFO moving the ratio across an
  entry: Live runs on without a kink, every 50 ms in phase with Segno
  after the change; per-entry phases from the note start or new entries
  from 0 part from Live at the crossing)
- Harmonic FM: two FM pairs at neighbouring ratios of an 18-entry list,
  crossfaded; the index is M1 cycles, capped so carrier, modulator and
  deviation stay below 0.4 of the rate. The list is Segno's
  (simple fractions, unity, the ratios to 2, the integers to 10) and
  matches Live's renders exactly. **[Segno]** **[measured]**
- Fold FM: the Harmonic FM core at position M1^2 and amount 4 M1, through
  tanh at 1 + 7.7 M2, phase-modulating a parabolic sine that is folded at
  1 + 2 M2. **[measured]** (the parabolic sine) Its modulator
  list is its own: the equal-tempered intervals 2, 3, 5, 7, 11, 12, 15
  and 19 semitones, M1^2 crossing them evenly (position 7 M1^2) with
  neighbours crossfaded. **[measured]** (round 8's fold128-000..127, Macro
  1 at each of its 128 steps, scratchpad `meldfit/meas/fold_law.py`: with
  this law every step's lines sit within 0.05 to 1.1 dB, mean, of Live's,
  and the best crossfade at each step is the law's within 0.05)
- Squelch: an FM bass two octaves down with a self-modulated triangle and a
  triangle 32 times higher as modulators. Simple FM: one sine pair, index
  0.01..4 cycles, ratio 8 M2^2.
- Chip: an 8-bit polyBLEP pulse (50 % .. 12.5 %) trilling at 50 M2^2 Hz to
  f 2^(2 M1), a fifth of each step silent, with a hiss 45 dB down.
- Shepard's Pi: eight parabolic sines an octave apart gliding at (2 M1 -
  1)^3 cycles of 8 octaves a second under a trapezoid window of 2 + 5.5 M2
  octaves.
- Tarp and Extratone: a sine whose pitch and a noise low-pass sweep down
  over a time set by Macro 1 (Tarp, per note) or 100..20 ms restarted at
  f/8 (Extratone), then a biased tanh. Tarp's sweep takes its
  time and curve from the note's own macros, not the last note's.
  **[measured]** (every Tarp render within the strict score)
- Noise Loop: Live's generator. A two-word
  xorshift from a fixed seed fills three ring buffers of a tenth of a
  second with raw noise, backwards, when the oscillator is built, so the
  noise is the same in every voice and every instance. Every sample it
  records one more draw, low-passed at 2.5 kHz, into the writer buffer;
  two refresh taps half a cycle apart, at (119.76 M1^3 + 0.24)/2 Hz, hand
  the writer's buffer to a reader when they wrap, with a new random level;
  each reader plays its buffer backwards through two heads half a loop
  apart, mixed through x(2 - x) windows set by Macro 2, then a high-pass at
  f/2 and a gain of (2 - M2) 1.25 sqrt(rate/44100). A note resets only the
  phases and the filter. Segno keeps the buffers outside the
  oscillator's per-type state (57.6 kB per oscillator at 48 kHz). The note
  frequency it reads follows the same fast 2^x as the generator's own pow:
  with it, the round 11 renders at C0, C1, C2 and C4, nloop-00-notes and
  every Noise Loop fit render pass, and the first note of a phrase matches
  Live to the sample. **[measured]** Every later note matches too once the
  voice ends as Live's does (Structure, above). With it the strict score passes 528 of 618 fit renders (13 of
  21 presets) and 27 of 84 held-out; the four Noise Loop presets are now
  as deterministic as Live's (Elizabethan Gloom tf 4.12 to 2.15, The
  Rhythm 3.97 to 3.44, PolyPlucks 2.43 to 1.90 dB).
- The Filther's DC blocker starts settled on its saturator's bias, so a
  note through it rises from silence (woozy-a: Live's Square 5th through
  the Filther rises over its attack; unsettled, the blocker stepped to
  0.08 at the first sample). **[measured]**
- Filtered Noise: white noise through a low-pass and a high-pass around
  f 2^(4 M1 - 2), 6 octaves wide down to coincident, then resonant, with a
  level that compensates.
- Bitgrunge: the parity of counter bits a..b, a square or a Walsh pattern
  whose counter skips a count at fixed counts, the same on every note and
  in every instance: a table of the 161 skips Live makes in 3 s at Macro 2
  1 (osc-20-1010 at C3 and grunge-notes at C4 give the same counts;
  scratchpad `meldfit/meas/grunge.py`). **[measured]** Past those 12550
  counts the table starts over, and below Macro 2 1 a share 2 M2 - 1 of
  the skips is kept, picked by a golden-ratio sequence. **[Segno]**
  (osc-20-1010 strict tf 4.61 to 2.05 dB) Crackle: Poisson noise bursts,
  20..2000 a second, band-passed around the note, driven and clipped below.
  Rain: eight lanes of Poisson drops into resonant band-passes scattered
  about the note, over pink noise swelling at 0.1 Hz. Bubble: 64 decaying,
  rising sines (Minnaert's pitch for a random radius).
- Chord: 8 saws, two chords of up to 4 tones built by scale degree on the
  note's major scale (13 types: triad, seventh, add9, the sixth, sus4 and
  sus2 families, add10, by Macro 1), at two inversions crossfaded equal
  power by Macro 2, x 0.3; a three-tone chord's fourth voice doubles its
  lowest tone an octave up, at the others' level. **[measured]**
  (the fourth voice, from each line of the triad renders as the saws'
  harmonics sum: at inversion 0 C4, C5 and C6 at -29, -26 and -32 dB as
  in Live, and halfway to inversion 1 E4 cancels, E3's second harmonic
  against the doubled E4, -64 dB in Live; scratchpad
  `meldfit/meas/chord_lines.py`) A note's tones start in phase at the
  note's own frequencies and macros, so a tone both chords share sums at
  full level. **[measured]**
- Use Scale has nothing to quantize to: Segno sends no scale, as Live with
  no clip or Set scale.

### Filters

All 17 types are built; 13 match Live's renders within 0.5 dB rms per
third-octave band, the MS2 pair within 2.6 short of full drive. **[measured]**

- SVF 12 and 24: a trapezoidal state-variable filter, resonance m1 clamped
  to 0.9 through q = 4r/(3r + 1), morphing low, band, high and notch by
  Macro 2; 24 dB adds a second stage at damping 2 - q.
- Lowpass: one section of the MS-20 model Drift's filter II uses
  (`ms2_section.h`), with the second integrator's transconductance
  saturating like the first's; drive -18..+24 dB in, made up by 18 dB
  falling to 0 at 0.7. **[measured]** (1.4 dB rms; full drive 6)
- Highpass: Segno's model of the same parts as a Sallen-Key high-pass: the
  capacitors in series in the signal path, the first transconductance to
  the feedback node, the second to ground, the output fed back through the
  diode curve; the same drive. **[measured]** (0.2..2.6 dB rms;
  full drive 7)
- Bandpass (superseded by the sample-exact version below): the OSR circuit Operator uses at
  its band tap, leaving at 0.55. **[measured]** Its drive runs
  from 5.3 to 19.3 dB in: at Drive 0 Live's renders sit 5.3 dB above a
  0..24 dB law in every band, at full drive a 24 dB range is 5 dB loud.
  **[measured]** Short of the ends its band shape is still 2..4 dB off.
  **[open]**
- DFM: a two-pole Sallen-Key with unequal capacitors and a cubic soft clip
  in its feedback, solved in closed form. Filther: a diode clipper, the SVF
  low-pass, a fixed 6.76 kHz low-pass and a sine saturator.
- SRF: the SVF low-pass at twice the rate with its integrators switched by a
  160 Hz .. 41 kHz clock for the share of each period that gives the cutoff.
  **[measured]** (1.2 dB rms)
- EqPeak and EqNotch: bells of up to 24 dB with Q 0.4..18 and 2..24 and an
  output trim. Phaser: six all-pass stages at one frequency with negative
  feedback to 0.98 solved without delay. Redux: resampling at the
  Frequency in Hz, 8..1 bits, cubic to held by Lofi.
- Vowel: four parallel band-passes of one resonance, 1/k = 5.5 + 16.5 M1,
  at five vowels Macro 2 crosses (0, 0.25, 0.5, 0.75, 1), formants moving
  linearly in hertz between them and 0.4 octave per octave of Frequency
  (640 Hz plays the table as it is). The table (Hz, dB re the first): 800,
  1148 -4.3, 2791 -20.9, 3481 -41.5; 400, 1595 -24.4, 2692 -30.7, 3287
  -38.7; 350, 1695 -20.2, 2691 -31.0, 3686 -38.1; 450, 799 -9.2, 2819 -16.2,
  3487 -30.0; 325 (-0.6), 699 -12.8, 2521 -31.5, 3487 -43.3. **[measured]**
  (round 11's vowel-* renders, a C1 saw's harmonics through the filter,
  fitted within 0.54 to 0.58 dB rms from 60 Hz to 9 kHz; filt-12 strict tf
  7.47 to 0.26 dB, every vowel render passes)
- Comb and Comb Inverted: a feedback delay of c rate/f samples (c = 1, 0.5),
  decaying 60 dB in 0.001 + 15 M1^4 s, with a tilt filter in the loop.
  **[measured]** (the loop length)
- Plate and Membrane: 32 band-pass modes x 0.0125, at the plate's grid
  ratios or the membrane's Bessel-zero ratios (computed), decaying in
  0.45 (0.1 + 19.9 M1^3) s. The membrane's are the lowest 32
  zeros of J_0 to J_8: Live's render rings at J_4's fourth zero (7.325 x)
  and not at J_9's or J_10's first. **[measured]**

### Envelopes and LFOs

- Each segment ramps x from 0 to 1 over its time and follows (e^(kx) - 1) /
  (e^k - 1), k = -7.5 slope. A note restarts the attack from the initial
  level. x runs in double precision: in float its steps drift a tenth of a
  sample over a release, and Live's release over Segno's then rises to 1.006
  at its end, where in double it stays 1.0000 to the last sample
  (nloop-55-notes). **[measured]** A note's Amp attack takes the time the
  matrix sets at its first tick: an attack of 0 the matrix lengthens is
  played, not skipped (round 12's aat-note-n67, -n72 and -n81, Note into
  an attack of 0 at 0.44, match Live's to the sample; aat-note-a01-n72
  from 0.1 s likewise). Engine B's first tick takes B's own attack, before
  the matrix moves it: round 13's aat-note-b-n81 and -b-oct-n81 (4.6e-5 s,
  Note into it at 0.28) are at full level at once in Live and match to
  the sample that way, tf 8.5 dB to 0, while the same route on engine A
  lengthens the attack (aat-note-a*). **[measured]** Loop modes: None, Trigger (ignores note-off), Loop (the tail, then
  again), AD Loop. The Mod envelope holds its loop through note-off unless
  LegacyEnvLoopBehaviour. Link Envelopes gives engine B engine A's.
  **[measured]**
- Linked, engine B's envelopes take engine A's times and sustains as the
  matrix moves them (Vertical Bass: B's release follows A's
  velocity-stretched one). **[measured]**
- The Mod envelope runs once per tick and the matrix reads its value from
  the tick before, 0 at a note's first tick; each segment ends a step
  early. Plate Kick's 48-semitone pitch drop crosses zero where Live's
  does to 0.1 ms, and an AD Loop of 0.1 + 0.2 s repeats every 0.29933 s,
  as Live's does. **[measured]**
- LFO 1: six generators (Basic Shapes, Ramp, Wander, Alternate, Euclid,
  Pulsate) and two of 19 transformers in series; LFO 2: six plain waves.
  Their random draws restart with the phase, the same on every note and in
  every instance: Pulsate's heights and the rolls its chances are compared
  with, per quarter cycle (120 quarters), Wander's targets (30 cycles) and
  S&H's steps (60 cycles) are tables measured from Live's renders, read as
  pitch (round 8: pul-c100/080/050/020, wander-step, sh-8hz with sh-2hz the
  same). **[measured]** A roll is the middle of the bracket its four chances
  leave, a sequence past its measured length starts over, and the Wander
  walk steps by its target's sign. **[Segno]** Free rates in Hz, Tempo divisions as Drift's; Retrigger restarts the
  phase. **[measured]** (rates, phase offset, shapes) The
  Quantizer rounds to steps of 1/(n - 1), symmetric about 0 (at 0.8 it
  plays 0, +-0.5 and +-1). **[measured]**

### Modulation matrix **[measured]**

- 25 targets per engine, 19 sources each. A target takes the sum of amount
  x the bipolar source, and the gain targets (Volume, Amp Sustain, Mod
  Sustain) the product of max(0, 1 + a u - a+). **[measured]**
- Sources: the two engines' Amp and Mod envelopes, LFO 1 before and after
  its transformers, LFO 2; velocity (2v - 1 | v), the note ((n - 60)/12 |
  n/120), pitch bend, per-note bend, pressure, slide, the mod wheel, a
  random value per copy, and Spread (the copy's position x Spread).
  (the note's octaves from C3)
- Scales, each measured on a render: Detune 1 semitone per unit, Pitch Mod
  48, Pitch Quant 48 rounded to whole semitones, the macros 1, Filter Freq
  10 octaves, Tone and Pan 2 (their knobs' ranges), the times and free LFO
  rates through their knobs' position (a time is 40 s x pos^4, a rate
  79.5 Hz x pos^3.036: +0.1 at 2 Hz is 2.4122 times, -0.1 0.2879 times),
  Tempo rates 22 divisions. The times' law is measured on the Amp
  Release: velocity at 0.109 into 0.05 s gives 0.12 and 0.26 s at 90 and
  120 in Live (pos^4 0.119 and 0.265, a cube 0.144 and 0.345), 0.25 into
  1 s at 127 7.2 s (pos^4 7.04, a cube 6.38); the Attack and Decay renders
  at 0.5 s + 0.25 ramp 4 % slower than a cube's, as pos^4 does.
- The engines' output gains (volume, the Volume target, pan) follow the
  matrix through a one-pole of 4.8 ms. **[measured]** (Detuned String
  Machine's LFO 1, gated into Volume: strict tf 2.51 dB with a 16-sample
  ramp, 0.17 with 4.8 ms, 1.0 at 2.7 ms, 0.6 at 6.3 ms)
- The semitone targets track the key a semitone per semitone at an amount
  of 1: Detune reads the note source as it is, Pitch Mod and Pitch Quant a
  quarter of it (the C6 render). Into Filter Freq the note source is the
  engine's own pitch, octave transpose included, tracking the same way.
  Into Tone it is the plain source: 0.5 of it at C1 is Tone -1, Live's
  render to the sample. **[measured]**

### Voices

- Poly 2, 3, 4, 5, 6, 8 or 12 voices, or Mono; the oldest released voice is
  stolen first, fading over 1 ms. Mono legato moves the voice without
  restarting it, and a note-off returns to the newest key still held.
- Stealing counts every voice not free, fading ones too, and never steals
  one already fading: the new note starts when its victim's fade is over,
  and without a victim it is dropped. So in Mono without legato a three-key
  chord plays its second key, or its first when the key before still
  rings in its release; Mono legato restarts a voice still ringing after
  its key was let go in place, without a fade, its envelopes' attacks
  starting from where the envelopes are. **[measured]** (the
  Mod envelope: mono-leg-after-rel's filter sweep starts from the
  released level, Live's to the hertz; the Amp envelope alike **[Segno]**)
  (the held-out round: Fatal Bass plays C4, Acid Kick, Bassic and Happy
  Chords E4)
  Glide: portamento in semitones over Glide Time, Glissando by whole steps,
  from the newest key held.
- Mono plays one voice: a note that steals it takes over its LFOs, so an
  LFO that does not retrigger runs on from the note before. **[measured]**
  (the training phrase: Death Kicks, LFO 2 into Pan, passes with it,
  stereo 5.7 dB without; Chords R Us tf 5.83 to 2.65, its held-out phrase
  9.2 to 2.9)
- An LFO that does not retrigger runs from its voice's first note on, at
  its free rate while the voice is silent: free1- and free2-mono and -poly
  (a 2 Hz LFO into pitch, notes at 0, 1.25 and 2.6 s with silence between)
  start the notes at phases 0, 0.5 and 0.2, Mono and Poly, LFO 1 and LFO 2
  alike; a voice that never played starts at 0, so Poly's fresh voices
  start there. **[measured]** Its phase at a note is the free rate times
  the voice's age: Key Ups (Mod envelope into LFO 2's rate) is tf 2.22 dB
  that way, 5.23 when the modulated rate carries over from the voice's
  earlier notes. **[measured]** (training phrase: Werkstuecktraeger 6.56 to
  2.82, Rich N Reich 6.13 to 2.75, Key Ups 3.95 to 2.22; held-out Dusty
  Chords, Death Kicks, Whley, Rich N Reich each 1 to 2.5 dB down) Its
  draws count one per cycle of that age. **[Segno]**
- Spread positions: copies at symmetric positions in [-1, 1]; a single
  copy takes its note's arrival slot among the voice count.
  ResetToVoiceOffset starts a unison copy's phase at frac(6 x the
  position), unscaled by Spread. **[measured]** (the unison
  renders, Happy Chords' engine B) A single copy's starts at frac(6 x its
  Spread source), the position times Spread. **[measured]**
  (tr-detuned-string-machine, a Poly patch at Spread 0.85, plays every
  note in phase with Live's that way, attack 2.94 to 0.14 dB;
  tr-gametal's first note likewise)
- A note on a silent voice starts the oscillator as Reset does, Reset on
  or off: reset-off's two notes start at the sine render's phase in Live.
  **[measured]** A legato restart of a ringing voice lets the oscillator
  run on, Reset on or off: the held-out The Rhythm's Noise Loop and Plate
  Kick's FM run on through it in Live (tr-gotta-catchem tf 8.20 to 7.24 dB and level
  2.01 to 0.54, tr-comb-bass and tr-bully-bass pass). Tarp, whose phase
  comes with its sweep, restarts as Reset says (the Thunder Kick renders
  pass that way only). **[measured]**
- The drive (two tanh stages after up to 18 dB in) and the limiter (4:1
  above -6 dBFS, 10 ms attack, 100 ms release, at the device's level) run
  per copy. **[measured]** (where the limiter listens) The
  limiter hears a peak envelope (an instant rise, the release's fall), not
  each sample's level: round 13's saw 12 dB up holds its peak at 0.712 in
  Live, which the sample's level lets through at 1.04 (lim-u1, -u2, -u3
  and -u2-vol05, tf 3.30 to 0.54 dB, level 3.27 to -0.05 dB). **[measured]**

### Matching Live's Meld sample by sample (2026-12-02)

From this round Segno's Meld matches Live 12.2.7's Meld part by part, and
is checked by nulling against Live's renders sample by sample: a
deterministic part matches when the residual is -100 dB or less; since
2026-12-08 most deterministic renders null exactly (a residual of 0). Where this section
and the fitted notes above disagree, this section is what Segno's code
does; the fitted values it replaces are gone from the code. The parts
round as Live's do only without floating-point contraction, so Meld's
sources build with `-ffp-contract=off` and write the fused multiply-adds
as `fmaf`.

- **Parameters** reach the voice as knob positions p =
  clamp01(((v - min) / range)^(1/e)) and are read back as min + range p^e
  (one fused multiply-add); the matrix's sum adds to p (Detune unclamped),
  its product scales the sustains and the Volume target. Attack 0..40 s
  and Decay/Release 0.0015..40 s use e = 4 (a 0.5 s decay runs 23999
  steps), Amp Sustain e = 2, Glide Time and Engine B Delay e = 4, device
  Volume 0..10^0.3 at e = 2.5, Filter Frequency a log2 position over 10
  octaves from 20 Hz, LFO 1's rate two power segments meeting at 10 Hz.
  The device Volume and the Filter Freq target keep the last position and
  the value it made, starting from their defaults (-6 dB and 20480 Hz),
  and read the value back only when the position changes: a Volume of 1.0
  plays as 0.99999988, one whose position equals -6 dB's plays -6 dB
  exactly, a filter left at 20480 Hz plays 20480 Hz, and one the matrix
  drives to the top plays 2^(log2 20 + 10) through the polynomial power
  of two, 20480.0977 Hz. The filters take the Hz unclamped.
- **Envelopes**: seven stages (delay, attack, decay, sustain, release, the
  loop's tail, idle); a stage moves x from 0 to 1 in
  max(1, trunc(time x rate)) steps, x = 1 - left x step; the output is
  start + delta c(x) with c(x) = (2^(k x log2 e) - 1) / (2^(k log2 e) - 1)
  in the polynomial 2^x, k = -7.5 slope, straight when |k| <= 0.001. A
  step outputs the curve at x before it moves; the stage after the decay
  by loop mode is (sustain, tail, tail, attack); the release takes its
  first step on entry. Mod envelope at rate / 16.
- **Oscillators**: every type matches: float phases wrapped by one
  subtraction, the polynomial sine, the 5 ms macro ramps (target - left x
  step), the 44.1 kHz cores through a 5-sample Hermite resampler. Each
  type ramps its own macros; Basic Shapes recomputes its shape weights
  only while its shape ramp moves, from the value before the step, so the
  weights keep the ramp's second-to-last value once it ends. Noisy
  Shapes, the Swarms, Chip's hiss, Filtered Noise, Extratone and Tarp's
  noise, Crackle, Rain and Bubble are seeded differently each time Live
  builds the voice, so no render of them repeats, in Live or against
  Segno; Segno's generators and draw orders are the same, seeded from
  Segno's own seed. Bitgrunge reseeds at each note with constants, and
  nulls.
- **Filters**: all 17 match (SVF 12/24, Lowpass and Highpass as one MS-20
  circuit in double precision, Bandpass as a state-variable circuit, DFM,
  Switched Resistor, Filther, EQ Peak, EQ Notch, Phaser, Redux, Vowel, the
  combs, Plate, Membrane; the half-band all-passes from HIIR's elliptic
  design, the Membrane's modes from the zeros of J0..J8). The Lowpass,
  Highpass and Bandpass shapers are cubic-segment tables, the values
  Live's Meld uses (it has no rule for them), in meld_shapers.h: the
  op-amp input stage, the MS-20 buffer and diode, the state-variable
  buffer and diode. Meld no longer shares ms2_section.h or osr_section.h.
- **Output stage** (meld_mix.c): four lanes (A left, B left, A right, B
  right); per engine a one-pole low-pass then a high-pass as a second
  one-pole's remainder, both trapezoidal with 2 tan(w / 2) from the
  rational tangent, corners 2 pi 20 Hz x 2^(10 x); gains (volume x pan) x
  the Volume target with the pan's sine law; every coefficient and gain
  ramps over 5 ms, unfused, and an engine's start snaps its lanes. Then
  the drive (input 18 dB x amount, output -8 dB x amount x 1.31303, wet
  min(amount, 0.25) x 4, two tanh stages built from 2^x, the bias 0.0025
  and its shaped value) and the limiter (threshold 0 dB, ratio 1e-6,
  attack 5 ms, release 0.25 s, a log2 by mantissa and exponent, the gain
  through 2^x).
- **Voices**: the allocator, stealing with its queue and 1 ms fade, the
  end test (|L + R| <= 0.0002 for 10 ms with every Amp envelope idle),
  Mono and legato with the held-key stack, glide (one step per control
  tick, Glissando rounding back toward its origin, the 15 ms chord timer),
  Engine B's queued start, the unison gains powf(N, -0.5), the output
  (sum x 0.5) x Volume.
- **LFOs and the matrix**: LFO 1's six generators and 19 transformers and
  LFO 2's six waves run in float once per control tick; Wander and
  Pulsate reseed with constant words at every retriggered note, LFO 2's
  words once per voice, so their draws repeat on every note and in every
  instance; the free rate through its two power segments, the tempo rates
  from the 22 divisions. Each tick runs the engines' control ticks (Mod
  envelope, LFO 1, LFO 2, the oscillator's frequency), then reads the
  sources, then the matrix (the note's first sample runs it once with the
  envelope and LFO sources at 0); its results reach the targets at the
  start of the next sample through the copy's callback queue. Pitch:
  detune ratio x Pitch ratio x 440 x 2^((note - 69) / 12), Pitch Quant
  rounded half away from zero; Chord takes the note without them and the
  ratio apart.
- **Oscillator restarts**: a new key on a playing voice never calls the
  oscillator's note start: a restart calls its retrigger (Tarp and
  Extratone restart their sweep, Rain its slow sine), a legato start only
  moves the pitch.

- **Setters on a running stage**: a new attack, decay or release time
  re-times the stage in progress over the remaining distance; a new
  sustain moves a running decay or sustain; a setter given the value it
  already holds does nothing; a Tempo LFO that does not retrigger takes
  its phase again at every note, as the note-on reschedules the rate
  callbacks.

The Note source is routed by target: into Pitch and Pitch Quant it takes
a quarter of its amount (48 semitones a unit, so an amount of 1 tracks the
key), into Detune it is the played note, and into every other target it is
the engine's own note, (n - 60) / 12 with clamp01(n / 120) as its unipolar
view. Into Filter Freq its amount spans -0.1..0.1 instead of -1..1, so the
matrix scales the amount by 0.1 and an amount of 1 moves the filter one
octave per octave. With Reset off, a start draws the oscillator's phase
from the oscillator's own xorshift generator, whose state starts at zero
and stays there, so the phase is always 0. The free LFOs' clock runs from
the voice's first note.

Mod wheel and pressure reach every slot's copies (as many as the slot's
last note started), each through a linear smoother stepped once per
control tick: 10 ms (30 ticks at 48 kHz) for the mod wheel, 20 ms for
pressure, target - left x step. A value that arrives before a note's first
sample takes effect at once, and a note starts from the latest values.
Slide has the same 20 ms smoother; Segno sends no per-note slide, so it
stays at 0. No render moves these controllers, so a unit test covers the
smoothing.

Still open: unison copies take their phase offset from the unscaled
position, frac(6 x position), a whole number of cycles at positions 0 and
+-1, where a single copy takes frac(6 x position x Spread). This matches
the renders (reset-offset-u3, chords-r-us, happy-a); the rule that makes
the unison copies' Spread source whole at the start was not found.

The values Live's Meld uses with no rule for them are kept bit for bit:
Fold FM's 8 ratios, Harmonic FM's 18, the Swarms' 9 x 12 stack ratios,
the Chord types, and the Vowel filter's formants (which equal the alto
table of the Csound manual's formant appendix).

Not nulling, and why:

- the random oscillators above (per-instance seeds), and the Random
  modulation source (seeded the same way);
- Use Scale paths: Segno sends no scale, so Use Scale is left as it is;
- Woozy Bass and Werkstuecktraeger on the held-out notes (-116 and -118
  dB), and Don't Laugh, Rich n Reich, House Chords and Chords R Us
  (-121 to -137 dB): one or two float ulps part from Live a few hundred
  samples into a note and grow through the Filther and the FM cores; the
  first differing value was not traced.

### Closing the last gaps (2026-12-08)

Four rules closed most of what was left:

- the device Volume's power of 2.5 and its kept position (the constant
  one-ulp gain difference every render showed from its first sample);
- Basic Shapes' weights after a ramp's end (Bully Bass and Drivetime Sine,
  which parted 240 samples after the Mod envelope stopped moving);
- the Filter Freq target's kept position and unclamped Hz (Gotta
  Catch'em, The Rhythm, Itchy Sub, Polyplucks, Hyperglass Lead, Club
  Kick, Key Ups);
- Note into Filter Freq through a scaled amount, not a scaled source
  (Sugar Bass).

Renders below -60 / -90 / -120 dB, before -> after: fit 588 / 587 / 583
-> 588 / 587 / 587 of 730, held-out 43 / 42 / 25 -> 43 / 42 / 40 of 316;
exact nulls 22 -> 571 fit and 2 -> 34 held-out. No deterministic render
got worse. Apart from Woozy Bass and Werkstuecktraeger, every render
worse than -120 dB plays a random part (the random oscillators, Pulsate,
Wander, or the Random source).

### The fits so far

Two rounds, 282 single-change renders (third-octave bands within 60 dB of
each render's loudest): the output chain, levels, pan, tone, drive,
limiter, tuning, unison, envelopes, both LFOs and every matrix target
within 0.1 dB rms; Basic Shapes, Dual Basic, Square 5th, Sub, Harmonic
FM, Squelch, Simple FM, Tarp at its lower macros, Chip and Filtered Noise
within 0.6, Shepard's Pi, Extratone and Bitgrunge within 2; the random
ones (Swarm, Rain, Crackle, Bubble, Noise Loop) at their own spread. 21
factory presets (octave bands): 13 within 1 dB (Carbon String 0.0,
Vertical Bass 0.1, Acid Kick, Key Ups and Drivetime Sine 0.2, Fatal Bass,
Bully Bass, Woozy Bass and Old School Raver 0.3, Plastic Lead and FM Organ
0.4, Detuned String Machine 0.7, Flab 0.9); Starchestra 2.0, Plate Kick
2.3, Happy Chords 2.7, Megatripolis 3.7, Sawstyle 6.3, Granny State 7.5,
Lively Ringer 10.0 (its Bandpass at 20 kHz and Highpass at 940 Hz keep
more of the fundamentals in Live), Sugar Bass 0.0 once the note's tracking
of Filter Freq was measured, Happy Chords 1.9 once the chords' fourth voice
was.

The strict score (third-octave x 50 ms cells, the first 150 ms in 5 ms
frames, side/mid per band, pitch, level, onset; scored against Segno's own
second seed where a render is random) passes 261 of 339 renders and 10 of
21 presets, from 245 and 8. What moved them: linked envelopes carrying the
matrix (Vertical Bass, Drivetime Sine), Chord's tones starting in phase
(Happy Chords, M2 0.5), the Mod envelope's timing (Acid Kick's attack 1.9
to 0.3 dB, the AD Loop), the Note source into Tone, the free rate curve,
the symmetric Quantizer, Tarp's sweep and the membrane's modes (Plate
Kick's attack 5.7 to 2.1 dB). What is left is mostly random: Live's
Pulsate, Swarm, Rand and S&H draws cannot be matched sample by sample, and
six presets (Detuned String Machine, Flab, Lively Ringer, Megatripolis,
Sawstyle, Starchestra) fail the over-time check against Segno's own second
seed as well. Granny State turns on LFO 1's first Pulsate draw: Live's
burst is far brighter than any of eight Segno seeds give. Open, each with
a Live render requested: Fold FM's ratios, the Chord crossfade's signs,
Spread's pan in Mono (Woozy Bass's side 1.7 dB high), the membrane's
damping, Pulsate's heights.

A fourth round settled the Bandpass's drive ends, showed that Spread's pan
and Square 5th's Macro 2 match on their own (Woozy Bass's extra side comes
from elsewhere), and that a retriggered LFO 1 draws the same values on
every note: Live's Pulsate plays +0.97, -0.49, -0.12, -0.24 at the starts
of each note's cycles, every note alike, and a second instance plays the
same; Detuned String Machine (Pulsate and LFO 2's S&H) renders identically
in three instances. **[measured]** The per-copy Random source and the
Swarm's phases and drift differ from instance to instance in Live too.
The held-out round (84 presets, three phrases each) found the voice
stealing above. With the random sources now read through LE_SEED (a
scratch seed patch), the strict score passes 16 of 21 factory presets.

Rounds 7 and 8 measured values from Live's renders: Pulsate's, Wander's and S&H's sequences and
Fold FM's interval list (above), the times' fourth-power law and the Mod
envelope's legato restart. Pulsate into pitch, LFO 2's S&H and the
retriggered LFOs now play Live's values to the sample in pitch
(pul-c100, sh-8hz), and with the triad's octave doubling, the 4.8 ms
gain smoothing and these, the strict score passes 484 of 559 fit renders
(from 333 with the same rounds) and 13 of 21 presets: every Fold FM step
(128 renders, tf 1.6 to 12.9 dB down to 0.3 at most), the chord crossfades,
the velocity-stretched releases (Vertical Bass's case), the legato
restart, Detuned String Machine (tf 2.51 to 0.17); Happy Chords drops out
on level alone (0.54 dB, every band alike, with tf 1.24 to 0.82). The
held-out round stays at 13 of 84 (Vertical Bass passes, Glitter's stereo
goes 0.85 to 1.25), its tf mean 5.07 to 4.53 dB. Open, with round 9
requested: whether Bitgrunge's glitches repeat on every note (Live's come
at about 1.2 % of the counts, Segno's 0.7 %), the Swarm's lanes resolved
on C6 at three Macro 1 values in three instances (Plastic Lead's Swarm
level varies 5 dB across Segno's seeds against 1.4 in Live), Vertical
Bass's A5 sidebands at +-360, 520 and 720 Hz, Woozy Bass's 1.7 dB of
extra side, and Happy Chords' and Chords R Us's engines alone (both
0.5 to 0.7 dB loud in Segno at every band).

Round 9 answered: Bitgrunge's glitches are the same on every note and in
every instance, at the same counts at C3 and C4 (161 in 3 s at Macro 2 1,
1.28 % of the counts), not yet a table in Segno. The Swarm's lanes spread as
Live's (0.09, 0.8 and 6.2 % of the note at Macro 1 0, 0.34 and 1, levels
moving alike), so its randomness is Live's kind. Woozy Bass's engines pass
alone (A once the Filther starts settled); together its stereo stays 1.7 dB
off. Happy Chords' engines are each 0.55 dB loud alone, both through the
Filther at 20 kHz, which isolated renders do not cover (round 10). Vertical
Bass's A5 lines at +-160 and +-360 Hz about each harmonic come from engine
B's Sub alone: a 40 Hz pattern Segno's Sub lacks. With the Filther and the
mono LFO hand-over the strict score passes 493 of 573 fit renders (13 of 21
presets) and 15 of 84 held-out (tf mean 4.32 dB). Of the held-out failures,
the four presets with Noise Loop (Elizabethan Gloom, Gotta Catchem, The
Rhythm, PolyPlucks) render identically in Live's three instances while
Segno's Noise Loop draws per instance: Live's noise buffers are
deterministic. **[measured]**

Round 10: free LFOs run through silences (above). Live's Noise Loop
plays the same samples on every note and in every instance at Macro 1 0
(no refresh within a note), and the same per instance but not per note
at Macro 1 0.5 (refreshes carry on from note to note): its noise is a
fixed sequence, which would have to be measured sample by sample through
the loop's crossfading heads and high-pass; not done. The Filther at 20
kHz under a loud chord matches at three input levels, so Happy Chords'
0.55 dB is not the Filther. Bitgrunge's skips are a table (above).

Found, not yet fixed: Comb Bass's and Whley's errors sit in the bands
their Vowel filter shapes (Comb Bass 2 to 4 dB low at 1.4 and 2.8 kHz,
2 to 3 dB high at 5.6 kHz), and the Vowel's formants are Segno's own;
Bad Maths Arp is 4 to 5 dB low below 300 Hz, where engine B's Bandpass
sweeps ten octaves with LFO 2. Happy Chords' 0.55 dB stays with one copy
instead of two, without Spread's offsets and in Poly, and amp modulation
before the filter does not remove it. Round 11 asks for Noise Loop read
back (C0 to C4, Macro 1 0 and 0.5), Chord halfway between chord types,
Happy Chords' engine B at velocity 100 and 127 with and without its
Filther, and the Vowel filter at each vowel, three frequencies and two
Macro 1 values. With Live's spread from five instances the held-out
round passes 19 of 84.

Round 11: the Vowel filter is measured (above); Chord switches its type at
each twelfth of Macro 1 as Segno does (the four halfway renders pass); Happy
Chords' engine B is 0.54 dB loud at velocity 100 and 127 alike and 0.59
without its Filther, so neither velocity nor the Filther; its envelopes are
linked to engine A's (sustain 0.546, gain-modulated by both LFO 1s), where
the level parts from Live after the first 0.1 s (Segno 0.4 to 0.7 dB above).
Noise Loop: Live's output at every note is periodic at the note's period
within 0.92 to 0.99 correlation, its level steady for 4 s at Macro 1 0;
least squares under Segno's read-head model (two heads half a loop apart,
triangular weights, linear interpolation, its high-pass) leaves 8.5 % (C4)
to 20 % (C2) of the signal unexplained, so the read-head law is not Segno's
and the buffer is not recovered yet. With the Vowel table the strict score
passes 522 of 618 fit renders (13 of 21 presets) and 24 of 84 held-out (Comb
Bass, Whley, Kaneda Sunrise, Exquisite Wasteland, Stellar Saws join; tf mean
4.05 dB).

The held-out round sorted by kind (2026-11-26): of its 57 failures, 25
render the same in every Live instance (12 of them Mono), the rest are
random (Swarm, Pulsate, Rain, Crackle). Four model details showed across
many presets and were fixed on fit renders: the voice end (Structure:
the Noise Loop notes after the first, and which slot a later Poly note
finds free, Gametal's A5), the legato restart that lets the oscillator
run on (Voices), a single copy's voice offset from its Spread source
(Voices), and Harmonic FM's modulators by parity (Oscillators). With them
the strict score passes 537 of 618 fit renders (14 of 21 presets; nloop-55-notes, osc-17-00, Old
School Raver and six training phrases join, none drops out) and 32 of 84 held-out (from 27; tf mean 4.02 to 3.88 dB)
(Bully Bass, Detuned String Machine, Elizabethan Gloom, Gametal, Key
Ups, The Rhythm, Rich N Reich join; Plate Kick and Whley drop out by
under 0.15 dB of tf; Granny State, failing either way, goes 8.8 to
12.1 with the FM parity). Open, with round 12 requested: Live's Sub at high
notes carries lines on a 40 Hz grid about each harmonic (aliases of a
clip Segno's is smoother than), which Vertical Bass's and Woozy Bass's
A5 show 20 to 28 dB above Segno between the harmonics; the Note source
into an Amp attack of 0 (Neurotimbre: Segno skips the attack the matrix
sets, but playing it leaves the A5 short of Live's harmonics); Tarp's
legato restart (Thunder Kick's chord); Club Kick 2 dB loud; and Poly
Plucks, whose Noise Loop follows Live's at 0.99 correlation while its
level wanders 2.5 dB as an LFO moves Macro 2 across 0.5, where the
refresh levels switch on.

Round 12 answered: the voice end's level scales with Volume and holds in
unison (nloop-55-vol05, nloop-55-u2 end each note on Live's sample once
the envelope runs in double precision); Note into an Amp attack of 0 is
played (aat-note-*, every one to the sample); Harmonic and Fold FM
crossing entries under an LFO pass as they are (hfm-cross, ffm-cross), so
Granny State's trouble is elsewhere; Tarp's Mono legato restart passes
alone (tarp-leg-single, -chord), so Thunder Kick's is elsewhere too.
Neurotimbre's engine A alone now matches (tf 8.2 to 0.07 dB); its engine
B, whose attack of 4.6e-5 s Note lengthens to about 3 s by the law, is
nearly as fast in Live as with no route at all (tf 14.8 dB, 3.5 without
the route), which the attacks of 0 and 0.1 s do not explain: round 13
asks for tiny attacks. The Sub passes at A4 and A5 at every Macro 1 and
fails at A6 only (tf 8 to 20 dB), where Live's has lines at 880k +- 360
and 520 Hz, on a 40 Hz grid, 41 dB down at Macro 1 0.32: the shape of a
table or rate artefact in Live's sine, still to describe. Club
Kick's engines alone are each 1.6 to 1.9 dB loud with the limiter on in
unison; a limiter hearing the copies' sum brings the level within 0.2 to
0.9 dB but leaves tf at 3 and 7 dB, so round 13 isolates the limiter
against copies and Volume. With these the strict score passes 34 of 84
held-out at five seeds (from 33).

Round 13 answered three of these. The Sub now runs two rescaled
recursions; it
matches Live's A6 renders to the sample, and Vertical Bass passes (tf 3.0
to 0.34 dB). Woozy Bass is at 3.3 dB though each of its engines passes
alone. The limiter hears a peak envelope; with it, Club Kick's engine A is
0.3 dB loud instead of 1.6, but both of its engines still fail with the
limiter off (tf 2.9 and 6.9 dB), so the rest of Club Kick is in the
engines. Engine B's first tick takes B's own attack, as Neurotimbre's
engine B showed (tf 14.8 to 3.5 dB). Gotta Catchem's chopped bursts come
from engine B (its Noise Loop through a DFM) and drift late in Segno by
12 to 18 ms a second, resetting at every note. It is one of two factory
presets, with Don't Laugh, whose looping Mod envelope (loop mode 2) has
its times moved by the matrix: engine B's LFO 1 into the Mod decay. Both
fail, and the presets that loop that envelope with fixed times pass
(Drivetime Sine, Stellar Saws). Its engine A's LFO 1 Ramp with the rising
slew transformer is shared only by Balkan Kid and colfm2, which fail too.
Round 14 (11 renders) isolates the looping envelope under a moved decay, by
Velocity and by a slow and a 0.5 Hz LFO, and Gotta Catchem's engines alone.
Fit: 572 of 657 renders (561 of round 12's 644, from 554), 13 of 21 presets;
held-out 34 of 84 at five seeds (tf mean 3.89 dB).

## Analog: behavior

Described 2026-12-02 module by module; `analog_voice.c` follows this
section. Live 12.2.7's renders (the fit rounds segno-analog-fit1 to fit10
and fitp, the held-out rounds val1 to val4) check it: rendered through
`analog_voice.c` by Segno's check (below), a render that does not
depend on a random source nulls against Live's to float precision (-133 dB)
where the part it exercises is right. Tags: **[render]** settled by Live's
renders; **[Segno]** Segno's own choice where Live's behavior is not
reproducible or not wanted.

### Structure and timing

- The engine is a modular patch with 32 voices, whatever the Voices setting.
  Per voice, in this order each block: the modulation matrix, the keyboard,
  unison detune, glide, vibrato, the two LFOs and their router, noise and
  its routing, oscillator 1 and its routing, oscillator 2 and its routing,
  filter 1's mix, filter envelope 1, filter 1, the filter-1-to-2 gain,
  filter 2's mix, filter envelope 2, filter 2, amp envelope 1, amp 1, amp
  envelope 2, amp 2. Amp 1 and amp 2 add into one stereo sum, voice by
  voice.
- The device runs in blocks of `(int)(rate x 0.001 + 0.5)` samples (48 at 48
  kHz) rendered ahead of the host: a call takes what is left of the last
  block first. Note events, the gate, pitch, velocity and every control
  input take effect at a block's first sample; an event that falls inside a
  block already rendered waits for the next one. The event's offset inside
  its block only matters to a delayed unison copy.
- Every module's control values that the patch does not expose come from the
  engine's own patch text, loaded at creation: the oscillators' LFO pitch
  depth and PW depth 1, the filters' LFO depths 1, the amps' LFO level and
  pan depths 1.
- Live sends its 203 parameters (the stored values, with each bipolar amount
  as a magnitude and a sign, Voices as a count and a mono flag, the filter
  type as a family and a slope, the LFO division with its switch) all at
  load and then each that changes, in index order. At load the engine
  rebuilds itself for the host's sample rate and sends them all a second
  time after loading its saved state; this is why a Waveform set finds the
  preset's pulse width and a Once envelope's rise takes the attack time.
  Live's oscillator and noise balance run from filter 2 (0) to filter 1 (1),
  the engine's the other way, so Live sends one minus the stored value.
  **[render]**
- Knobs map to the engine's 0..127 position m (128 v up to 0.5, 126 v + 1
  above, so 0.5 is 64); the curves are evaluated as the engine does: Exp(lo,
  hi) as lo + (hi - lo)(e^(m/127 ln(hi/lo)) - 1)/(hi/lo - 1), Lin with 0.5
  at m 64, Sq and Quad flat at their center over m 64..65.
- A knob takes a new value only when its position changes, which leaves two
  values at load that the curve alone does not give. Before Live's first
  pass every knob holds the value of the engine's own patch and the
  position that value gives, so a preset at that same position keeps the
  patch's value: the vibrato's delay and fade-in stay at 0.2 s at position
  38 (the curve gives 0.19833), the LFO rate at 120 a minute at position 81.
  The rebuild for the host's sample rate then writes every value as text
  with six significant digits and reads it back, the position recomputed
  from the text and truncated; Live's second pass leaves a knob whose
  position equals that one at the text's value. The LFO's pitch amount at
  0.25 (position 32) is 0.253953, not 4 (32/127)^2 = 0.2539525. Segno does
  the same at load for the Exp, ExpZ, Lin and Sq knobs whose modules keep
  their values; the filter's cutoff and resonance, the glide time, the pulse
  width and the oscillators' detune and pitch modulation depth are set from
  the curve each time.
  The vibrato's amount and mod wheel depth run up to 1/6 octave exactly.
  **[render]**
- The engine's 2^x is a cubic on the fraction (ln 2 applied in double), used
  for every pitch, cutoff and level exponent; its sine is a quintic of the
  phase. Both are reproduced, not true functions: C4's period at 48 kHz is
  183.57135 samples.
- Any parameter change marks every voice for a reset of its oscillators,
  routings, filters, filter envelopes and amps, done to an idle voice when a
  round robin over the 32 reaches it (one a block). Segno does the same, and
  at load resets them all at once. **[Segno]** (at load)

### Notes and voices

- A key cleaner (a key struck again sends its own off first; the sustain
  pedal holds released keys), then the allocator: Smart, always. A key takes
  the voice that last played it, else the free voice released longest ago,
  else the oldest. Mono keeps a 16-note stack (high, low or last) and sends
  an off and an on at every change.
- Unison: copy j of a note plays voice i + j (32 / C), detuned by 0, +1, -1,
  +2 times Unison Detune (Exp(0.001, 1) octaves of 127 v, 0 at 0) and
  delayed by j (int)(rate x Exp(0.002, 0.1) s of 127 v). Voices 2 with
  Unison 2 or 4, and Voices 4 with Unison 4, play as mono. The detune
  module's own modulation input starts at 0, not at its 0.005 default.
  **[render]** (unison2, unison4)
- Midi to CV: the gate holds for the block of a note-on; a trigger needs a
  note-on in a block whose previous block had none; velocity reaches the
  envelopes as (v - 64)/63 / 2 + 1/2. Pitch is (note - 60)/12 octaves; the
  keyboard adds octave, semitone, fine tune and stretch about A4, and
  Keyboard Error a random 0 to 0.02 octave a note.
- Glide: a one-pole on the pitch with a = 2 pi / (rate T), T = e^(0.08 m)
  ms, times sqrt of the step in proportional mode (Live's Mode value 0);
  with Legato, a gate low for 100 (150 constant) samples jumps. Vibrato:
  Lin(0.25, 10) Hz, a delay and a fade of ExpZ(0.05, 5) s on its depth, its
  rate off by up to Error, drawn once a note.
- A voice stops being processed once both amp envelopes are idle and an idle
  count (which adds up across its notes) passes 0.1 s; voice 0's LFOs always
  run. The device reports that it can stop when no voice is active.

### Oscillators

- Sine: phase += 1/P, the quintic at 0.7, a sub at half rate. Saw and
  rectangle: band-limited impulses (a sinc under a raised cosine, 26 zero
  crossings, 32 phases, generated by the same rule as the engine's table)
  into a leaky integrator (0.9995 for the saw, 0.999995 for the others); the
  saw looks 13 samples ahead and has no latency, the rectangle's edges sound
  13 samples late. Sync: a master at the keyboard pitch resets a slave
  Exp(1, 20) above it. Noise: uniform.
- The pitch reaches the period at a tick every 41 samples, then ramps over
  40; the pitch envelope (Exp(0.01, 6) octaves, falling over Exp(0.01, 10) s
  in ticks) steps at each tick. Pulse width 3.65 % to 50 % ramped over 100
  ticks; the sync ratio likewise, from its whole knob step at load. A
  Waveform or Sync set restarts the waveform; nothing at a note does.

### Filters, routing, amps

- Each source's level (Exp(0.01, 3)) and balance, recomputed every 101
  samples and ramped over 100, at equal power by the quintic. Filter 1's
  output feeds filter 2's mix by 2 (m/127)^2 over 250 samples.
- The multimode filter: cutoff and Q once per 1 ms sub-block from the key,
  LFO, envelope and matrix terms; 2-pole state-space sections designed with
  tanf (LP4 and HP4 at sqrt Q, BP4 and Notch4 at Q); groups of eight samples
  with the engine's three rounding forms; drive after it; a 50 ms crossfade
  when switched. The formant types are three band-passes on a vowel table.
- The formant table: ten vowels, each with three band frequencies (ratios to
  the reference frequency) and three linear levels; between two vowels the
  ratios and levels are interpolated linearly, and the middle band is
  inverted. The table is data with no rule: Segno keeps its 60 values as
  data, which reproduce Live's formant filter. It is the only such table in
  Segno's Analog.
- The amp: level x (1 + LFO) x e^(key amount x pitch) and the pan law,
  computed every rate/441 + 1 samples and ramped; the envelope per sample.
  Volume 2 u^2 ramped over 250 samples, then a quarter, a soft clip above
  0.7 and times 4.

### Envelopes and LFOs

- The envelope: five segments (attack, decay, the sustain stage falling over
  Sustain Time, release, and the Once rise), each N = (int)(rate t) steps,
  linear or toward a 3 % overshoot; the value before each step is the
  output. Legato off: a retrigger falls to 0 over 1 ms first. The loops,
  Free Run and velocity on levels and attack.
- The LFO: a phase advanced every sample, wrapped at the pulses of its clock
  (240 a cycle free running, the transport's 240 a beat synced); triangle,
  rectangle, sine, sample and hold and smooth random; delay and fade-in; a
  free LFO copies voice 0's phase when its voice wakes. The 24 tempo
  divisions are 64 beats down by halves, dotted, straight and triplet: a
  rule, so Segno builds them.

### What does not reproduce

- The engine's random sources are the C library's `rand()`, seeded from the
  wall clock and shared with all of Live, and heap addresses for the LFOs'
  random waves: noise, the noise waveform, Keyboard and Vibrato Error, a
  free LFO's random phase, sample and hold. Segno uses its own seeded
  generators: the same distributions, other values. Free and synced LFOs run
  from the instance's creation, so their phase depends on Live's history.
  **[Segno]**

### Null against Live's renders

Segno's check renders `analog_voice.c` with: the parameters, then the
sample rate; 512-sample calls with the events at their offsets; calls until
the device can stop before the render, none while it may stop afterwards,
and a call again for a buffer holding a note, which moves the block grid
against the export; silence for the whole call in which the device reports
it can stop, though the device rendered it. Live's renders show that last
one: when a voice's idle count (which adds up across its notes) passes 0.1
s while its release still sounds, the rest of the release is cut at that
buffer's start, at multiples of 1536 samples in the renders with notes 0.2
s apart, where their notes fall; the device's output is the same either
way. That timing belongs to the check, not to the device. **[render]**

Segno against Live's renders, 2026-12-08: every render without a random
source nulls below -100 dB, the 376 of the fit rounds (307 before the load's
values and the dropped call, 316 below -90 dB) and the 8 held out (4
before). All renders: the fit rounds 411 of 547 below -100 dB (334 before),
the held-out round 13 of 202 (6 before). **[render]** The formant renders,
with the stored vowel table: -118 dB against Live (-61 dB with Segno's own
table before), the same last-bit difference as the other filter types. The
model this replaces nulled none (best -38 dB). Left: the renders that hear a
random source, or a free or synced LFO, whose phase runs from the
instance's creation.

## Electric: behavior

Described 2026-12-02 module by module; this replaces the description fitted
from renders in November. `electric_voice.c` follows this section. Live
12.2.7's renders (the fit rounds segno-electric-fit1 to fit4, the held-out
rounds val1, val2, val4) check it. Tags: **[render]** a host-side behavior
Live's renders show; **[Segno]** Segno's own choice.

### Structure and timing

- The engine is a modular patch with 32 voices, whatever the Voices setting.
  A voice, in this order each block: Midi to CV, the keyboard stretch, three
  one-block delays (the trigger, the damper's trigger, the pitch), the two
  force gains' products and their sum, the mallet, the damper, the mallet
  and damper's sum, the fork, the pickup, the strike's fade. Then the
  voices' sum, the master volume, a quarter, the output stage, times 4; one
  channel, copied to both.
- The device runs in blocks of `(long)(0.001 rate + 0.5)` samples (48 at 48
  kHz) rendered ahead of the host: a call takes what is left of the last
  block first. A MIDI event takes effect at the start of the block its time
  falls in, or of the next block when that block has already run. The gates,
  triggers, pitches, velocities and gains are one value a block; the mallet,
  damper, fork and pickup run every sample. Segno runs the same blocks from
  a one-block FIFO; a note given between renders reaches the next block.
  **[Segno]**
- Midi to CV runs for every voice every block; the rest of a voice runs only
  while its activity record is on. The allocator turns the record on when it
  gives the voice a note (its countdown back to 4000 samples). While the
  voice's gate is low, a leaky level of its output, s = 0.95 s + 0.05 x (the
  product rounded, then fused), is checked each sample: the first sample
  with |s| >= 1e-5 restarts the countdown and ends the scan for that block,
  else each sample counts it down, and past 0 the record goes off. Then the
  mallet, damper, fork and pickup reset. A voice's block is added to the sum
  while its record is on, even in the block it goes off.
- The master runs while a master record is on: it is re-armed (3 s, 3 x rate
  samples) at every block in which a voice was or is on, and for 2048
  samples after the engine is built or the volume is set; its own leaky
  level of the volume's output keeps it on, as a voice's does. While it is
  off the output is silence. The device can stop when the master was off at
  a block's start and is off at its end. A Segno cut stops the master once
  every voice has faded. **[Segno]**

### The host

- Live sends the values each by its index in the device's own order: Voices,
  Pitch Bend Range, Volume, Detune, then the mallet, noise, fork, pickup and
  damper controls in the presets' order (Tine < Key at the fork's tine
  balance, Tine Color at the tines' key exponent), then Semitone, Keyboard
  Stretch, Note PB Range. Each goes as stored: the knobs 0..1, Voices 0..30,
  Semitone 0..24, Detune 0..1, the ranges in their units, the model 0 or 1.
  No value is converted on Live's side. **[render]** (every render nulls at
  the random floor with them sent so)
- Live sets the values, then the sample rate. The engine is built at 44.1
  kHz with its own patch (its built-in patch text); at any other rate it
  saves its state as text, rebuilds, loads the text and sends every value
  again. Saved text holds six significant digits. **[render]** (with the
  rate set first nothing nulls)
- Live's host stops calling the device while it reports it can stop and
  calls it again for a buffer that holds an event; Live's renders show the
  instance has run 32 samples before a render starts, and 512-sample calls.
  **[render]** Segno's checks render with both; Segno's engine renders the
  device while it reports voices or a running master. **[Segno]**

### Values and curves

- A knob v becomes the engine's step m = 128 v up to 0.5, 126 v + 1 above
  (0.5 is 64); the engine's 1/127 is 0x3c010204. The curves on a step:
  linear lo + (hi - lo) u, u = m/127 (exactly 0.5 at m 64, and for a
  fractional step at 63.99998 <= m < 64.00001), fused; exponential lo + (hi -
  lo) (e^(m (1/127) ln(hi/lo)) - 1)/(hi/lo - 1), in float, the "from 0" form
  0 where that fraction is 0; square on a fractional step ((m/127)^2, 1/4
  for m in 64..65).
- The engine's 2^x: modf, the fraction's e^(f ln 2) by a cubic (y = f ln 2
  in double; y + 1 + y^2 (1/2 + 0.200063 y), fused), ldexpf.
- Some values sit in curve objects that compare the step they are given with
  the one they hold and change only when it differs: whole steps for Damper
  Balance, Tine < Key (the tines' balance), Noise Pitch, Symmetry, Distance
  and Amp < Key; the fractional step for Keyboard Stretch and Volume. Their
  patch values set the step they start with (the step a value gives back:
  (int)(127 u + 0.4), or its exponential and square inverses, 64 within 1e-5
  of the middle): 0.795276, 0.448819, 1.56299, 0.67389, 0.278472, -0.295276,
  1.00485 and 0.523901, which give steps 101, 57, 77, 97, 45, 51, 102 and 65.
  So a value keeps the patch's own when Live's step is the patch's; and
  after the rebuild it keeps the text's six digits unless the text gives
  back a different step. The other values go straight to their modules and
  are exact.
- Values Live never sends come from the patch: the mallet's force multiplier
  2, the pickup's saturation 0.11 (never read). The tine's base frequency is
  12081.97/rate radians a sample: the patch switches it to that value at the
  text load; otherwise it would be 11671.02 or 10257.35.
- Tuning: (Semitone + Detune) x 1/12 - 1.0416666 (0x3daaaaab, 0xbf855555),
  fused: transpose Semitone - 12 and Detune +-50 cents. Voices: v + 2. Pitch
  Bend Range: octaves as sent. Note PB Range (MPE): v/12, not used by Segno.

### Notes and voices

- A key cleaner: a key struck while down or still sounding first sends a
  note-off flagged "repeated"; with the pedal down a note-off is held (the
  key marked up), and the pedal's release sends the note-offs of the keys up
  but sounding; a note-on with the pedal down is flagged too.
- The allocator: round robin over the Voices count (the patch table sets its
  mode to 0). From a pointer, the next slot neither holding nor keeping a
  note, else the next not holding one, else the pointer's; the pointer moves
  past it. A busy slot is let go first (its voice gets the note-off). A
  "repeated" note-off keeps the slots holding that note sounding as kept
  slots; a plain one lets go every slot with the note. Each slot change
  stamps it.
- Segno's notes come from origins (a MIDI input, a pad). A key belongs to
  the origin that pressed it last; another origin's note-off leaves it
  down. A note-off reaches every slot holding its note, also past a lowered
  voice count. A slot whose voice Segno's voice limit or Cut is fading is not
  free: a note takes such a voice only when no slot is free, before a
  sounding one, and the strike's fade replaces Segno's. Events wait for the
  next block in a queue of 64; a full queue hands its events to the voices
  at once, and they still sound from the next block. A voice takes every
  event it is given in a block. **[Segno]**
- Midi to CV, once a block: a note-on sets the note, the velocity cv =
  vel/63 - 64/63 (fused) and the held flag, and, unless the pedal is down,
  raises the note-on flag. A note-off of the voice's note clears held and
  raises the note-off flag, unless it ends a kept slot. The trigger is 1 in
  a block with a note-on unless the block before had a trigger; the gate is
  trigger or held. Key = (tuning at the note-on + 0) + (note - 60) x 1/12;
  pitch = bend range x bend + ((note - 60)/12 + 0) + tuning, fused. Velocity
  = cv/2 + 1/2 (Live's legacy velocity), fused. The bend is 14-bit, (v -
  8192)/8192 below the middle, /8191 above.
- The keyboard stretch adds 0.75 - 0.75 s (fused) to the pitch, s the
  stretch Lin(0.992, 1.008): its scaling about A4 has no input in this
  patch, so only that offset remains; its random error, 0 to 0.02 drawn at
  each note, has no trigger either and never draws.
- The one-block delays give the last block's trigger, note-on flag and
  stretched pitch.

### Mallet

- Force exponent: kg x stretched pitch + 1e-22 plus vg x velocity + 1e-22
  (each fused), kg = -0.5 + 1.4/127 m (Force < Key), vg = 3.5/127 m (Force <
  Vel). Each gain ramps over 100 blocks to a new value, from the value it
  holds; after the rebuild it starts from the text's value.
- A strike when the delayed trigger first exceeds 0.1 (latched until it
  falls below 0.1): g = (float)(2 pi stiffness (double) x 2^(key k_key -
  log2 rate - velocity k_vel)), the exponent fused in two steps; the first
  two of four one-pole stages at a = sqrt(g)/(g + 1) and pole 1/(g + 1), the
  last two at b = 27g/(27g + 1), pole 1/(27g + 1); the stages set to
  strength x a x 2^(2 x force exponent), then x a, x b, x b. Between strikes
  each stage decays from the one before, the first from 1e-22, every step
  one product and a fused multiply-add. The output is the fourth stage.
- Stiffness = 10 x 2^(0.0753426 m) Hz (Live's 0.5: 283 Hz); k_key and k_vel
  = (e^(0.0216608 m) - 1)/3 in double (0, 1 at 64, 4.886 at 127); strength =
  m/128 + 1/64. log2 rate = (float)(logf(rate) x 1/ln 2).
- Reset: the coefficients from the stiffness alone (g/(g + 1) and 7g over 7g +
  1), the stages 0.

### Damper

- At the delayed note-on flag's rise or the note-off flag's rise (the
  note-off first), at a block's start: g = (float)(2^key x tone (float) x 2
  pi / rate in double); an envelope of two one-pole stages at sqrt(g)/(g +
  1), pole 1/(g + 1), and noise through two at 19g/(19g + 1). The burst a x
  (1 - balance) x amount at a note-on, a x balance x amount at a note-off,
  into the envelope's first stage; 1e-22 at every other sample.
- The noise: one `rand()` a sample while the voice runs, times 19g/(19g + 1)
  x 2^-31, uniform in [0, 1) before its filters. The output is the noise's
  second stage times the envelope's.
- Tone = (float)e^(0.0533 m + ln 16) x 1/4 (4 to 3490 Hz); Amount =
  10^(0.0140625 m - 1.5), 0.032 even at 0, so the noise is never off;
  Balance Lin(0, 1). Reset: the coefficients from the tone alone (g/(g + 1),
  22g), the stages 0.
- The engine resets every part at the rate set: rebuilt, while the stiffness
  and tone are still the text's; at 44.1 kHz, the exact values.

### Fork

- Four resonators in parallel on x[n] - x[n-2] of the mallet plus the damper
  (the damper's + 1e-22 first): y = (x[n] - x[n-2]) B - a1 y1 - a2 y2, the
  first product rounded, the rest fused; the sum taken in order, the first
  resonator's output as is.
- They retune at the delayed trigger's rise (which also clears them), a
  change of the delayed pitch, the gate's rise and its fall. With w the
  frequency (radians a sample) and d the decay (nepers a sample): sn = sin
  w/w, alpha = sn d, a0 = alpha + 1; B = amp x 7342.65 x sn (x key factor) /
  (rate x a0), a1 = -2 cos w/a0, a2 = (1 - alpha)/a0. A resonator whose w
  passes 0.9 pi (tone bar, noise) or 0.95 pi (tines), compared in double, is
  off and keeps its state.
- Tone bar: w = 2^p x 261.6 Hz (from a one-mode string of length 0.191, its
  frequency through the modal design's mass and stiffness); held, d = 2^p ln
  2 x decay/rate; released, d = 2^p 52.80333/(rate x release) and w =
  sqrt(w^2 + d^2). Tine: 12081.97/rate x 2^p, ln 2 x tine decay, released
  38.33797; its partial at 2.8169 times the tine, 0.4852 (0.7 ln 2) x tine
  decay, released 26.83658. The tines' amp is cos and sin of balance x
  1.570795 times the tine volume, and their key factor 2^((k - 1) p) by the
  engine's 2^x. Mallet noise: 367.3 Hz (length 0.136) x 2^N, d = sn x ln 2 x
  noise decay/rate, never released, key factor powf(2^p, k - 1). sincos for
  the tone bar and the noise, sinf and cosf for the tines.
- Values: tone volume 10^(0.0109375 m - 1.1), tine and noise volume
  10^(0.021875 m - 2.5); decays 1024 e^(-(m/2 + 64)/14) (tone bar), e^(-(m/2 +
  32)/14) (tines), e^(-m/28) (noise) halvings a second, in double; key
  exponents m/32 - 1 in double; release 2 x 10^(0.01171875 m - 1); Noise
  Pitch Lin(-4.5, 5.5) octaves.
- Reset: the inputs and resonators' states 0, the gate and the last trigger
  low; the last pitch and the coefficients stay.

### Pickup

- The settings latch at the delayed trigger's first block over 0.01 (which
  also clears the state; the trigger must fall below 0.01 to arm again) and
  when the model changes: gain G = 2^(key x Amp < Key) x Amp Out (x
  rate/4410 for R), Symmetry a, Distance b, Amp In. Before its first strike
  a voice's pickup has gain 0, except after the rebuild with W, whose model
  switch at the text load latches at the first sample.
- R: u = 5000 Amp In x; V a bilinear leaky integrator, V = (u + u1) vb + V
  va (fused), k = 4398.226/rate, vb = (0.95/rate)/(k + 2), va = (2 - k)/(k +
  2); q = (V + a)/b; w = u/14000 x q x (0.0119986 q^2 +
  0.8208554)/(0.1894016 q^2 + 1); output G x (w - w1). W: u = Amp In x; q =
  (u + a)/b; output rate/7200 x G x (u - u1) x q x (0.032329 q^2 +
  1.0590756)/(q^2 (0.3145 q^2 + 1.8034) + 1). Each output also times a fade
  the model change ramps (read before the sample's step).
- Symmetry ExpZ(0.02, 2), Distance Exp(0.1, 1.8), Amp In 10^(0.009375 m -
  1.5), Amp Out 0 at m 0 else 10^(0.01171875 m - 0.3), Amp < Key Lin(-1.5,
  1.5). A model change fades the old model out over rate/100 samples,
  switches (state cleared, settings latched) and fades the new one in; back
  to the model it is leaving, it plays on at full level. Setting any pickup
  value resets the pickups of voices that are off.

### Fade, master and output

- In the block of a trigger (the one before had none) the voice's output
  fades from 1 to 0 across the block: the voice's last note, since the new
  one strikes in the next block. The steps as the engine's vector loop lays
  them, eight at a time (fused starts), the rest one by one.
- Volume Sq(0, 2), ramped over 4000 samples from the value it holds (the
  text's after the rebuild), out = volume x sum + 1e-22, fused. Then a
  quarter, and the output stage: above 0.7 in magnitude (compared in
  double), +-(1 - 0.3/u^3) with u = |x| 10/9 + 2/9, a ceiling of 1; values
  1e-9 or less in magnitude become 0; times 4. Four samples at a time the
  engine computes u as a product and a sum, the rest of a block fused.

### The random stream

- Every random value is the C library's `rand()` (Park-Miller, 16807 modulo
  2^31 - 1, one stream for the whole process), seeded from the clock each
  time an engine is built, followed by 128 draws for a table. Electric's
  only draws are the dampers', one a sample per running voice, in voice
  order. Segno gives each instance its own stream with the same generator
  and construction draws, seeded with 1 when it is set up; a seed that
  would leave the stream at 0 starts it as seed 0 does. **[Segno]**

### Checked against Live

- Segno's check renders the values and notes through `electric_voice.c`:
  the values, then the rate; a 32-sample call; 512-sample calls with the
  events at their offsets; none while it can stop.
- Segno against Live's renders (142 fit, 37 held out; the copies of the
  held-out folders left out): 12 of 142 fit renders null below -60 dB, none
  below -90, median -31.3 dB; held out 2 of 37 below -60, median -30.7. What
  remains is the damper's noise: it runs in every render (its amount is
  0.032 at the knob's 0), and its values come from the shared clock-seeded
  stream Live's Set draws from, so they cannot be reproduced. Before this
  rewrite (the fitted
  model): none below -60 dB, median +0.2 dB (fit) and +3.8 dB (held out) at
  Live's timing, -29.5 dB fit with its 16-sample offset taken out.
- No table without a rule: the two modal frequencies come from their
  string lengths by the modal design's formula; Segno computes them.


## Tension: behavior

Described 2026-12-02; this replaces the description fitted from renders in
November. Segno's implementation is `tension_voice.c`, written from this
description; its generic modules (the keys, keyboard, unison, glide,
vibrato, LFO, envelope, filter, amp) are Analog's, which behave the same in
both devices (see "Analog: behavior"). Tags: **[Segno]** Segno's own choice.

### Structure and timing

- 32 voices whatever the Voices setting, in blocks of `(long)(0.001 rate +
  0.5)` samples rendered ahead of the host, events at the start of the next
  block (the buffer adapter is Analog's). Per block: the transport clock and
  the keys (cleaner, allocator, unison) for all, midi-to-CV for every voice,
  then each active voice: the modulation matrix, keyboard, unison detune,
  pitch handler, glide, vibrato, string, pitch shifter, the two crossfade
  gains, their sum, the filter's LFO, envelope, filter and amp. Then the
  voices' amps summed (`(a0 + 1e-22) + a1 + ... + a31`), the body (and its
  soundboard), a quarter, the stereo out's soft clip above 0.7 and times 4.
- A voice wakes when the allocator gives it a note (a 4000-sample hold) and
  ends once its gate is low and its filter's output, followed as `y = fma(y,
  0.95, x 0.05)`, has stayed under a threshold for 4000 samples: 0.005 with
  the damper on, 1e-4 with the finger, else 1e-5. Its filter envelope then
  resets; the follower is never reset.
- After any parameter change every voice is owed 2048 samples: an idle
  voice, when the round robin over the 32 reaches it (one a block), runs its
  glide, vibrato, string, filter envelope, filter and amp for a block on
  whatever its inputs hold, then its string's and amp's outputs are cleared.
  This settles a never-played voice's amp gain before its first note.
- The engine never reports that it can stop: an output-tail record that no
  follower ever feeds keeps it busy, so it runs every buffer and the body
  runs from load on. Segno reports its voices, any event waiting for the
  next block and a follower on its output instead, so an idle device is
  not rendered until an event or a note wakes it. **[Segno]**
- Segno tracks keys by origin, 128 at most, and refuses a new one past
  that, whose release could not be matched. Events wait for the next block
  in a queue of 256 that keeps room for a release of every key tracked and
  of a held sustain; a note-on or sustain that does not fit is refused.
  Within a block only the last value of an expression kind reaches the
  voices, so past 32 waiting expression moves the earliest one that a later
  move of its kind replaces makes way. **[Segno]**
- The unison copies of a note wake only while its first copy's voice is
  active. A delayed copy whose first copy has ended before the copy's
  strike (a short, quickly damped note at a long Unison Delay) never
  sounds.
- A voice's queue holds 64 events, and a delayed unison copy's holds every
  event of its delay. Live loses none. Segno makes room in a full queue as
  Analog does: the oldest expression value that a later one of its kind
  replaces gives up its place, so a release is never lost. **[Segno]**
- A chord's notes share one origin (the engine's chord), and each holds its
  key until that origin's note-off; a note without the chord flag lets go
  of the keys its origin held. **[Segno]**
- Segno's voice budget fades the oldest note with its unison copies over 3
  blocks: their delayed events go, the allocator frees the note's slot
  (Mono's stack empties), and the keys stay tracked. A note struck on a
  fading voice fades it back in. A note released, or held only by the
  pedal, counts as let go while other keys are down. The voice limit caps
  the notes (each takes its copies' voices) and the copies. Cut renders the
  samples ahead and 3 more blocks, ramped to 0, then stops every voice and
  the body. **[Segno]**

### Parameters and load

- Live sends its 130 link values: each bipolar amount as a magnitude and a
  sign (1 for negative), Voices as a table index and a poly flag (2, 4, 8,
  12 .. 32; mono with the flag off), unison as 0 or its choice + 1 (1, 2 or
  4 copies), octave and transpose offset to 0..6 and 0..24, the bend range
  in octaves, the LFO division as 0 (free) or its step + 1, the filter type
  as family k / 2 and slope k mod 2, the body as 0 (off) or its type + 1,
  Body High Cut on link 117 and Low Cut on 118.
- Knobs become the engine's step m (128 v up to 0.5, 126 v + 1 above); the
  curves are Analog's. The string takes its steps truncated to an integer;
  the soundboard truncates too (its high cut as 127 - m); the other modules
  take m as a fraction. A set with the step already stored changes nothing,
  so a value the engine's own patch put there stays until a different step
  arrives: a key amount at 0 keeps the patch's 0.1, not 0.
- Live sends the values before the sample rate. The engine is built at 44.1
  kHz; for any other rate it saves itself as text (six significant figures),
  rebuilds itself at the new rate, loads the text (each value set as a
  value, its step recomputed) and is sent every value again. A value whose
  step comes back the same keeps its six-figure form: every string value on
  a whole step does (decay at step 64 is 3.24946, not 3.2494593), as do the
  soundboard's and the body level's at a whole step.
- The exciter type, when set, sends its three knobs again from what Live
  last sent; at the very first send that is nothing (step 0), so the
  hammer's mass takes the preset's step even where it equals the patch's.
- The filter's cutoff and Q pass through an adapter with knobs of its own
  (1000 Hz and Q 1 when built; read back from the filter's patch, 295.001 Hz
  and Q 0.361116, at creation): a step its knob already holds leaves the
  adapter's value, which is sent anyway.
- Values Live never sends, as the patch leaves them: every filter envelope
  segment straight, sustain time 1000, no loop or legato; the LFO restarting
  at every note with pulse width 64 and phase 0; the filter with no drive;
  the amp at level 1, centered (gain sin(pi/4) = 0.718635), no envelope or
  LFO, its left output alone heard; the soundboard's diffusion -0.29126,
  stereo width 0.
- Vibrato's amount and wheel depth run to 0x3e2aaaab (1/6 in float), the
  soundboard's mix to pi/2 in float.

### The string

- Two rails of 2048 doubles (A from the bridge to the nut, B back), a write
  index advanced every sample. At the bridge, rail B is read at a fractional
  point by a 5-tap Lagrange read (nodes -1.5 .. 2.5), passes a first-order
  dispersion all-pass, a one-pole damping low-pass `lp = b (y + y1) - a lp1`
  with `b = w/(w + 2)`, `a = (w - 2)/(w + 2)`, `w = 6.2832 f_c 2^(k
  p)/rate`, and is written into A times -g. At the nut, A's L-sample-old
  value goes into B times -g, or through the finger.
- The all-pass coefficient once a block from the inharmonicity, `a = (1 -
  d)/(1 + d)`, `d = max(i/2^key + 1, 1)`. At a strike: the tuning correction
  `c = atan(w0/w)/w0 + 2.5 - 2 atan(a sin w0/(1 + a cos w0))/w0`, the length
  `H = rate/(523.24 2^p) - c/2` (p the higher of the played and key pitch),
  `L = (int)H` (at least 4), the rail-B fraction from the played pitch, the
  exciter, damper and pickup taps, the loss `g = 10^(-0.03/(2 T 2^(key (1 +
  s k))))` ramped over 1 ms (8 ms to the release's, times Decay Ratio R; R =
  0 holds the loss at 1). While held, rail B's read follows the played pitch
  every sample (glide, vibrato, bends down), never shorter than the
  exciter's offset.
- A strike rebuilds the string only when a damper or finger value changed or
  the damper's taps moved; then the rails are filled with the rest state
  (the string bent under the damper's weight, half of `m_d 9.81`, against
  the reflections) and the finger and fret start at their rest compressions.
  Otherwise the string keeps vibrating and the new strike adds to it.
- Output: the pickup (both rails at its tap) or the bridge's wave, a
  first-order high-pass at 62.8/rate (10 Hz), times 2.
- A string longer than the rails (a note below about 11.8 Hz at 48 kHz, an
  octave higher at 96 kHz), or a bend down that reads rail B past them,
  wraps around: MIDI 0 sounds at 27 Hz and MIDI 5 not at all. Segno holds
  the string's length and rail B's read together to 2040 samples, so such
  a note sounds at the longest string the rails hold. **[Segno]**
- Every key and velocity scaling is the engine's cubic 2^x of a float
  exponent; the rails, contacts, damper, finger and filters run in double.

### Exciters, damper, finger

- Live's types map to the engine's 4 bow, 2 hammer, 3 bouncing hammer, 1
  plectrum. At a strike the X, S, V scalings are `2^(s_v a_v vel + s_k a_k
  pitch)`; X scales the mass, protrusion or force, S the stiffness or
  friction, V the speed.
- Contacts (hammer, plectrum, damper) solve `F = K d^2` by Newton's method
  (to 0.01, at most 101 steps) with the string's admittance, the body's mass
  and a felt of damping R in parallel with a fixed 80 N/m spring. The hammer
  starts 0.1 mm behind the string at its speed under gravity away from it;
  the bouncing hammer falls back while held. The plectrum moves at constant
  speed and slips past once its overlap passes its protrusion. The bow's
  junction velocity sticks to the bow speed inside a zone of the force and
  friction, with release ramps (slope 10) beyond.
- The damper (mass, stiffness, speed, damping with their key amounts) rests
  on the string unless gated; gated, it is thrown off at a strike, parks
  beyond 1 m while held and lands 10 um above the string after the release.
- The finger (mass up to 100 under gravity, finger and fret stiffness times
  2^key) is a 2-D Newton solve at a free nut end.

### Pitch above the strike

- A pitch handler holds the string at the pitch of the last trigger; above
  it the rise goes to a pitch shifter, crossfaded linearly over `(int)(rate
  0.1)` samples both ways. The shifter is two taps one period of the held
  pitch apart, rotating by 2^shift a sample, read by 3-point Lagrange
  weights at 64 phases (a rule, `x = 0.5 + j/64`), crossfaded by their
  position. Each side goes through a gain `fma(w, x, 1e-22)`, then their sum
  `(a + 1e-22) + b`.
- The delay wraps once a sample. A rise of more than the held pitch's
  period a sample (the top keys at Octave +3 bent far up) leaves it below
  zero, and it falls until the output sits at the soft clip. Segno wraps it
  into the period, and holds the period to 4092 samples so the second tap
  stays inside the 8192-sample history. **[Segno]**

### Filter, envelope, LFO, amp

- Analog's multimode filter on the mix, its key input the keyboard pitch
  after unison detune (no glide or vibrato), its LFO inputs the raw LFO,
  Live driving the filter's own LFO depths. The formant types use Analog's
  vowel table (three ratio and three level arrays of 10 floats, data with no
  rule, kept as data, which reproduces Live's device).
- Analog's envelope (segments straight), LFO (one per voice, from the
  transport's clock), amp. The LFO's sample-and-hold and smooth random waves
  draw on a generator seeded by the module's memory address.
- The transport's clock counts samples from the engine's build at the
  host's tempo; the transport's position and its play state do not move it.
  The idle voices' round robin counts blocks from the build too. So a
  synced LFO's phase and the vibrato phase of a voice not yet played depend
  only on how long the engine has run.

### Body and soundboard

- The body: the voices' sum times its level (Sq(0, 2), ramped over 4000
  samples), through the soundboard when on.
- The soundboard: four lines, each a Schroeder all-pass (coefficient
  `sqrt(F)` times the diffusion) inside a delay, a one-pole low cut and an
  absorbing low-pass with DC gain `10^(-3 L/(rate T))`, its pole from the
  high-cut ratio; their sum mixed with the dry input at `cos(theta)` and
  `0.35 sin(theta)`. Lengths: a per-type table of base lengths at 44.1 kHz
  (data with no rule, kept as data, which reproduces Live's soundboard),
  times the size factor 0.3, 0.7, 1, 1.3 or 2 and rate/44100, then the
  largest prime at or below.

### Randomness

- The C library's `rand()`, seeded from the clock at every build of the
  engine (then 128 draws for a table nothing reads), shared with all of
  Live: one draw a trigger for Keyboard Error, one a note for Vibrato Error,
  in voice order. Segno keeps one such stream per device, run the same way
  but seeded with 1 when the device is set up, so every instance draws the
  same values. A seed that is a multiple of 2^31 - 1 draws 0 once and then
  starts over from a zero seed's state, as `rand()` does. **[Segno]**

### Checked against Live

- Segno's check renders the values and notes through `tension_voice.c`:
  the values, then the rate (the engine rebuilds itself), ten calls of 512
  samples before the render, 512-sample calls after it. Live's renders fix the ten calls: the idle round robin
  and the transport's clock count from the build, the vibrato renders that
  start a note at 0.25 s or play a voice that was idle show the round robin
  had run 5120 samples, and the synced-LFO renders null at 5120 and at no
  other count on the same 1 ms grid (5168 and 5216 break them). The grid
  alone cannot tell 5120 from a 32-sample call and nine of 512, which the
  check used before: both leave 32 samples of a block.
- Segno against Live's renders (436 fit, 201 held out; the copies of the
  held-out folders left out): 376 of 436 fit renders null below -90 dB (373
  of the 377 with no random source), held out 100 of 201 (96 of 100). With
  the earlier 32 + 9 x 512 the counts were 369 (366) and 96 (92); no render
  that nulled then fails now. The model this replaces: 61 fit renders below
  -90 dB, none held out.
- What stays apart is Live's random draws (Keyboard and Vibrato Error, the
  LFO's random waves), and eight renders with no random source:
  - The mono chord `sbb9-relc4-tri`: in the 39 other renders whose sound
    depends on the order of simultaneous releases, the releases fit lowest
    key first. This one nulls only with key 60 released last;
    it is the only render whose chord holds a key that sounded earlier in
    the same clip. One render cannot tell whether that is the rule; renders
    that vary which chord key sounded before would.
  - Electric Basic Bass (`ebb8-c4-e4`, `ebb8-tri`, `v-electric-basic-bass`,
    -78 to -80 dB): the notes above C4 on voices not yet played sound as if
    the tuning correction computed at the strike were 8e-6 (relative)
    smaller; C3 and C4 null.
  - Moving Space Alarm (`p-moving-space-alarm-at69` and the three
    `v-moving-space-alarm` renders): a bowed string, which grows any
    difference; the note above C4 differs by 2e-5 from the strike on, and
    the chord render matches until its vibrato starts. Both presets glide
    legato; neither is settled.


## Collision: behavior

Described 2026-12-02; this replaces the description fitted from renders in
November. Segno's implementation is `collision_voice.c`, written from this
description. Tags: **[measured]** a host-side behavior Live's renders show;
**[Segno]** Segno's own choice.

### Engine structure and timing

- The device runs its engine through a buffer adapter in blocks of
  `(long)(0.001 sr + 0.5)` samples, 48 at 48 kHz, and hands out its samples
  with no latency; a MIDI event applies at the start of the block its time
  falls in, or of the next block when that block has already run. Segno runs
  the same blocks from a one-block FIFO; a note given between renders
  reaches the next block. **[Segno]**
- A block runs the MIDI modules, then each of 16 voices in turn, each part
  over the whole block: Midi to CV, (voice 0's LFOs always), the LFOs, the
  matrix, the mallet, the noise source, both pitch modules, resonator 1, its
  mono sum, the structure selector, resonator 2's input gain, resonator 2,
  both amps, the mixer; then the voices' sum, the master volume and x4. A
  voice whose activity record is off is skipped, but its mixer's last block
  stays in the sum.
- Midi to CV gives one value a block: gate = trigger or key held; trigger =
  a note on arrived and the last block had none; key = (note - 60) x 1/12
  (the float one step above it) + bend range x bend; velocity = vel/63 -
  64/63, fused.
- Live's host stops calling the device while it reports it can stop: no
  events waiting and no voice active at the start or end of the last block.
  Segno's check renders with it; Live's renders also show the instance has
  run 32 samples before a render starts and Live's host blocks are 512
  samples. **[measured]** (every note's onset in va8-rr lands on Live's
  sample with those three)
- A block at whose end the device reports it can stop is dropped: Live
  hands out silence for it, so the tail its last voice rang into that block
  and the voices' stale mixer blocks after it are never heard. Segno does
  the same per call: a render that ends with the voices stopped is silent.
  **[measured]** (pipe-open1, tube-48, type-6 and the vibes repeats: Live's
  render is exactly 0 from the start of that block)

### Parameters

- Live sends each value in its stored unit. The device clamps it to its
  range and turns it into a step m: a 0..1 knob as 128 v (v <= 0.5) or 126 v +
  1, a ranged one as 127 (v - lo)/(hi - lo); special values: Fine Tune 1.27
  f + 63.5 (64 at 0), the bipolar knobs 63.5 v + 63.5 below 0 and 63 v + 64
  above, Radius inverted, Hit and listening positions 31.5 v + 64, the LFO
  phase by 0.3527778 or 0.35 v + 1, Filter Q by 127 below 0.5; the matrix
  cells take the value as is.
- The mallet's and the resonators' parameters take the step truncated to an
  integer; the other modules take it as a fraction. The curves: linear lo +
  (hi - lo) u, exponential lo + (hi - lo)(e^(m (L/127)) - 1)/(R - 1) with R
  = hi/lo, L = ln R, square and cube on u, u = m/127 (1/2, 1/4, 1/8 exactly
  at step 64).
- Values Live never sends are set by the engine itself, then pass through
  its state saved as text with six figures and reloaded when the host sets
  the sample rate: the resonators' output scale 1.01098, the mallet's volume
  and noise route factors 0.968504, its stiffness factor 0.980315, the
  inharmonics route factor 0.2, the others 1.
- Live's host side converts two kinds of value before sending: a chooser's
  amount goes out times 1/8 when its target is Res 1 or Res 2 Pitch, and Off
  Decay goes out as 1 - the knob. **[measured]** (decay-1: with the knob
  sent as stored the note rings on after the release, where Live's render
  falls to 50 ms; with 1 - v it nulls)
- The voice count is 2p (p = 0 gives 1); Retrigger picks the allocator's
  Smart mode, off gives Round Robin.

### Exciters

- The mallet fires on the trigger, latched until it falls below 0.1: one
  impulse of height strength x 2^(0.968504 x route) through a critically
  damped low-pass at f = clamp(stiffness x 2^(0.980315 x route), 10, 20000)
  Hz, its numerator scaled by sr/400 (1 - cos)/(10 theta (1 + sin)) so the
  pulse's peak holds whatever the stiffness; between strikes its input is
  1e-22. Its noise, one `rand()` a sample scaled to [-1, 1), goes through a
  high-pass at the Noise Color with Q 1/2 (set when the voice wakes; a Q 0.7
  version runs only after the colour changes while a voice sounds) and
  multiplies the pulse by (1 - w) + w noise, w = (atan(noise amount +
  0.968504 route)/pi + 1/2)^3.
- The noise source adds white noise (one `rand()` a sample, scaled by 2^-30,
  minus 1) through a direct-form biquad (low, high or band-pass, RBJ, the
  frequency clamped to 0.0003..0.45 of the rate; LP + HP runs a low-pass at
  f 2^(w/2) then a high-pass at f / 2^(w/2), both Q 0.707, clamped to
  50..18000 Hz), times a linear ADSR and the volume (smoothed over 10 ms)
  and 2^(route). Every sr/100 + 1 samples the cutoff takes the frequency
  route and 2^(Freq < Env x envelope), and the update clears the filter's
  states. The ADSR's segments last whole samples, trunc(sr x time); the
  gate's fall starts the release from the current level; with the source off
  the mallet passes through and no noise is drawn.

### Resonators

- The modal types' tables: string k + 1; beam (beta_k / beta_1)^2 with the
  roots of cos b cosh b = 1 to three decimals for the first three, then (k +
  1.5) pi; marimba the same with its own first five wavenumbers, then sqrt 2
  (k + 1.5) pi; membrane sqrt(m^2 + (a n)^2) / sqrt(1 + a^2) and plate (m^2 +
  (a n)^2)/(1 + a^2) over a grid of m and n, sorted by an exchange sort and
  cut to N. The mode shapes are sampled as sin(j (k + 1) pi/(N + 1)) on N +
  2 points, or sin(i m pi/(G - 1)) sin(j n pi/(G - 1)) on G x G points (G =
  floor(sqrt N) + 3), and read linearly or bilinearly. The marimba's first
  five wavenumbers are a table with no rule found (see "Left").
- Per sample: pitch p = clamp(pitch in, -5, 5.583333) octaves. A strike (the
  trigger rising, or the gate rising) at a pitch more than 0.00083 octave
  from the tuned one clears the modes' states. The coefficients are
  recomputed when the gate changes, and at a strike or every 200 samples
  when the pitch moved or a parameter changed: mode k at omega = 2^p x
  (1643.807 r_k) x 2^(chi log2 r_k), chi = clamp((inharmonics + 0.2
  route)^3, -1, 1); modes from omega >= 2.617994 sr on are dropped (and the
  bleed off). A mode already ringing keeps its amplitude (its states
  rescaled by the old omega over the new). alpha = 8/T 2^e, e = (5 - log2 r)
  M - decay route for M >= 0, -M log2 r - decay route below, M the material
  plus its route, held to +-1; after the release alpha T / T_off, T_off =
  0.05 + c (T - 0.05). g = (pi/(pi - theta)) sin theta alpha / omega; gain =
  g amp B / (2 alpha (1 + g)), B = 2^(pitch + (log2 r - 2) brightness); a1 =
  -2 cos theta/(1 + g), a2 = (1 - g)/(1 + g).
- The hit point at each strike: the knob plus the route, held to
  0.5..0.72323, plus a normal draw (two `rand()` calls at every strike,
  through log, cos and sqrt) times 0.2 e^2, cut to the distance to the edge
  it heads for, reflected back, held within 0.02..0.98. On the membrane and
  the plate the strike's second coordinate is fixed at 0.44375 (its route is
  multiplied by 0), held to 0.05..0.95. The listening points ramp to their
  knobs in 20-sample steps (and jump to them when the table is rebuilt).
- Each mode filters x e_k + 1e-22 and is heard as (v - v2) gain_k through
  the listening weights; the modes are summed two at a time, the even ones
  and the odd ones apart, then added, as the vector loop does. The bleed,
  when every mode fits below the limit, is a resonance at the top mode with
  32 times its damping and a (1 + cos theta)/2 numerator, times the Bleed
  amount. Both outputs x 3000.
- Pipe and tube: two 2048-sample lines read through 5-tap Lagrange windows
  at delay sr/(2^p K) - 0.75 (K = 523.24 for the pipe, 1046.48 for the tube;
  floored, held to 2..2046); the input through a 30 Hz one-pole high-pass,
  against -0.999 x the returning wave; the far end a first-order reflection
  from the radius (knob / 2^route) and the opening (pipe only), recomputed
  every 10 samples and at each block's first sample; the loss e^(-4/(261.62
  T 2^decay route 2^p)) per round trip; the tube negates the reflection.
  Within the strike's first block the reflection still takes the opening as
  the block found it (open), as the flag it reads is saved only at the
  block's end.
- The amps: volume and balance-law pan ramped over 2 ms, a new target taken
  once both ramps have arrived; the mixer ramps 2^(Volume route) across the
  block; resonator 2's input ramps 2^(route) across the block eight samples
  at a time.

### LFOs and matrix

- Each LFO steps every sample but the matrix reads only each block's first
  sample. The free rate is Exp(0.01, 10)/sr a sample, the synced one
  tempo/(length x 240 sr) from Live's menu of lengths; the rate route's 2^x,
  the 10 Hz cap, x2 for sample and hold, a step cap of 1/2. The shapes: a
  quintic sine, square, triangle, ramps, sample and hold, random ramp; the
  random values from `rand()`, two drawn for each LFO as the engine is built
  (voice by voice), one at each retrigger and each wrap. The depth's
  smoother starts at 1/127 and moves over 1 ms. With Retrigger off a waking
  voice takes voice 0's phase.
- The matrix sums source x cell, fused, sources in order (key, velocity,
  bend, wheel, pressure, slide, LFO 1, LFO 2), once a block; the LFOs' own
  rate and depth routes come from the last block.

### Voices and level

- The allocator: Smart returns a key to the voice that last played it, else
  takes the voice released longest, else the oldest note; Round Robin takes
  the next free voice in turn. A taken voice gets its note off and the new
  note in the same block; the MIDI cleaner lets a repeated key go first and
  holds note offs under the pedal.
- A voice wakes on a note: its countdown restarts at 0.4 s of samples and
  the mallet, noise source, pitch envelopes and amps reset (snapping their
  ramps). It ends once a leaky average (0.05 x + 0.95 s) of its resonators'
  four outputs, scanned in turn, has stayed below 1e-5 for the countdown.
- The random stream: the C library's minimal-standard generator, seeded from
  the clock as the engine is built; 128 draws fill a table, then the LFOs'
  64; afterwards every mallet sample, noise sample, strike and LFO draw
  takes the next value in the order the block runs. Segno gives each
  instance a stream of its own with the same generator and construction
  draws, seeded with 1 when it is set up, so its noise repeats from render
  to render. **[Segno]**
- The output: the voices' sum times the master volume (Square(0, 2), read as
  the parameter's value, not its smoother), times 4.
- Live's device then zeroes denormals, infinities and NaNs in that output
  and runs it through a peak limiter with a ceiling of 0 dB, its two
  channels linked: the signal is delayed by a look-ahead of 64 samples up
  to 80 kHz (128 up to 160 kHz, 256 above), and the gain falls at once to 1
  over the loudest sample of the last 64; otherwise it recovers as g = r g +
  (1 - r), fused, with r = e^(-1/(0.005 sr)) below a gain of 0.85, e^(-1/(0.25
  sr)) above 0.92 and a blend between (weight (g - 0.85) x 14.285716, held to
  0..1). Two moving averages of 33 samples (each value 1/33 of the gain,
  summed in double) smooth the gain, and the delayed sample times it is held
  to +-1. From reset the gain is 1 and both averages hold 1. Live hides the
  look-ahead by delay compensation; Segno's output runs 64 samples late (1.3
  ms at 48 kHz), and Segno's check moves it back. **[measured]** (lim-*:
  the loud renders peak at exactly 1, and with this stage they null as far as
  their random draws allow; with a fixed 300 ms release or another look-ahead
  they miss by 6 to 35 dB)
- After the block that is dropped, the limiter keeps running on silence
  until a call starts with 512 samples of it behind (one host block at
  Live's 512), then holds its state until the voices run again. Segno's
  device reports itself active until then, and rests silent after.

### Left

- The marimba's first five wavenumbers are a 5-entry table with no rule
  found (one is the beam's first root); Segno rebuilds them from the bar's
  partial ratios measured earlier (1 : 3.96 : 10.67 : 19.17 : 27.0) at four
  figures, which gives the same values.
- Live's own renders cannot null where a random value is heard (the
  shared, clock-seeded stream); most factory presets are such. The mallet
  mixes its noise into every strike even at Noise Amount 0 (a weight of 1/8),
  so no render with the mallet on is free of random draws: the four whose
  draws matter least (tube-48, type-6, pipe-open1, th9-c5-tube) differ from
  one stream seed to another by -91 to -102 dB, and against Live they reach
  -87 to -93 dB. What is left above that is a strike a few 1e-5 louder or
  softer than Live's (tube-48: +3e-5); its cause is not known.
- The noise source's level: Live's renders of one preset spread far more
  than Segno's seeds do (noise-lp's six renders over 9 dB, noise-hp's three
  over 2.8 dB; Segno's seeds within 1.2 dB), and most are louder than
  Segno's: noise-bp by 6 to 7.4 dB in all three, noise-hp by 3 to 6,
  noise-lp by 0.5 to 9.5; in noise-sus Live is 2 dB softer. The renders where the
  mallet's noise is the only random source keep their level within the
  seeds' spread. Every instance of a Live Set draws from the one shared
  stream, so the draws an instance gets depend on the other tracks; that is
  the likeliest cause, not yet shown.

### Checked against Live

- Segno's check renders the values and notes through `collision_voice.c`:
  512-sample blocks, a 32-sample preroll, no calls while the device can
  stop, the dropped block, the limiter, and the two host-side conversions
  above.
- Segno against Live's renders (454 fit, 157 held out; the copies of the
  held-out folders left out): 143 of 454 fit renders null below -60 dB (3
  below -90), median -18.8 dB; held out 2 of 157 below -60, median -2.6 dB.
  Before the limiter and the dropped block: 122 of 454 (3 below -90),
  median -14.9 dB; held out 2 of 157, median -2.6 dB. No render got worse.
  Of the 55 renders whose peak in Live is exactly 1, the 46 that Segno took
  above full scale (up to 17.6) now peak at exactly 1; the other 9 stay
  below 1 in Segno, where Live's random draws took the strike higher.
  Before the December rewrite (the fitted model): 4 of 454 below
  -60, none below -90, median -8.0 dB; held out none below -60, median +2.5
  dB. The floor Live's draws leave (two stream seeds against each other):
  152 of 454 fit renders below -60 dB (4 below -90), median -22.8 dB; held
  out 2 of 157, median -2.5 dB. What remains is Live's random draws: every
  random value comes from the process's one `rand()` stream, seeded from the
  clock and shared by every instance in the Live Set, so a render where
  noise, a random hit or a random LFO is heard cannot be reproduced.
- With the decay routes at their tops and the decays at their longest, the
  modal resonators never decay (some grow).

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
