---
title: The effects now match a reference looper's
date: 2026-12-08
summary: This week Segno's delays, reverbs and modulation effects were rebuilt to match recordings of a commercial looper. They now land 97 to 130 dB under the recordings on average, where the old versions were 4 to 24 dB off.
---

Segno's effects live in racks: a set of pedals for a guitar, one for a drum loop, one for a dub part, and so on. Most of them started as models fitted to recordings of a commercial looper's effects, taken at known knob settings. A fitted model gets close, but not all the way. The old delays, reverbs and modulation effects were 4 to 24 dB away from the recordings, which you can hear. This week three PRs replaced those models with new kernels that follow the recordings down to float rounding. Segno is still in development, and this is all engine work: the controls on screen didn't change.

The test is the same for every effect. The engine renders the same input with the knobs each recording was taken at, the render is subtracted from the recording, and what is left is measured in dB. The lower, the closer.

## Delays

[#2043](https://github.com/tomassasovsky/segno/pull/2043) replaces the Mode delay. The twelve modes the racks use, plus the Drum Rack's and the Dub Rack's delays, are now one delay at different settings. Each side goes through a damping filter, a resonant peak and a limiter shared by both sides, then into the line; on the way out the echoes are cross-mixed by Width and pass a low cut. It runs in blocks of 32 frames, and a setting or a tempo change applies at the start of a block, as the reference does. The line is one second long: a longer note value halves until it fits.

Tempo needed one detail. The engine keeps the tempo as a float, so at 90 BPM the samples per beat came out as 31999.998 instead of 32000, and the delay time was truncated a sample short. The delay now snaps that value to the whole number when it is within float precision of one.

Results, as the mean over the recordings: the Guitar delay went from -24.0 to -114.3 dB (23 recordings), the Drum delay from -8.4 to -108.7 dB, and the Dub delay from -4.3 to -106.8 dB. One guitar recording still scores -21.5 dB, because it began while the delay was already ringing, and a render can't start from that.

The same PR fixed something unrelated that the new file exposed. The audio thread locks and touches its memory at startup so it never page-faults while playing, but it skipped the part of the library's zeroed data that sits past its last data page. Linking one more object moved a static onto such a page, and the test that counts page faults on the audio thread saw one. That gap was also in the console's engine library.

## Reverb and spring

[#2046](https://github.com/tomassasovsky/segno/pull/2046) adds a new room reverb and a new spring. The reverb has early reflections from 15 rooms and a tail of four tanks of six all-passes in a 4 by 4 feedback matrix. The spring runs a 266-tap FIR every third sample at 48 kHz, between pairs of all-passes. Nothing allocates on the audio thread.

The reverb went from -12.1 to -130.5 dB, the mean over 104 recordings (the worst is -101.1 dB). The spring went from -15.1 to -103.2 dB over 12.

## Chorus, phaser, flanger and tremolo

[#2040](https://github.com/tomassasovsky/segno/pull/2040) does the same for the Mod pedal's four modes. The chorus went from -12.9 to -113.0 dB, the phaser from -12.5 to -96.8 dB, the flanger from -9.3 to -113.0 dB and the tremolo from -7.7 to -115.6 dB, over 59 recordings in all.

The part I didn't expect was the compiler. When it fuses a multiply and an add into one instruction, the result rounds differently, and in a resonant loop that was enough to drift 1e-5 to 1e-4 away from the reference. The new effect files turn that fusing off, for both clang and GCC.

## Still open

The CPU charge for each effect was measured on the console for the old kernels, so all three need measuring again on the Raspberry Pi. The controls the racks don't show yet, like the flanger's feedback or the reverb's room size, keep the racks' values; showing them is a UI change, and that starts in the design.
