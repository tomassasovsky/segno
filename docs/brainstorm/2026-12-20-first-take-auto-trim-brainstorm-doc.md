---
issue: SEG-226
date: 2026-12-20
status: decided (B, 2026-12-20)
---

# A first take stopped a little late or early is trimmed to the loop played

## What We're Building

A player records a first loop with no tempo set and presses to close it a
little after the phrase came round, or a little before it ended. Today the
press sets the loop's length, so a late press leaves a gap at the end and an
early one cuts the last beat. Every later part is built on that length.

The engine should close such a take where the phrase repeats, not where the
press landed, when the two are close. A press that is far from any repeat
point is taken as meant and left alone. The player can turn this off and can
undo a trim.

### What the engine does today

- **The take starts on sound.** The sound trigger reads each input through a
  100 Hz high-pass and starts the take on the frame a pick's attack crosses
  -34 dBFS (PROGRESS.md, #1623). Position 0 of a triggered take is the
  attack of the first note.
- **The worker hears the take.** While a free first take records,
  `engine_analysis.c` copies the mono sum of its lanes into a ring. A worker
  thread computes the onset strength per 512-frame hop (10.7 ms at 48 kHz)
  and a live tempo estimate (aubio's tracker). This runs only for the takes
  `le_analysis_wanted` accepts: Multi, Sync or Band mode, no tempo yet, tempo
  sync on, no length preset, no external clock.
- **At the close it picks the bar count, not the length.**
  `finalize_master` fixes the loop at `record_pos`, the press (plus the
  10 ms seam capture, which is folded into the head and does not change the
  length). `le_analysis_choose_bars` then scores 1 to 64 bars between 60 and
  200 BPM by the onsets' autocorrelation at each candidate's beat, and
  `le_grid_reinterpret_bars` re-reads the same audio as that many bars. The
  beat periods it scores are `len / (bars × beats per bar)`: they assume the
  press is right. Nothing in the engine moves the loop end.
- **Playback starts at the press.** The loop wraps to position 0 at the
  press, and `tempo_settling` holds the tempo display until the answer, for
  at most a second.
- **The record offset** shifts content, not length. Input frame `i` is
  written at `i - offset` (about 292 frames at 48 kHz / 32 on the console),
  so the last `offset` frames of a free take are zeros that
  `le_take_taper_ends` fades into.
- **A length edit is already one history entry.** `le_engine_edit_length`
  (#1168, Double and the halves) swaps image, length and clock in one drain,
  re-clocks the master when the track holds the rig's only content, and Undo
  restores the other image.

## Prior art

Only what a source confirms is listed. Two products trim a free first loop,
and both are by the same developer (A Tasty Pixel). Every other looper
checked either corrects the end against a tempo that already exists or
leaves it to the player.

- **Sheeran Looper app** (<https://www.sheeranlooper.com/manual>). Settings
  has "Auto Loop Detection to help detect and trim a seamless first loop",
  and that one sentence is all the guide says about it. If no tempo is set,
  the first completed loop sets it. The guide does not give the default, how
  far the loop points move, how the trim is shown, or whether it has its own
  undo.
- **Loopy Pro** has a feature with the same name.
  - *Scope and default:* "It applies only to the first loop"
    (<https://loopypro.com/manual/the-first-loop/>), and the switch in Clip
    Settings defaults to Off. The manual pitches it at people new to
    looping.
  - *What it uses:* the meter must be set correctly, the signal must be
    strong, and it works best with a power of 2 bars. While the tempo is
    unset, it takes minimum and maximum tempo bounds for detection. A wrong
    guess "may be incorrectly guessed as double or half", which the ÷⨉
    control fixes without time-scaling
    (<https://loopypro.com/manual/the-clock/>).
  - *Auto-end:* with a loop length set first, it stops the recording when it
    detects a loop: "Loopy will automatically stop recording when it detects
    a loop and begin playing."
  - *After the take:* a glyph beside the first loop opens a panel that
    "provides several proposals for the loop", plus a manual trim. With
    detection off, the panel edits the start and stop points, the tempo and
    the beats per bar (<https://wiki.loopypro.com/First_Clip>).
  - *Cost:* "there can be some blurring in the first playback cycle",
    because the trim points take time to calculate
    (<https://wiki.loopypro.com/Troubleshooting_Transients>).
  - *Not public:* the algorithm and the search window. Nothing says whether
    the start moves as well as the end.
- **Boss RC-505mkII** (Parameter Guide,
  <https://static.roland.com/assets/media/pdf/RC-505mk2_Parameter_eng04_W.pdf>).
  Loop Quantize corrects a press that is "slightly inaccurate", but only
  with a reference: the rhythm, a synced track, or MIDI sync. With Loop Sync
  off, a loop has "an unspecified length". **RC-5** (Owner's Manual): no
  correction. Its advice is to press on the first beat of the next measure.
- **Ableton Live 12 Looper**
  (<https://www.ableton.com/en/live-manual/12/live-audio-effect-reference/>).
  With the song stopped, it guesses the tempo from the first loop and warns
  the guess may be twice or half; ×2 and ÷2 fix it. It does not move the
  loop end. **Auto-Warp** estimates a clip's tempo and places warp markers.
  It sets no loop point on its own.
- **SooperLooper and Mobius** round Multiply and Insert to the current cycle,
  and round to a sync source when there is one. Neither trims a free first
  loop.
- **Looper X** (`docs/reference/looperx-feature-ux-reference.md`): the
  reference lists Quantize and track length under Track Length & Quantize,
  and records no trim of a free take.

### Measured behaviour of the Sheeran app

The guide says little, so the app was measured from outside. Test takes were
played into Sheeran Looper 1.0.4 on a Mac through a loopback audio device,
and its output was recorded on the same clock. Each repetition of the phrase
carried its own quiet ID tone, which showed which part of the source played
back and when the loop restarted. Settings: Multi mode, Threshold Recording
on, Auto Loop Detection on. Press times are corrected for about 70 ms of
output delay.

| Take | True loop | Press | Loop kept | Tempo shown |
| --- | --- | --- | --- | --- |
| Drums, 2 bars at 100 BPM, 2 passes | 9.600 s | 0.33 s early | 9.270 s (as pressed) | 103.56 |
| same | 9.600 s | 0.09 s early | 9.510 s (as pressed) | |
| same | 9.600 s | 0.30 s late | 9.600 s | 100 |
| same | 9.600 s | 0.64 s late | 9.605 s | |
| same | 9.600 s | 1.55 s late | 9.700 s (0.10 s long) | 99 |
| Drums, 7 beats at 100 BPM, 2 passes | 8.400 s | 0.31 s late | 8.710 s (as pressed) | 110.23 |
| Drums, 3 bars at 123 BPM, 2 passes (6 bars) | 11.707 s | 0.52 s late | 11.707 s | 82 |
| Drums, one 2-bar pass, then silence | 4.800 s | 0.43 s late | 4.80 s, no gap | 100 |
| Sustained chords, no drums, 4 bars at 100 BPM | 9.600 s | 0.43 s late | 4.95 s, starting 1.4 s into the take | 97 |

What it shows:

- It only shortens. An early press is never lengthened, and the tempo is
  then worked out from the wrong length.
- On takes with a clear beat in whole 4/4 bars, a press up to about a beat
  late snaps to the true end within 5 ms. A press 1.55 s late gives a loop
  0.10 s too long.
- The trim is decided at the press. Playback starts at once at the trimmed
  length, and nothing moves after playback begins.
- An odd-length phrase (7 beats) is not trimmed.
- The tempo label assumes a power-of-two bar count: the 6-bar loop was
  trimmed correctly but labelled 82 BPM.
- Trailing silence is trimmed.
- Sustained sound with no drums fails badly: the app moved the start as
  well as the end and kept half the chord cycle.

This supports B: decide at the press, act only on a clear beat, and allow a
window of about a beat, wider than the third of a beat proposed below. Segno
can do better in three places: extend an early press to the next bar line,
leave a take with no clear beat as pressed, and add 3- and 6-bar candidates
(`le_analysis_choose_bars` scores only powers of two, 1 to 64).

What Segno can take from this:

- The scope matches: the first loop, with no tempo set.
- The inputs match `engine_analysis`: the meter, a tempo window, and
  power-of-two bar counts.
- ÷2 / ×2 for a wrong octave already exists (#1936, D4).
- Loopy Pro's auto-end is a stop that waits for the detected loop, the same
  idea as B's early-press case below.
- Its proposals panel is approach C's shape.
- Its first-cycle blur is the cost of correcting after playback has started,
  which is approach A's weakness.

## Approaches

### A. The repeat point after the close (extends the existing analysis)

When the take closes, the worker searches a window around the press for the
length `L` at which the take's opening repeats:

1. Estimate the beat period from the onsets alone, without assuming the
   press is right: the autocorrelation peak of the take's onset function
   over 60 to 200 BPM, as `le_analysis_choose_bars` does today, but over
   lags instead of the press's fixed candidates.
2. Score each whole-beat candidate `L` inside the window by how well the
   onsets at the start of the take (the first second or two) line up with
   the onsets that follow `L`. A late press that the player played through
   has the phrase's opening again after `L`. A late press after the player
   stopped has decay or silence there, and the beat grid alone decides.
3. Refine `L` to the sample with a cross-correlation of the first attack
   against the attack near `L`, so the seam is clean.
4. Apply `L` through the length-edit path and re-derive the tempo from `L`
   and the bar count chosen on it.

Strengths: it is the analysis the engine already runs, it looks at the
whole take, and it can use repeated material, not only the beat.

Weaknesses:

- **It cannot fix an early press.** The audio past the press was never
  recorded into the loop, and playback has already started from position 0.
  Extending needs the engine to keep recording after the press, and the
  player would hear the head start before the phrase ended. So A only
  shortens.
- **The playhead's phase is wrong after a trim.** At the press the loop
  starts again at 0, but the phrase came round `P - L` earlier. A trim that
  arrives tens of milliseconds later must also move the playhead to
  `P - L + elapsed`, or every repeat sits late by the overshoot.
- **Rec→Dub breaks.** In Rec→Dub the overdub starts writing at 0 on the
  press, so the layer written before the answer lands `P - L` early and has
  to be moved with the trim.

### B. The press snaps to the take's own beat (recommended)

While the take records, the worker keeps a live beat grid for it: the beat
period and the take's start (position 0, the trigger's attack). It fits the
grid to the take's onset times, so the period sharpens with every beat, and
publishes it as two atomics (period in frames, and a confidence) every hop.
The audio thread reads them when the close is pressed and decides at once:

- **A late press** (the last beat line `G` passed less than the window ago):
  the loop ends at `G`. What was recorded after `G` is the start of the next
  pass (the player playing through) or a ringing tail; it is dropped and the
  seam is crossfaded as today. Playback starts at phase `P - G`, so the loop
  is where the player is.
- **An early press** (the next beat line `G` is less than the window away):
  the take keeps recording until `G` and closes there, the way a quantized
  stop does. Playback starts at `G`.
- **Anything else**, or a grid without confidence (a pad, a drone, rubato):
  the press stands, as today.

`G` is a whole number of beats from the start. The bar count is then chosen
by the existing scoring on `G`, and the tempo is derived from `G` exactly,
so the derived tempo and the loop agree.

Strengths: it handles both directions with no wait after the press; the
playhead and Rec→Dub are right from the first frame, because the decision
is made before the transport changes state. The engine already has a stop
that waits for a boundary (the length preset's auto-finalize and the
quantized arms), and the worker already tracks the beat live (#1936 part 5).

Weaknesses: it uses the beat only. A take with no clear beat keeps its press.
The live estimate needs some beats to be sure: a take of one bar may not
have enough by its end, and the threshold for "confident" must be measured
on real takes.

### C. Suggest, and let the player tighten it

The engine finds `L` as in A, does not apply it, and shows it: a mark on the
waveform and a **Tighten** action (screen and assignable pedal) that applies
it as a length edit. A loop with a gap would play with the gap until the
player acts.

Strengths: never changes what the player did without asking; no setting.

Weaknesses: the player has to notice the gap, stop playing and act, which is
the opposite of the feature's point for a beginner, and the first passes
play wrong. Loopy Pro's proposals panel is this shape, but there it sits on
top of an automatic first answer.

## Decision

On 2026-12-20 the owner chose B: the press snaps to the take's own beat.
The owner did not answer the other open questions one by one, so the
proposed values below are the defaults the plan builds. Each one marked
*(default, not confirmed by the owner)* can still change at plan review.

## Why This Approach

B fixes both a late and an early press with no audible wait and no
correction after the fact. A only shortens, and its correction lands after
playback has started, which brings a phase jump and a Rec→Dub repair. C
asks the player to do the work.

B keeps A's best idea as a refinement for the plan to consider, not as a
separate pass: when the take was played through, the onset after `G` is the
next downbeat itself, so `G` can be moved to that onset to the sample.

## Key Decisions

- **Which takes.** The takes the beat analysis already hears: a defining
  take with no tempo, in Multi, Sync or Band, with tempo sync on, no length
  preset and no external clock. Out: a take with a tempo set (the tempo's
  grid already serves it), Sync's and Band's later takes (rounded to ½, 1,
  2 or 4 primaries since SEG-200), and Free and Song tracks, which derive no
  session tempo and are not analysed today.
- **The window** *(default, not confirmed by the owner)*. Whole beats, within a third of a beat of the press and no
  more than 300 ms either way. A loop meant as 4 bars and a beat, pressed on
  that beat, lands on a whole beat and is kept; one meant as 4 bars and an
  eighth is half a beat from any line and is kept. The numbers are a
  starting point; the plan sets them from real presses (Testing).
- **Confidence.** The grid applies only when the worker's fit is confident
  and the take holds at least two beats past the start. With no beat, no
  trim.
- **Undo.** A trim is its own history entry, like a length edit (#1168).
  The first Undo after a trimmed take returns the take as the press closed
  it (the audio past `G` is still in the buffer up to the press; for an
  early press, the press length is a prefix of the recording). The second
  Undo empties the track, as today.
- **On screen.** The waveform settles at the trimmed length, as it settles
  today (`le_capture_viz_settle`), and the bars slot shows the whole bar
  count at once. A short notice on the readout says what changed, for
  example "Loop tightened to 4 bars. Undo keeps your press." No app code
  reads `tempoSettling` today, so the notice is new; it shows only when a
  trim applied.
- **Setting** *(default, not confirmed by the owner)*. A switch on Loop settings > Recording
  (`loop_recording_page.dart`, beside Start and Second press), on by
  default. Loopy Pro defaults its switch to Off; Segno has no reason to,
  because a press far from the beat is never moved. The Sheeran
  app makes it a setting too (Prior art). A player looping non-metric
  material, or one who wants the loop exactly as pressed, needs a way out
  that does not take an Undo every time.
- **Derived tempo (SEG-117).** Unchanged: the trimmed take derives its
  tempo; Clear forgets it; an Undo of the trim re-derives from the press
  length.
- **Record offset.** The grid is in the take's own frames (`record_pos`,
  the uncompensated input timeline the worker hears), so the offset does
  not move `G`. An early press that keeps recording to `G` can also keep the
  `offset` frames past it, which fills the zeros at the end of the buffer
  that the taper fades today.
- **Count-in and count-out.** A count-in needs a tempo, so it never applies
  to these takes. Segno has no count-out (none found in the code).

## CPU and latency on the Pi 5

- **Audio thread.** Two atomic loads and a compare at the press. An early
  press records up to 300 ms more, the cost of the recording it already ran.
  A late press drops frames already recorded. No new per-frame work.
- **Worker.** The onset function is already computed per hop. The grid fit
  is a least-squares line through the onset times picked as beats, updated
  per hop: tens of operations per 10.7 ms. The sample refinement, if the
  plan keeps it, is a cross-correlation of about 2,000 samples over ±1 hop,
  about a million multiply-adds once per take, a fraction of a millisecond.
- **Latency.** None added to an on-time or late press. An early press
  starts playback where the phrase ends, which is what the player meant.
  The worker publishes the grid every 5 ms (`LE_ANALYSIS_PERIOD_NS`), so the
  grid the press reads is at most a few hops old; the plan has to check that
  this lag cannot move `G` by a whole beat.

## Testing

- **Native tests** (`test_engine_core.c`, next to `test_analysis_*`):
  synthetic plucked or clicked takes at 70, 95, 120, 140 and 180 BPM, in 4/4
  and 3/4, closed 50, 150 and 250 ms late and early. Each closes at the
  whole-beat length to the sample's tolerance, derives the matching tempo and
  plays from the right phase. Also: a deliberate 17-beat loop and a 4-bars-
  and-an-eighth loop keep their presses; a drone and silence keep their
  presses; the setting off keeps every press; a nonzero record offset gives
  the same `G`; Undo returns the press length, and a second Undo empties the
  track; Rec→Dub dubs from the right phase; the press decision does not
  allocate or wait on the callback.
- **Real recordings.** A set of first takes played on the console by the
  owner (guitar strums, single-note riffs, beatbox, a pad), each closed late,
  early and on time, captured raw with their press times through the
  performance capture (#1805). A native tool replays each capture through the
  engine offline and reports the press, `G` and whether it applied. The
  recordings stay out of the repository. The same set measures how far real
  presses land from the beat, which sets the window.
- **On the console**: callback time and worker CPU during a take, with the
  method of #1724, before and after.

## Open Questions

Decided or set by default on 2026-12-20:

- **The direction.** B. Decided by the owner.
- **Default.** On by default, with a switch on Loop settings > Recording.
  *(default, not confirmed by the owner)*
- **The window.** A third of a beat, capped at 300 ms, until real presses
  say otherwise. *(default, not confirmed by the owner)*
- **A ringing tail past a late `G`.** Dropped, with the seam crossfaded.
  Adding it onto the head would keep a held chord sounding across the loop
  point, but doubles the opening when the player played through it.
  *(default, not confirmed by the owner)*
- **Later layers**, not in this build *(default, not confirmed by the
  owner)*:
  - Free and Song tracks snapping each first take to its own beat. It needs
    the analysis to run in those modes.
  - Moving the start to the first onset, for a take started by the pedal
    before the first note. B keeps position 0 at the trigger's attack.
  - Proposals after the take (C on top of B), like Loopy Pro's panel.

Still open:

- **The design.** The setting row and the notice's text need a Penpot change
  and a segno-design PR with the build. The owner decides them.
