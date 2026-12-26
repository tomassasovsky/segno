---
date: 2026-12-26
topic: quantize-loops
issue: SEG-306
---

# Quantize: a recorded loop's notes move onto the beat

## What We're Building

A Quantize setting that corrects the timing inside a recorded loop. The player
records as today. When the loop comes round, its notes and hits sit on the
beat. The setting has a default for all tracks and a choice per track, next to
Follow tempo and Pitch: Off, 1/4, 1/8, 1/8 triplet, 1/16 or 1/16 triplet, and
an amount from 0 to 100%. It starts Off.

A Quantize foot mode sets the same values from the pedals, laid out like
Transpose. The working mock-up is
<https://claude.ai/artifact/4A9JnEMKHe3UZUwqGWFJP6>, with its source in
`2026-12-26-quantize-pedal-mode/index.html` beside this file. The owner chose
layout A. The mock-up's note marks are part of that drawing. The owner
approved two more drawings on 2026-12-26, with their source in the same folder:

- the setting on the console screen, `setting.html`:
  <https://claude.ai/artifact/XzsRpbWCe6z5tLLzj4iim6>
- the foot mode while a loop is prepared, while a take or an overdub records,
  and with no beat to snap to, `states.html`:
  <https://claude.ai/artifact/Ut8kB8cQ8eoR2GkGrst7vg>. Its note marks follow the
  plan and replace the mock-up's. A setting changed during a take or an overdub
  is accepted and used when it ends.

## Why This Approach

The request was "live tempo matching". The owner clarified it as snapping
playing to the beat, and then as correcting the recorded loop. It is not
following a drummer's tempo, and it is not correcting the live sound: a late
note has already been heard late.

Three ways to move the notes were compared:

- **Stretch between hits, in the background (chosen).** Each attack moves to
  the beat unchanged and the sound between attacks is stretched at the same
  pitch. It suits guitar, voice, bass and drums, and the rendering adds nothing
  to the audio thread. The first repeat may start as played until the corrected
  loop is ready.
- **Cut and move.** Least processing, and drum hits keep their exact sound.
  Held notes and ringing chords can get gaps or doubled tails.
- **Correct while playing.** Takes effect at once, but costs audio-thread time
  on every track and sounds worse.

The engine already has most of the parts:

- onset detection (`le_aubio.h`, `engine_analysis.c`), today only for a first
  take recorded with no tempo;
- Signalsmith Stretch behind `le_stretch.h`, today at one ratio for a whole
  loop. Quantize needs a ratio that changes from hit to hit;
- the cache worker that renders a loop and swaps it in while it plays, for
  Transpose and Follow tempo.

A web search found no looper that does this. Loopy Pro users have
[asked for it](https://loopy-pro.canny.io/feature-requests/p/transient-shaper-effect-with-lookahead-transient-audio-quantizer).
Recording software such as
[Logic](https://support.apple.com/guide/logicpro/lgcpa77a4a3f/12.2/mac/15.6)
offers both the cutting and the stretching method.

## Key Decisions

Chosen by the owner:

- **It corrects the recorded loop, not the live sound.**
- **It is a setting per track, changeable after recording.** The original is
  kept, so Off brings back what was played, and every change renders again
  from the original.
- **Note value and amount.** The amount tightens a loop without making it
  mechanical.
- **Each overdub pass is corrected by itself**, before it joins the loop, so a
  loose layer cannot pull a tight one off the beat. The engine mixes a pass
  into the loop today, so it has to keep each pass's own audio or timing.
- **Attacks move, the sound between them stretches**, at the same pitch.
- **Pedal layout A, select then step:**

  | Control | Press or turn | Hold |
  |---|---|---|
  | Track 1-4 | Selects or deselects the track, in both banks | |
  | Undo | Coarser, towards 1/4 and then Off | Off |
  | Clear | Finer, towards 1/16 triplet | Off |
  | Rec/Play | As in Tracks | Every track as played, and back |
  | Stop | As in Tracks | |
  | Bank | The other four tracks | |
  | Mode | Exit; the settings stay | |
  | Encoder | The selected tracks' amount | |

Described to the owner, who raised no objection:

- **The loop's length, tempo and first beat never move.** Only the notes inside
  the loop do.
- **With no tempo there is no beat to snap to**, so the setting is dimmed in
  Free mode and with tempo sync off.
- **Undo removes an overdub pass as it does today.**
- **Saved, bounced and exported audio sounds as heard.**

Out of the first version: swing, correcting MIDI notes as they are played, and
following a tempo played live.

## Open Questions

For the plan to settle, by measurement or from the code:

- **How each pass is kept apart**, with overdub decay and Undo, and what it
  costs in memory. SEG-300 is planning how loops and Undo steps use the RAM.
- **How long the render takes on the console.** The Pi 5 figures for the
  stretch are still pending in
  `docs/plan/2026-10-06-pitch-time-spike-findings.md`. Finding the hits while
  the take records would shorten the wait.
- **Two hits nearest the same line.** The mock-up moves both onto it. A strum
  or a flam should keep its shape, so close hits probably move together.
- **Sound with no clear hits**, such as a pad or a held note: probably left as
  played.
- **Notes across the loop point.** A note played just before the first beat
  belongs on it, on the other side of the loop's end.
- **Overdubbing onto a corrected loop.** Transpose refuses an overdub on a
  transposed track. Quantize must accept one, or correcting each pass has no
  use.
- **One render for all three.** Quantize, Transpose and Follow tempo should
  combine in a single render, so the sound is stretched once.
- **Several inputs on one track** need the same correction, or they drift
  apart.
- **The name in the code.** "Quantize" already names the record timing there
  (`quantizeDiv`, `LooperTrackQuantizeChanged`), though the app calls that
  Record timing.
