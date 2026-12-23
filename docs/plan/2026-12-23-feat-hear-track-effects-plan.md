---
title: "feat: hear a track's effects on the live input while recording into it"
type: feat
date: 2026-12-23
issue: SEG-125
---

## Hear a track's effects on the live input

## Overview

The owner decided on 2026-12-23: a switch per track lets the player hear that
track's effects on the live input while recording into it. The recording stays
clean, and playback still uses the track's effects.

Today the player hears the input through the input's own effects only. The
track's effects appear when the loop starts playing, so the sound changes at
the end of the take.

The plan sends the live input through the track's own running chain while the
track records. It adds no second copy of the effects. The sound of the take
and the sound of the loop come from the same effects, and a delay or reverb
that started during the take keeps ringing into the loop.

On the same day the owner chose when it applies. The setting has three choices
per track:

- **Off** (default). The live input sounds as it does today.
- **When armed.** The effects are heard from arming, through count-in and
  waiting, and during the take.
- **When recording.** The effects are heard from the first recorded frame.

Below, "the switch is on" means either of the last two.

This is a plan only. Nothing in the routing changes until the owner has
answered the questions below and approved a drawing of the switch.

Line numbers are from `c7d7d6e89`. `E/` is `packages/segno_engine/src/core/`
and `R/` is `packages/looper_repository/lib/src/`.

## How it works today

**The live input.** Each input has one chain with its own state
(`le_monitor_input`, `E/engine_private.h:1219`). It runs as one job per input
(`le_fx_monitor_job`, `E/engine_workers.c:87`). After the jobs,
`mix_monitors_frame` (`E/engine_process.c:9577`) applies the input's volume and
pan and sends it straight to the input's outputs. It never passes through a
track or the All tracks effects. It does pass through the output effects.

**Hear it live.** Each input is Never, While recording or Always
(`MonitorMode.off`, `auto`, `on`). While recording opens the input when any
track fed by it is armed or capturing (`R/models/looper_state.dart:225`). The
app decides this from the engine state it polls every 16 ms and then tells the
engine (`_reconcileAutoMonitors`, `R/looper_repository.dart:6685`).

**A take.** A first take stores a clean take, and beside it a stereo image of
the input through the Pre effects of its chain (`E/engine_heard.h`). The input's
Post effects are copied to the loop. So the input's effects are already in what
plays back. An overdub onto a lane that has its own chain records clean and
plays through that lane's chain.

**A track's playback.** The lanes, through their own effects, volume and pan,
sum to one stereo pair. The track chain processes that pair once per frame, then
the track's level, fade, mute and solo apply
(`le_trk_job_run`, `E/engine_process.c:11520`; the same code without jobs,
from 11290). The chain runs on silence too, including while the track records
its first take. The All tracks effects follow and explicitly leave live
monitoring out.

**Jobs.** The first loop of a block prepares each track's frames, then the jobs
run on the workers and the callback, then the tracks are summed
(`le_trk_jobs_begin` 11646, `le_fx_jobs_run` `E/engine_workers.c:202`,
`le_trk_jobs_end` 11702). An input's chain is one job. A track's lane chains and
its track chain are one job. Input jobs are claimed first. No job waits for
another today. With no workers, or only one job, track chains run inside the
first loop, before the input chains have run.

**One track captures at a time.** Starting a capture closes the running one
(`close_active_capture`, `E/engine_process.c:3351`, called by `handle_record`).

**The budget.** `fxLoadNs` (`R/models/fx_cost.dart:476`) charges, for `C` cores:

- chains that run on the callback (All tracks, outputs) times 2.5
- a fixed handoff, and 300 ns a frame for each track job
- `(sum of the jobs + (C - 1) × the largest job) / C`

The jobs come from `_fxLoadAt` (`R/looper_repository.dart:9451`). An effects
edit that needs more than the room left is refused with "Not enough processing
left to add this". A take is never refused. When a restored rig does not fit,
`_fitRig` (9962) switches whole chains off, in a fixed order, and says so.

## 1. The path

### One shared chain

While the track captures with the switch on, or is armed with it on When armed:

