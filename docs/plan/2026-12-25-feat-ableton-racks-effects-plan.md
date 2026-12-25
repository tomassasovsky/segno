# Ableton racks and audio effects on the pedal — plan

<!-- cspell:words adg Redux Roar Spectral Erosion Multiband Arpeggiator Simplers -->

**Issue:** SEG-109. Follows `docs/plan/2026-11-25-feat-ableton-drift-plan.md`,
whose boundaries stand: no Ableton code, presets or samples in the repo,
Segno's own implementation, and Live's renders check a device without
anything being fitted to them.

## What Live's racks hold

Counted in the library Live 12.2 ships (737 instrument racks, 141 drum
racks, 146 audio effect racks):

- Every instrument rack holds audio effects, so racks need the effects.
- 682 of the 737 hold one instrument and then effects in series. 55 hold two
  or more instruments, side by side.
- Reverb is in 457 of them, Delay in 320, Saturator in 141, Limiter in 137,
  Chorus-Ensemble in 122, EQ Eight in 105.
- With Reverb, Delay and Saturator, 247 have every device they name. With
  Chorus-Ensemble, Phaser-Flanger, Channel EQ and Limiter, 372.
- About 100 use a Max for Live device. Those stay unsupported.
- A drum rack has 16 pads, each with its own instrument (Simpler or Drum
  Sampler) and usually effects, and shared return effects.
- A stored value already follows its macro, so a rack plays from its
  devices' values. Macros are needed only as live controls.

## Parts

Each part is one pull request, `Refs SEG-109`.

- **R1. Read racks.** The preset reader gives a rack's chains, zones, mixers,
  returns and devices, racks inside racks included.
- **R2. Effects on an instrument slot (engine).** A slot gains an ordered
  strip of effects after its instrument, on its stereo bus, with a chain
  gain and pan. Effects are a table like the instruments' own, and an effect
  takes memory only while a slot holds it. Tails ring out after the last
  note. First effect: Saturator.
- **R3. Delay, then Reverb.** Each is a part of its own, checked against
  Live.
- **R4. Racks with one instrument play (app).** The sound dialog lists them,
  sessions keep them, and a rack naming a device Segno does not have is
  marked as one that does not play, as other presets are. Samples of a rack's
  Simpler and Sampler are copied in as today.
- **R5. The other effects, by how many racks each unlocks:**
  Chorus-Ensemble, Phaser-Flanger, Channel EQ, Limiter, Hybrid Reverb, EQ
  Eight, Echo, Compressor, Utility, Auto Filter, Redux, Drum Buss, Shifter,
  Multiband Dynamics, Glue Compressor, Roar, Pedal, Auto Pan, Overdrive,
  Grain Delay, then the rest.
- **R6. MIDI effects:** Chord, Velocity, Arpeggiator, Pitch, Note Length,
  Scale, Random.
- **R7. Side-by-side chains:** several instruments in one slot, with key,
  velocity and selector zones.
- **R8. Drum racks:** Drum Sampler, pads, choke groups and returns.
- **R9. The effects on tracks and inputs:** Live's own effect presets, in
  the Sound page's library.
- **R10. Macros** as controls, assignable to pedals.
- **R11. Sliced and warped Simpler.**

A part that changes the screen carries screenshots, and the owner reviews
them together. SF2 and SFZ support has a plan of its own.

## Risks

- **Processor time.** An effect on an instrument slot runs on the audio
  callback. Each is measured at 96 kHz with 64-frame periods on the pedal,
  and counts towards the effects budget.
- **Memory.** Sixteen Simplers per drum rack need instances allocated when a
  rack loads, not up front as one per slot is today. R7 makes that change.
