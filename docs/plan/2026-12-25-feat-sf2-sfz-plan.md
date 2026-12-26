# SF2 and SFZ instruments — plan

<!-- cspell:words fluidsynth sfizz liquidsfz dls sfload abseil gcem libsndfile vorbis cpp -->

**Issue:** SEG-109. A SoundFont (`.sf2`, `.sf3`) or an SFZ instrument
(`.sfz` with its samples) copied from a USB drive plays as an instrument,
listed in the sound dialog beside the imported presets.

## Decision

Two libraries, one per format, each behind the device table the engine's
instruments already use:

| Format | Library | Licence | Why |
|---|---|---|---|
| SF2, SF3 | FluidSynth | LGPL-2.1 | The reference player for the format: modulators, filter, envelopes, exclusive classes. Released this month (2.6.4). |
| SFZ | sfizz | BSD-2-Clause | Covers most of SFZ v1 and v2 and streams samples from disk. Active, though its last tagged release is 1.2.3, January 2024: pin a commit. |

Both licences fit the repo's GPL-3.0.

Not chosen:

- **Segno's own sample player.** Its filter and envelopes belong to the
  whole instrument and it holds 128 zones. In both formats every zone has
  its own filter, envelopes and LFOs, and a piano can have over a thousand
  zones. It would become a second player.
- **TinySoundFont.** Small and MIT, but it has no modulators, so many files
  play at the wrong brightness and level.
- **One library for both.** Neither plays both formats well.
- **liquidsfz.** Smaller than sfizz, with fewer opcodes.

## How it fits the engine

- **Loading is off the audio thread.** Loading a file takes a lock inside the
  library that a render waits for. So a sound is loaded into a new player,
  then handed over by a pointer, as an effect strip is; the old one fades out
  and is freed from the control side.
- **The library makes no threads and opens no audio device.** FluidSynth is
  built with every driver, its network shell, OpenMP and multi-threading off.
- **Its reverb and chorus are off** at first. The slot's own effects follow
  it. A file's sends are kept for later.
- **Notes, sustain, pitch bend and the voice limit** go through the same
  calls as the other devices. The overload guard lowers the library's
  polyphony.
- **Determinism.** The other devices sound the same to the bit on the pedal
  and the Mac. These do not promise that, and their tests compare within a
  tolerance.

## What the player sees

- The sound dialog lists **SoundFonts** and **SFZ** beside the Live devices:
  file, then preset for an SF2, since one file holds many.
- Files are copied to the pedal when they are chosen, with a size shown
  first. A drive scan reads only the names, as an SF2 can be over 1 GB.
- A file that is missing leaves the instrument silent and named, as a
  missing sample does today.
- First settings: volume, transpose, attack, release, brightness. The full
  editor stays with the Live devices.

## Parts

Each is one pull request.

1. **S1. SF2 in the engine.** FluidSynth vendored and built for every
   platform, a device that loads one file and preset, notes, sustain and
   bend, native tests with a font made in the test.
2. **S2. SF2 in the app.** A reader that lists a file's presets without its
   samples, the copy to the pedal with free-space check, the dialog, and
   sessions that keep the file's name and preset.
3. **S3. Settings and voice limit**, and the processor time on the pedal.
4. **S4. SFZ in the engine** with sfizz: a file with its samples, `#include`
   and `default_path` inside its own folder only.
5. **S5. SFZ in the app.**
6. **S6. Streaming** from the pedal's storage for large SFZ files, if S5's
   measurements show that they do not fit in memory.

SF2 comes first: one file is easier to copy, and most free banks are SF2.

## Checks before each merge

- The sound against the library's own command-line player on the same file
  and notes.
- 32 voices at 96 kHz with 64-frame periods on the pedal, with the looper
  running.
- Damaged and cut-short files. Files from a drive are untrusted: size
  limits before loading, and paths in an SFZ that leave its folder are
  refused.

## Risks

- **Memory.** The pedal keeps an SF2 in memory whole. S2 refuses one that
  leaves too little free and says so.
- **Build size and time.** sfizz brings Abseil. S4 builds only what it uses.
- **Windows.** Both build with MSVC upstream, but S1 and S4 each prove it in
  CI before anything depends on them.