1. The input's chain runs as today, once.
2. The capture trim applies after the input's Pre effects and before its Post
   effects, which is where playback has it (`le_heard_input`,
   `E/engine_heard.c:813`). The chain's output then takes the lane's level and pan
   (which already include the input setup's balance and pan) and joins the
   track's stereo pair, ahead of the track chain. These are the levels the take
   plays back at. The input's own live volume and pan do not apply.
3. The input leaves its ordinary path for that time, so it is not heard twice.
4. The track chain, level, fade, mute, solo, outputs and the All tracks effects
   apply as they do to the loop.

Only one track at a time has the live signal. A capturing track always comes
before an armed one. Among armed tracks, only those set to When armed count: the
selected one first, then the lowest number.

The recording code does not change. The clean take and its image are captured
before the track chain, so neither can contain the track's effects.

| | Shared chain (recommended) | Second copy for the live input |
|---|---|---|
| Processing | No extra effects | The whole track chain again |
| End of a take | A delay or reverb rings on into the loop | The loop starts with a silent delay and reverb; the copy's tail has to be kept running beside it |
| Overdub through a drive or compressor | Loop and live playing are processed together, as the next pass will be | Processed apart, so the sound changes on the next pass |
| Chorus and other moving effects | One position, continuous | Two positions |
| Separate level or outputs for live | Not possible | Possible |

### The end of a take

- **Record, then play.** The live signal fades out of the track over the
  existing 10 ms punch fade (`od_step`, `E/engine_process.c:12457`) as the loop
  starts in the same chain. Tails continue.
- **Record, then overdub.** The live signal stays in the track. The loop joins
  it in the same chain.
- **Record, then Stop.** The live signal fades out. Pre effects then lose their
  tails and Post effects ring out, which is the existing Stop rule (from 10340).
  Today a first take has nothing sounding at that point, so the tails are
  cleared on the first stopped frame. The clear has to wait for the live
  signal's fade, or it clicks.
- **After any of them**, the input goes back to its Hear it live setting.
  Always: heard through the input's own effects. While recording: silent.

An input set to While recording needs care at both ends. The app opens and closes
it up to one poll (16 ms) after the engine starts or ends the take, and that gate
has no fade. The first note would lose its attack, and the plain input would be
heard for a moment after the take. The engine therefore needs to know that the
input is on While recording. It opens the live path itself on the frame of the
arm (When armed) or the capture (When recording), with the 10 ms fade, and does
not return the input to the ordinary path afterwards.

### During overdub

The loop already plays through the chain, and the live signal joins it. A
compressor reacts to both together. This is what the next pass sounds like.

One existing difference stays. When a lane has its own chain that differs from
the input's, the player hears the overdub through the input's effects, and
playback uses the lane's. This plan does not change it.

### Printed chains

A playing track may use a rendered copy of its Pre effects, with the live ones
bypassed (`a_track_cache_active`). The live signal cannot go through a bypassed
effect, so a track drops to its live chain before the signal joins, through the
crossfade it already has for this.

A rendered copy holds one lap of history (`le_run_matches_print`,
`E/engine_process.c:9722`). After a take with the switch on, the live chain may
hold a tail longer than the loop, and changing to the copy would cut it. The
track therefore stays live until that tail has drained, and only then starts
counting towards the copy.

## 2. Processing cost

**Effects.** No effect runs that does not run today, so the sum does not change.

**Waiting.** The capturing track's job needs the output of its inputs' jobs. It
waits for them. Input jobs are claimed first and the waiting job is placed last,
so the wait cannot lock up and no unclaimed job is left standing meanwhile. The
input chain and the track chain can no longer run side by side, so the charge
becomes:

`(sum of the jobs + (C - 1) × the longest path) / C`

The longest path is the larger of the largest job and, for each track with the
switch on, its own job plus the largest job among its inputs. This applies only
to a track whose own chain has effects that are on or that a control can turn
on. Lane effects alone do not count, because the switch then does nothing. The
increase is at most `(C - 1) / C` of the smaller of the two jobs. If the input
has no effects, nothing is added.

This is a bound from the scheduling model. It has not been measured. Part 2
measures it on the console before the switch reaches a player. During the 10 ms
in which capture passes from one track to another, two track jobs can wait at
once, which the bound does not cover. The measurement includes that case.

**When it is charged.** Whenever the switch is on, whether or not the track is
recording. A take must never be refused, so its cost has to be there already.
When armed and When recording charge the same.
The charge depends on which inputs a track records, so it is worked out again
when a lane's input or the number of lanes changes.

**When it does not fit.** Turning the switch on is refused, with the existing
message. So is adding an effect that no longer fits because a switch is on.
Changing a track's input is not checked against the budget today, and a loaded
session cannot be refused. Question 8 covers both.

**No workers.** The input's job and then the track's run in order on the
callback. This uses the job path, which today only a test can force there. The
budget adds every chain up in that case but leaves out the 300 ns a frame for
each track job, because track chains then run in the first loop. With a switch
on it has to add them. The console measurement includes this case.

## 3. Combinations

| Case | What happens |
|---|---|
| One input feeds several tracks | Only one track captures, so the live input goes through that track only. The others play as today. |
| One track records several inputs | Each input joins at its lane's level and pan, as in playback. |
| Two lanes of a track on the same input | Both are heard, as in playback. The input chain still runs once. |
| Capture moves to another track | The live signal fades out of the first and into the second over 10 ms. |
| One track captures while another is armed on the same input | The live input stays with the capturing track until its take ends. |
| Several tracks armed, set to When armed | One track has the live signal: the selected one, then the lowest number. The other inputs keep their ordinary path until their track captures. |
| Input effects and track effects | Input effects first, then track effects. This is the playback order. |
| Input effects that are recorded | They are in the take's image as today, and are heard once. The track's effects are in neither the image nor the clean take. |
| Mono input | Enters the track on both sides and is placed by the lane's pan. |
| Stereo pair | Two lanes with their pans. A stereo effect on the input keeps its two sides. |
| Instruments | Same path. Their input is already stereo. |
| Pan and level | See question 4. |
| Mute, solo, fade and outputs | See question 5. Starting a capture already unmutes the track, but does not undo a fade-out. |
| Armed, not recording yet | When armed: heard through the track's effects. When recording: the ordinary path, then a 10 ms fade into the track at the first recorded frame. |
| Arming cancelled | The input fades back to its ordinary path over 10 ms. |
| Live input muted, by the player or the tuner | Silent, as today. The mute applies before the track. |
| Track with no effects | The switch does nothing, and the input keeps its ordinary path. |
| Track chain switched off or held | The same: the input keeps its ordinary path. |
| Other inputs | Unaffected. |

## 4. Latency, feedback, recording and export

**Latency.** The path adds none: the input's job, the track's job and the sum
all finish in the same block. The effects add their own. A pitch effect can add
up to about 25 ms (octaver, 1216 samples at 48 kHz). Playing through that is
harder than hearing it on a loop. The figure the app warns from,
`le_max_fx_latency` (`E/engine_snapshot.c:193`), counts lane and input chains
and leaves track chains out. With the switch on it must count the input chain
plus the track chain.

**Feedback.** A microphone near a speaker can howl when a track adds gain, such
as a drive, a compressor or a long reverb. Three things limit it: the switch is
off by default, it does not open an input that Hear it live keeps closed
(question 3), and ending the take takes the input out of the track. The app has
no feedback detection and this plan adds none.

**Performance recording.**

| File | Today | With the switch on |
|---|---|---|
| Master | What was heard | What was heard, track effects included |
| `input-raw-<n>` | The clean input | Unchanged |
| `input-<n>` | The input as heard, after its volume and pan | See question 10 |
| Lane stems | Dry, and wet through the lane's effects | Unchanged |

The lane stems and the rebuilt master do not contain the track's effects today,
and never contain live input (`E/perf_render.c`; command 49 in
`docs/formats/performance-event-log-format.md`). The Live export puts the track
chain on the track's group as Segno plugins
(`packages/daw_export/lib/src/manifest_reader.dart`, `_trackStageDevices`). So
only the captured master holds the live playing through the track's effects. The
switch makes this older limit easier to notice. Rendering track effects into the
stems is separate work.

The event log gains one entry: the frame at which a track's live signal starts
and stops, with its channel. That is a new log version. Without it, a reader
cannot tell which of the two paths the master holds.

## 5. Storage

- One setting per track: Off, When armed or When recording. Default Off.
- Saved with the working setup on the device, beside the track's effects
  (`track_fx_chain.<channel>`), and in the session.
- The session schema goes from 23 to 24, with one conversion step: older
  sessions open with every switch off.
- Loading a session sets every track's switch from the session. A track the
  session does not name goes to off, as with chains today.
- A new session that keeps the setup keeps the switches. Otherwise they are off.
- Clearing a track keeps its switch, as it keeps its effects.
- The setting is stored apart from the chain, so a saved pedalboard placed on
  another track does not change the setting there.

Question 9 covers where it is stored.

## What other loopers do

| Product | Behaviour | Source |
|---|---|---|
| Sheeran Looper X | A Live Signal setting per track. Auto: the live input goes through the track's effects while the track is active. On: always. Effects set to Post are not in the recording. | [HeadRush support](https://support.headrushfx.com/en/support/solutions/articles/69000852182-sheeran-looper-x-audio-routing-and-troubleshooting), [quick start guide](https://www.sweetwater.com/sweetcare/articles/sheeran-looper-x-quickstart-guide/) |
| Loopy Pro | An input can be monitored through a color, which is its track group, using that color's effects. The player turns off direct monitoring so it is not heard twice. | [Loopy Pro wiki](https://wiki.loopypro.com/Monitoring_Through_A_Color) |
| Ableton Live | Monitor is In, Auto or Off per track. Monitored input goes through the track's devices. Auto monitors while the track is armed and stops while it plays clips. | [Live manual](https://www.ableton.com/en/manual/routing-and-i-o/) |
| Logic Pro | An armed track is heard through its plug-ins, and they are not recorded. Auto Input Monitoring limits it to the time of recording. | [Logic manual, 9.1.6](https://help.apple.com/logicpro/mac/9.1.6/en/logicpro/usermanual/chapter_14_section_5.html) |
| Boss RC-505mkII, RC-600 | Separate Input FX and Track FX. A review of the RC-600 says Input FX become part of the loop. | [RC-505mkII](https://www.boss.info/us/products/rc-505mk2/), [RC-600 review](https://www.guitarworld.com/gear/effects-pedals/boss-rc-600-loop-station-review) |

The first four put the live input through the track's own effects, by choice, and
make that an alternative to the direct sound.

Not confirmed:

- Whether Boss Track FX can be heard on the live input. No source found says so.
- What Looper X does while a track is armed, and what its Live Signal does with
  mute and solo.
- Whether any of these products uses one shared instance or two. Ableton and
  Logic describe one device chain per track, which suggests shared.
- That Loopy Pro keeps the loop clean in this setup. Forum replies say so; the
  wiki page does not.
- HeadRush Looperboard. One search found nothing that answers this.
- Singular Sound Aeros and Boomerang. They were not looked into.

## Questions for the owner

The recommended option is listed first. Question 1 is decided. The others are
open.

**1. When does the player start to hear the track's effects?**

Decided by the owner on 2026-12-23: the player chooses per track, from Off
(default), When armed and When recording.

**2. What happens when recording ends?**

- **A. The input returns to its normal sound at once (recommended).** The loop
  is heard through the effects and new playing is not. This is the decision as
  written.
- B. It stays in the track's effects while that track is selected. The player
  can keep playing with that sound, but selecting a track then changes the live
  sound.
- C. A third setting, Always, as on Looper X. The most flexible. It needs a
  rule for two tracks on one input, and a larger budget charge.

**3. What if Hear it live is Never on that input?**

- **A. It stays silent (recommended).** Never keeps its meaning, and the switch
  cannot start feedback by itself. The screen has to say why nothing is heard.
- B. The switch opens the input while recording. One step fewer for the player,
  and a risk with a microphone or an amplifier in the room.

**4. Whose level, pan and outputs apply while recording?**

- **A. The track's (recommended).** The take sounds as it will play back. An
  input sent only to headphones is then heard on the track's outputs during the
  take.
- B. The input's. Headphone routing stays as set, but this needs a second copy
  of the effects and its full cost, and the sound changes at the end of a take.

**5. What if the track cannot be heard: muted, faded out, sent to no enabled
output, or another track is soloed?**

- **A. The input falls back to its normal sound (recommended).** The player
  always hears what they play. A track that is only turned down stays in use,
  and the live input follows its level.
- B. It is silent with the track. More literal, but the player loses their own
  sound during a take.

**6. Do the All tracks effects apply to the live input too?**

- **A. Yes, while it goes through the track (recommended).** Same as playback,
  at no cost.
- B. No. The sound changes at the end of the take when All tracks has effects,
  and it needs a second copy of the track's effects.

**7. How do the loop and the live playing share the effects in an overdub?**

- **A. Together, in one chain (recommended).** No extra cost, and the same sound
  on the next pass. A compressor or drive reacts to both.
- B. A second copy for the live input. The loop does not react to the playing,
  the whole chain is charged twice, and the sound changes on the next pass.

**8. What if a loaded session, or a change of a track's input, does not fit with
the switches on?**

- **A. Ignore the switches first, with a notice (recommended).** All loops keep
  their effects, and the player hears today's live sound. The switches apply
  again when there is room.
- B. Keep the switches and switch chains off in the existing order. The live
  sound is kept, but a loop may lose its effects.

**9. Where does the setting live?**

- **A. Per track, in the session and the working setup (recommended).** It
  comes back with the song, as the track's effects do.
- B. Per track, on the device only. The same in every session, but a session
  sounds different on another device.

**10. What does an input's "as heard" file hold during such a take?**

- **A. The input after its own effects, volume and pan, as today
  (recommended).** The file is complete, and the log says when the track's
  effects were heard on top. The master holds the exact sound.
- B. Silence while it goes through the track. Adding all files together then
  does not double it, but the file has gaps.
- C. An extra file per track with the track's output during takes. It holds the
  exact sound, with the loop mixed in during overdubs. More storage writing
  during a performance.

**11. What is the switch called?**

- **A. "Monitor through track" (recommended).** Loopy Pro's wording for the same
  function, with "track" for "color".
- B. "Live signal", as on Looper X. Shorter, but close to the existing "Hear it
  live".
- C. "Hear track effects live". Plain, though not a name another looper uses.

**12. Can it be changed during a take?**

- **A. Yes, at once, with a 10 ms fade (recommended).** The player can try it
  while playing. The recording is the same either way.
- B. It applies from the next take. Nothing changes under the player, but the
  switch appears not to work.

Answers 4B, 6B or 7B replace the shared chain with a second copy. Part 1 and the
budget rule would then have to be planned again.

## What the drawing must show

The drawing comes before part 4. This section lists its content, not its
layout.

- The setting on a track's board on the Sound page, with its name and its three
  choices: Off, When armed and When recording.
- That a track set to When recording is armed but its effects are not heard yet.
- That another armed track has the live signal.
- That it is active now: the live input is going through this track.
- That it has no effect at present, and why: Hear it live is Never, the track
  has no effects, its chain is off, it cannot be heard (question 5), or there is
  not enough processing left (question 8).
- That the recording stays clean.
- The refusal when there is not enough processing left.
- The delay warning when the effects add noticeable latency.
- A track that records several inputs, where some are set to Never.
- The track's board at its narrowest, and with High contrast.

SEG-197 removes the Pedal assignments button from this area, so the drawing must
not include it.

## Parts

Each part is one pull request and leaves the app working. A player sees nothing
until part 4.

### 1. Engine: the live input through the track chain

A per-track setting (Off, When armed, When recording), Off, with no caller in the
app. The live signal joins the track's pair, the ordinary path is held out, and the fades, the job order, the
job path without workers and the printed-chain drop are added. A track's frames
that run early inside a block (`le_trk_jobs_flush`, 11623) first run the input
chain to the same frame, so that job gets a position of its own. The latency
figure counts the new path. The engine is told which inputs are on While
recording.

Acceptance:

- With the setting Off, output is bit-identical to today's.
- With it on, the clean take and its image are bit-identical to a take made with
  it off.
- A track with a steady effect and a constant input has the same output in the
  last frames of a take as in the loop's playback of it, within rounding.
- A delay started in the take repeats into the loop with no gap.
- The input is never heard twice, and an input on While recording is not heard
  after the take ends.
- The output is the same with 0, 1 and 3 workers, and at block sizes 32 to 256.
- No step at the start, the end, or a handover between tracks, including Stop on
  a first take with a Pre delay.
- When armed: the track's effects are heard from the frame of the arm. When
  recording: the ordinary path is heard until the first recorded frame, and the
  track's effects from it. Both hold for an input on While recording.
- Cancelling an arm returns the input to its ordinary path.
- A tail longer than the loop rings out in full when a rendered copy is ready.
- A capturing track keeps the live signal when another track is armed.

Tests, native: each line above, plus two lanes on one input, a stereo pair, an
instrument, record into overdub, Stop, mute and solo mid-take, tuner mute, a
printed track, Pre and Post effects, a capture trim other than unity with a Post
compressor, both choices through a count-in and a wait for the bar, a cancelled
arm, several armed tracks with mixed choices, a faded-out track, and a track
without effects. The thread sanitizer runs the job tests.

### 2. Budget, repository and storage

The longest-path charge in `fxLoadNs` and `_fxLoadAt`, the setter and its
refusal, the restore rule (question 8), the device setting, session schema 24
and its conversion.

Acceptance:

- No switch on: every charge is unchanged.
- Switch on: the charge matches the formula for 1 to 3 workers, and with none it
  adds the track jobs. With workers it is unchanged when the track or the input
  has no effects, including a track that has only lane effects.
- A change of a track's input that does not fit follows question 8.
- A switch or an effect that does not fit is refused and changes nothing.
- A take is never refused.
- When armed and When recording charge the same.
- Save and load return all three choices. A schema 23 session opens with all off.
- Console measurement: the rigs of the `kFxTrackJobNs` runs with the switch on,
  at 48 kHz / 32, for ten minutes each, with no dropout at a load the rule
  admits, and once with no workers. The constant is corrected if not.

Tests: `fx_cost_test.dart`, the repository's budget and restore tests, the
settings test, the session round trip and the migration test.

### 3. Performance log and export

The log entry, its version, and both format documents. The input file follows
question 10. The Live export's track notes say when the live input was heard
through a track.

Acceptance:

- A capture holds the exact start and stop frames, also when the switch is
  already active as the capture starts.
- Older captures read as before.
- The master matches the engine's output.

Tests: native capture tests, `packages/daw_export` reader tests.

PR #2185 (SEG-199) also adds a log version. Whichever merges second takes the
next number.

### 4. The switch on the Sound page

Built from the approved drawing, one to one, with the design file updated in the
paired pull request.

Acceptance: every state in "What the drawing must show", semantics for screen
readers, and app screenshots in the pull request.

Tests: cubit tests, widget tests per state, screenshot suites.

Parts 2 and 3 depend on 1 and can be made in parallel. Part 4 depends on both
and on the drawing.

## Console test list

1. Guitar into a track with a drive, switch on. The take and the loop sound the
   same.
2. A long delay. It rings from the take into the loop.
3. Record straight into overdub, several passes. No jump in level or tone.
4. Switch off. Everything sounds as before.
5. Hear it live on Never, While recording and Always, each with a take. After
   the take, no moment of the plain input on While recording.
6. One input into two tracks with different effects, recording one after the
   other.
7. A stereo pair and an instrument.
8. Count-in, and waiting for the bar, on When armed and on When recording. Then
   cancel an arm.
9. Mute the track and solo another during a take (question 5).
10. A vocal microphone through a reverb and a compressor with the speakers on.
    Note when it starts to howl, with the switch on and off.
11. An octaver on the track. Is it still playable?
12. Fill the budget, then turn the switch on. It is refused with the message.
13. The heaviest rig that fits, ten minutes, while recording. No dropout.
14. Save, restart, load. Load a session from before the change.
15. Record a performance across a take, export it, and compare the master with
    what was heard.
16. Turn the switch during a take (question 12).
17. Fade a track out, then overdub into it (question 5).

## Risks

- **Waiting jobs.** This is the first job that depends on another. If the
  measured cost exceeds the bound, the rule has to charge more, and fewer rigs
  will fit with the switch on.
- **Headphone routing.** With answer 4A, a player who hears the input only in
  headphones hears it on the track's outputs during a take.
- **Feedback.** The effects of a track raise the gain of an open microphone.
- **Pitch effects.** Their delay is acceptable on a loop and may not be when
  playing live.

## Acceptance

- With the switch on, a take sounds the same while it is played and when it
  loops, apart from the differences this plan names.
- The recording is bit-identical with the switch on and off.
- With every switch off, the app sounds and costs exactly what it does today.
- The owner's answers come before part 1, and the approved drawing before part
  4.
