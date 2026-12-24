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

The plan sends the live input through the track's own running chain. It adds no
second copy of the effects. The sound of the take and the sound of the loop come
from the same effects, and a delay or reverb that started during the take keeps
ringing into the loop.

On the same day the owner chose when it applies. The setting has three choices
per track:

- **Off** (default). The live input sounds as it does today.
- **When armed.** The live input goes through the track's effects while the
  track is armed or recording. When a take ends and the track is still armed,
  the sound stays. It returns to the input's normal sound when the player
  selects another track or leaves Record mode, unless the track is still
  recording. Custom mode and FX mode keep it when the player came to them from
  Record mode.
- **When recording.** Only from the first recorded frame until the take ends,
  overdubs included.

**Armed**, in this plan, means that the track is selected in Record mode, or in
Custom or FX mode reached from Record mode, or is waiting to start a recording or
an overdub. That a track selected in Record mode counts as armed is the owner's
meaning. The code's `pending` is narrower: it covers only a track waiting for a
bar, a loop top or a sound. **Waiting to start** here means `pending`, or a
count-in that will record or overdub (`pendingLaunch`), and not a track waiting
to play. Record mode is `InteractionMode.record`
(`lib/looper/model/interaction_mode.dart`), and the selected track is
`ControlState.cursor`.

One track is always selected, so in Record mode one track is always armed. With
When armed on that track, the player hears its effects before, during and after
the take.

Below, "the switch is on" means When armed or When recording, and "the live
track" is the one the live input goes through.

This is a plan only. The owner made the decisions below. Three more choices were
made under the owner's instruction to build first and review afterwards, and are
listed apart, to be confirmed in that review.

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
engine (`_reconcileAutoMonitors`, `R/looper_repository.dart:6685`). Here "armed"
is the code's `pending`. A track that is only selected does not open the input,
and from the code neither does a count-in, which is reported separately.

**A take.** A first take stores a clean take, and beside it a stereo image of
the input through the Pre effects of its chain (`E/engine_heard.h`). The input's
Post effects are copied to the loop. So the input's effects are already in what
plays back. An overdub onto a lane that has its own chain records clean and
plays through that lane's chain.

**A track's playback.** The lanes, through their own effects, volume and pan, sum
to one stereo pair. The track chain processes that pair once per frame, then the
track's level, fade, mute and solo apply (`le_trk_job_run`,
`E/engine_process.c:11520`; the same code without jobs, from 11290). The chain
runs on silence too, including while the track records its first take. The All
tracks effects follow and explicitly leave live monitoring out.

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

While a track is the live track:

1. The input's chain runs as today, once.
2. The chain's output takes the capture trim, then the lane's level and pan
   (which already include the input setup's balance and pan), and joins the
   track's stereo pair, ahead of the track chain. These are the levels the take
   plays back at. The input's own live volume and pan do not apply.
3. The input leaves its ordinary path for that time, so it is not heard twice.
4. The track chain, level, fade, mute, solo, outputs and the All tracks effects
   apply as they do to the loop.

Only one track at a time is the live track:

1. **A recording track.** Its setting decides. If it is Off, the inputs it
   records keep their ordinary path, so another track's effects are never heard
   over its take.
2. **Otherwise the selected track**, in Record mode or in Custom or FX mode
   reached from it, if it is on When armed.
3. **Otherwise a track waiting to start** that is on When armed, the lowest
   number first.

The engine already knows which tracks record or wait. It does not know the
selection or the mode, which live in the app. The app sends it one value, the
**armed selection**: the selected track while the mode is Record, or Custom or
FX reached from Record, and none otherwise. It sends it when the selection or the
mode changes, not from the 16 ms poll. The engine applies the order above on
every frame, so the start and end of a take need no message from the app.

**One difference from playback.** Playback applies the trim before the input's
Post effects (`le_heard_input`, `E/engine_heard.c:813`), and the live path after
them. With a trim other than unity, a Post drive or compressor on the input
therefore sounds a little different in the loop. Applying the trim inside the
input's chain would change the input's "as heard" file, which stays as it is
(decision 10), and would step the compressor when the live signal moves.

The recording code does not change. The clean take and its image are captured
before the track chain, so neither can contain the track's effects.

| | Shared chain (chosen) | Second copy for the live input |
|---|---|---|
| Processing | No extra effects | The whole track chain again |
| End of a take | A delay or reverb rings on into the loop | The loop starts with a silent delay and reverb; the copy's tail has to be kept running beside it |
| Selecting another track | The old track's tail rings on in its own chain | The copy has to change its effects, or a copy per track has to run |
| Overdub through a drive or compressor | Loop and live playing are processed together, as the next pass will be | Processed apart, so the sound changes on the next pass |
| Chorus and other moving effects | One position, continuous | Two positions |
| Separate level or outputs for live | Not possible | Possible |

### The end of a take

**When armed, with the track still selected in Record mode.** The live signal
stays in the track, at the same level. The loop joins it in the same chain.
There is no fade and no change of sound.

**When recording, or When armed with the track no longer selected.** The live
signal fades out of the track over the existing 10 ms punch fade (`od_step`,
`E/engine_process.c:12457`) as the loop starts in the same chain. Tails continue.
The input goes back to its Hear it live setting. Always: heard through the
input's own effects. While recording: silent.

**Record, then overdub.** The live signal stays in the track with both choices.

**Record, then Stop.** With When recording, the live signal fades out of the
track, because the take has ended. With When armed on the selected track, Stop
silences the loop but not the live playing (choice B).

Stop in Record mode mutes the track (`_recStop`,
`lib/control/cubit/control_cubit.dart:2462`), and a muted track otherwise sends
the input back to its normal sound (decision 5). So the engine has to tell this
mute from the player's own. The app marks the mute that Stop sends. While that
mark is set and the track is the live track:

- The loop is silenced ahead of the track chain, with the existing mute fade.
  This matters when other tracks play on, because the muted loop then keeps
  running.
- The track's output stays open, so the live signal is heard at the same level.
- Echoes and reverb of the loop that are still in the chain ring out, because the
  loop and the live playing share it.

The mark ends when the track is unmuted, or when the player mutes it in any other
way, which is then an ordinary mute. When the track stops being the live track,
it closes as a muted track does today. If the player selects it again while the
mark is set, the live signal goes through it again. The mark is not saved: after
a session load or a restart the track is an ordinary muted track.

At a Stop, Pre effects lose their tails and Post effects ring out (from 10340).
A first take has nothing sounding then, so the tails are cleared on the first
stopped frame. If the live signal leaves the track, the clear waits for its fade,
or it clicks. If the live signal stays, the tails cannot be cleared, so a Pre
delay rings out. This happens only on the live track. The same holds for stops
that do not mute: Stop in FX mode, and the end of a track set to play once.

### When the selection or the mode changes

This applies to When armed while nothing is recording. If a track is recording,
it stays the live track until its take ends, and the change follows then.

- **Another track is selected.** The live signal fades out of the old track and
  into the new one over 10 ms. The old track's delay and reverb ring out in its
  own chain, which runs on silence anyway, also when that track is stopped or
  empty. The new track's effects start with whatever its loop left in them.
- **The new track is Off or on When recording.** The input returns to its
  ordinary path over 10 ms.
- **Record mode changes to any mode but Custom and FX.** The same. Rec/Play still
  records from most of these modes, and the recording track is then the live
  track.
- **Record mode returns.** The selected track is the live track again.
- **A take handed to another track** by pressing its pedal: the new recording
  track is the live track from its first frame, and the selection follows.

### Custom and FX mode

The effects stay on in FX mode when the player came to it from Record mode, so a
player can switch the track's effects and hear them on the live input (decision
15). They also stay on in Custom mode entered from Record mode, and from Custom
to FX and back (choice A). Entered from any other mode, both keep the input's
normal sound.

Choice A is needed because, with the pedals as they come, no route goes straight
from Record to FX. MODE opens Mute, and its Hold opens Custom, where the first
track pedal opens FX.

**How the app knows.** `setMode` is the only way in. The app keeps one value of
its own, "reached from Record":

- Set when Custom or FX is entered from Record.
- Kept on a change between Custom and FX, and while Sessions is open over them.
- Cleared when any other mode is entered, Record included.

The existing `_fxReturn` (`lib/control/cubit/control_cubit.dart:2155`) cannot be
used for this: a change of the pedal setup resets it to Record while FX mode may
still be open (2034).

**Ways in.** The MODE pedal, as the player has set it; a Custom pedal; an
external or MIDI control with a mode action; and the mode chip's cycle (the M
key). The cycle goes Record, Mute, FX, Custom, so it reaches FX and Custom with
the normal sound. Opening the Sound page does not change the mode, so it changes
nothing here.

**Going back.** From Custom or FX to Record the armed selection stays the same,
so the app sends nothing and the sound is not interrupted. The same holds on the
way in and between Custom and FX. Leaving for any other mode returns the input to
its normal sound. Opening Sessions from Custom or FX reached from
Record keeps the armed selection, also while Sessions is open.

**Waiting and recording tracks.** Entering Custom mode cancels and ends nothing.
Entering FX mode cancels every waiting recording and ends a running first
recording, unless that recording sets the length of the loop (2147 to 2166). An
overdub continues. Afterwards the order above applies:

- The selected track is on When armed: the sound does not change, whether its
  wait was cancelled or its take ended.
- Only a waiting track that is not selected had the live signal: the input
  returns to its normal sound.
- The take that ended was on When recording: the input returns to its normal
  sound.
- If the app cannot cancel a wait, it stays in the mode it was in, and nothing
  changes.

**Selection.** The track pedals switch track chains in FX mode and do not select.
A digit key and an assigned Select track control do, and the live signal then
follows the selection as in Record mode. In Custom mode, pedals assigned to
select a track do the same.

**Switching the live track's chain off** gives the input its ordinary path, and
switching it on brings the live signal back, each over 10 ms. The ordinary path
has the input's own level, pan and outputs, so these can change with it.

**Stop** stops every track in FX mode and mutes none. The live signal stays. A
Custom pedal that runs the Record mode Stop follows choice B when the player
entered Custom from Record.

**A session load** does not change the mode or the selection. The effects stay on
in Custom and FX mode if they were, with the loaded track's setting and effects.

### An input on While recording

Hear it live still decides whether an input is heard at all. While recording
opens an input only for a track that is waiting on `pending` or recording, and
not during a count-in. This plan keeps that meaning (decision 13). So with When
armed the input stays silent while the track is only selected, and goes silent
again when the take ends, even though the track is still armed. For such an
input, When armed adds only the wait before a take. A player who chooses When
armed may expect to hear the effects at once and hear nothing, so the screen says
that Always is needed (decision 13).

The app opens and closes such an input up to one poll (16 ms) after the engine
starts or ends the take, and that gate has no fade. The first note would lose its
attack, and the input would be heard for a moment after the take. The engine
therefore needs to know that the input is on While recording. For a track with
the switch on, it opens the input itself on the frame the track starts to wait on
`pending` or to record, and closes it when that ends, both with the 10 ms fade.
Tracks with the switch off keep today's gate.

### During overdub

The loop already plays through the chain, and the live signal joins it. A
compressor reacts to both together. This is what the next pass sounds like.

With When armed on the selected track, the live signal is already in the chain
when the overdub starts and stays after it ends, so nothing changes at either
point. With When recording it fades in and out over 10 ms.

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

With When armed, the live track plays its live chain for as long as it stays
selected, and never uses its copy. Selecting a playing track makes it leave the
copy, and the bypassed Pre effects start again without the loop's tail in them.
At the start of an overdub this already happens. Now it can happen on a
selection, so a loop with a long Pre delay may lose some echoes for a moment. If
the input is closed, nothing joins and the track keeps its copy.

## 2. Processing cost

**Effects.** No effect runs that does not run today, so the sum does not change.

**Waiting.** The live track's job needs the output of its inputs' jobs. It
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
in which the live signal passes from one track to another, two track jobs can
wait at once, which the bound does not cover. With When armed this happens at
every selection between two such tracks. The measurement includes that case.

With When armed the wait lasts for as long as the player stays in Record mode, or
in Custom or FX mode reached from it, not only during a take. The charge does not
change, because it is already made all the time. The live track also runs its
live chain instead of its rendered copy. The budget charges the live chain in
both cases, but the real load is higher for longer, so the measurement runs with
a live track throughout.

**When it is charged.** Whenever the switch is on, whether or not the track is
recording. A take must never be refused, so its cost has to be there already.
When armed and When recording charge the same.
The charge depends on which inputs a track records, so it is worked out again
when a lane's input or the number of lanes changes.

**When it does not fit.** Turning the switch on is refused, with the existing
message. So is adding an effect that no longer fits because a switch is on.
Changing a track's input is not checked against the budget today, and a loaded
session cannot be refused. The same is true when the audio device starts with
another rate, a smaller buffer or fewer workers, and when a control assignment
adds to the charge. `_fitRig` handles all of these, so its first step, whatever
called it, is to ignore the switches, with a notice, until there is room
(decision 8 and choice C). Only then does it switch chains off.

**A take's own check.** When a take starts, the app checks whether the input's
Post effects fit on the loop, and otherwise prints them into the take
(`_takeChargeFits`, `R/looper_repository.dart:4315`). The switch's charge is left
out of that check, or the switch would change what is recorded. If the take then
leaves no room for the switch, the switch is ignored, with the notice.

**No workers.** The input's job and then the track's run in order on the
callback. This uses the job path, which today only a test can force there. The
budget adds every chain up in that case but leaves out the 300 ns a frame for
each track job, because track chains then run in the first loop. With a switch
on it has to add them. The console measurement includes this case.

## 3. Combinations

| Case | What happens |
|---|---|
| One input feeds several tracks | The live input goes through the live track only. The others play as today. |
| One track records several inputs | Each input joins at its lane's level and pan, as in playback. |
| Two lanes of a track on the same input | Both are heard, as in playback. The input chain still runs once. |
| The live track changes | The live signal fades out of the first and into the second over 10 ms. |
| One track records while another is selected | The live input stays with the recording track until its take ends, then goes to the selected one. |
| A track that is Off records while a When armed track is selected | The recorded inputs keep their ordinary path until the take ends. |
| A track waits to start and another is selected | The selected one, if it is on When armed. Otherwise the waiting one. |
| The selected track is empty, or stopped and not muted | The same as when it plays: its effects are heard on the live input. |
| The selected track was stopped with Stop in Record mode | On When armed: the loop is silent, and the live input is still heard through its effects (choice B). |
| Inputs the live track does not record | They keep their ordinary path. |
| Input effects and track effects | Input effects first, then track effects. This is the playback order. |
| Input effects that are recorded | They are in the take's image as today, and are heard once. The track's effects are in neither the image nor the clean take. |
| Mono input | Enters the track on both sides and is placed by the lane's pan. |
| Stereo pair | Two lanes with their pans. A stereo effect on the input keeps its two sides. |
| Instruments | Same path. Their input is already stereo. |
| Pan, level and outputs | The track's, for as long as it is the live track (decision 4). |
| Track muted other than by Stop in Record mode, soloed away, faded out, or sent to no enabled output | The input falls back to its ordinary path over 10 ms (decision 5). Starting a capture already unmutes the track, but does not undo a fade-out. |
| Waiting to start, on When recording | The ordinary path, then a 10 ms fade into the track at the first recorded frame. |
| A wait cancelled | A selected track on When armed: no change. Otherwise the input fades back to its ordinary path over 10 ms. |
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
(decision 3), and the input leaves the track when the take ends (When recording)
or when the track is no longer armed (When armed). With When armed and Hear it
live on Always, the input is open through the effects for as long as the track is
selected in Record mode, or in Custom or FX mode reached from it, not only during
takes and also after a Stop. Selecting a track with a drive can then start a howl
with nothing recording. The app has no feedback detection and this plan adds
none.

**Performance recording.**

| File | Today | With the switch on |
|---|---|---|
| Master | What was heard | What was heard, track effects included |
| `input-raw-<n>` | The clean input | Unchanged |
| `input-<n>` | The input as heard, after its volume and pan | The same. The log says when the track's effects were heard on top (decision 10) |
| Lane stems | Dry, and wet through the lane's effects | Unchanged |

The lane stems and the rebuilt master do not contain the track's effects today,
and never contain live input (`E/perf_render.c`; command 49 in
`docs/formats/performance-event-log-format.md`). The Live export puts the track
chain on the track's group as Segno plugins
(`packages/daw_export/lib/src/manifest_reader.dart`, `_trackStageDevices`). So
only the captured master holds the live playing through the track's effects. The
switch makes this older limit easier to notice. Rendering track effects into the
stems is separate work.

The event log gains one entry: the live track, or none, at the frame it changes,
and once when a performance recording starts. With When armed it changes with
the selection and the mode, not only with takes, so a reader cannot work it out
from the takes. The entry gives the track and the inputs that go through it.
That is a new log version. Without it, a reader cannot tell which path the
master holds.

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
- The selection and the mode are not in the session, nor is how Custom or FX mode
  was reached, nor whether Stop made a mute. The live track is worked out from
  the ones in force after a load or a start.
- A load changes effects and settings together. The live signal fades out before
  the change and joins the live track after it.
- Starting in Record mode with When armed on the selected track gives its sound
  at once, if the input is on Always.
- The setting is stored apart from the chain, so a saved pedalboard placed on
  another track does not change the setting there.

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

## Decisions

The owner made all of these on 2026-12-23.

1. **When the effects are heard.** The player chooses per track: Off (default),
   When armed or When recording. A track selected in Record mode counts as armed.
2. **When recording ends.** When armed: the sound stays while the track is armed.
   When recording: the input returns to its normal sound.
3. **Hear it live on Never.** The input stays silent. The switch never opens an
   input. The screen says why nothing is heard.
4. **Level, pan and outputs.** The track's. The owner confirmed this knowing that
   with When armed the selected track's level, pan and outputs shape the live
   sound the whole time it is selected, not only during a take. An input sent
   only to headphones is heard on the track's outputs for that time.
5. **A track that cannot be heard** (muted, faded out, sent to no enabled output,
   or another track is soloed). The input falls back to its normal sound. A track
   that is only turned down stays in use, and the live input follows its level.
6. **All tracks effects.** They apply to the live input while it goes through the
   track.
7. **Overdubs.** The loop and the live playing go through one chain together.
8. **Not enough processing** after a session load or a change of a track's input.
   The switches are ignored first, with a notice, and apply again when there is
   room. Loops keep their effects.
9. **Storage.** Per track, in the session and the working setup.
10. **The input's "as heard" performance file.** The input after its own effects,
    volume and pan, as today. The log says when the track's effects were heard on
    top. The master holds the exact sound.
11. **Name.** "Monitor through track".
12. **Changing it during a take.** It applies at once, with a 10 ms fade.
13. **An input on While recording, with a track that is only selected.** The
    input stays closed. While recording keeps its meaning, and the screen says
    that Always is needed.
14. **One track waits to start and another is selected.** The selected track's
    effects are heard if it is on When armed, otherwise the waiting track's.
15. **FX mode.** The effects stay on when the player came from Record mode.
    Entered from any other mode, FX mode keeps the input's normal sound. Every
    other mode returns the live sound to normal, unless the track is still
    recording. Going back from FX to Record does not interrupt the sound.

## Chosen under build-first, to be confirmed in the owner's review

On 2026-12-23 the owner said: "Just build everything, then review it with me."
The owner did not make these three choices. The plan and the parts follow them,
and the owner's review can change them.

- **A. Custom mode.** The effects also stay on in Custom mode when it was entered
  from Record mode, and from Custom to FX and back. This narrows decision 15,
  which returns every other mode to the normal sound. Without it, decision 15 has
  no effect with the default pedals. Not taken: only in FX mode when it is
  entered directly from Record.
- **B. Stop in Record mode.** With When armed, Stop silences the loop but not the
  live playing. This is an exception to decision 5, because Stop mutes the track.
  The live sound stays the same through record, play and stop. Not taken: the
  normal sound after each Stop, until the next Rec/Play. The owner extended it on
  2026-12-24 to Stop on a Custom pedal, when Custom was entered from Record.
- **C. Not enough processing.** Decision 8 names a session load and a change of a
  track's input. It now covers every case that cannot be refused, such as an
  audio device that starts with a smaller buffer, or a new control assignment.
  Not taken: in those cases, switching off effects on loops first, as today.

## What the switch must show

There is no drawing of the switch. Part 4 builds it in the style of the approved
boards, and the owner reviews it before it merges. This section lists its
content, not its layout.

- The setting on a track's board on the Sound page, with its name, "Monitor
  through track", and its three choices: Off, When armed and When recording.
- That a track on When recording is selected or waiting, but its effects are not
  heard yet.
- That the live input goes through another track.
- That it is active now: the live input is going through this track.
- That it has no effect at present, and why: Hear it live is Never, it is While
  recording and no take has started, so Always is needed (decision 13), the mode
  is not Record, nor Custom or FX reached from it, the track has no effects, its
  chain is off, it cannot be heard (decision 5), or there is not enough
  processing left (decision 8).
- That the recording stays clean.
- The refusal when there is not enough processing left, and the notice when a
  session load, a change of input or another cause turned the switches off
  (decision 8, choice C).
- In FX mode, whether the live input goes through the selected track.
- After a Stop in Record mode: the loop is silent and the live input is still
  heard through the track.
- The delay warning when the effects add noticeable latency.
- A track that records several inputs, where some are set to Never.
- The track's board at its narrowest, and with High contrast.

SEG-197 removes the Pedal assignments button from this area, so the switch is laid
out without it.

## Parts

Each part is one pull request and leaves the app working. A player sees nothing
until part 4.

### 1. Engine: the live input through the track chain

A per-track setting (Off, When armed, When recording), Off, and the armed
selection, none, both with no caller in the app. The engine knows nothing of
modes, so Custom and FX mode need nothing here. A lane's mute gains a mark for a
Stop in Record mode, also with no caller yet. The engine works
out the live track on every frame. The live signal joins that track's pair, the
ordinary path is held out, and the fades, the job order, the job path without
workers and the printed-chain drop are added. A track's frames that run early
inside a block (`le_trk_jobs_flush`, 11623) first run the input chain to the same
frame, so that job gets a position of its own. The latency figure counts the new
path. The engine is told which inputs are on While recording.

Acceptance:

- With the setting Off, output is bit-identical to today's.
- With it on, the clean take and its image are bit-identical to a take made with
  it off.
- A track with a steady effect and a constant input has the same output in the
  last frames of a take as in the loop's playback of it, within rounding, at
  unity trim. With another trim this holds for input effects that are linear.
- A delay started in the take repeats into the loop with no gap.
- The input is never heard twice, and an input on While recording is not heard
  after the take ends.
- The output is the same with 0, 1 and 3 workers, and at block sizes 32 to 256.
- No step at the start, the end, or a handover between tracks, including Stop on
  a first take with a Pre delay.
- When armed: the track's effects are heard while it is the armed selection,
  with no change of level or tone at the start or end of a take or an overdub.
- When recording: they are heard from the first recorded frame to the last, and
  the ordinary path before and after.
- A new selection moves the live signal in 10 ms, and the old track's tail rings
  out in full.
- With the switch on, an input on While recording is silent while the track is
  only selected and during a count-in, opens on the frame the track starts to
  wait on `pending` or to record, and closes when that ends.
- During a take, a change of the armed selection changes nothing until it ends.
- Sending the same armed selection again changes nothing.
- When armed, after a Stop with the mark: the loop is silent, the live signal has
  the same level and effects as before, and there is no step, both when the track
  stops and when it runs on because others play. Rec/Play brings the loop back
  with no change of the live signal.
- A marked track that is no longer the live track is silent, as a muted track is
  today. An ordinary mute of a marked track sends the input to its ordinary path.
- Switching the live track's chain off and on, and muting it without the mark,
  fading or soloing it away, moves the input to its ordinary path and back
  without a step.
- A tail longer than the loop rings out in full when a rendered copy is ready.
- A recording track on Off keeps its inputs on their ordinary path when another
  track is selected.

Tests, native: each line above, plus two lanes on one input, a stereo pair, an
instrument, record into overdub, Stop, mute and solo mid-take, tuner mute, a
printed track, Pre and Post effects, a capture trim other than unity with a Post
compressor, both choices through a count-in and a wait for the bar, a cancelled
wait, every place in the live track order with mixed choices, a selection of an
empty, a stopped and a playing track, a selection every few blocks, a selection
during a take, Stop with a marked mute, an ordinary mute and none, Clear on the
live track, a faded-out track, and a track without effects. The thread sanitizer
runs the job tests.

### 2. Budget, repository and storage

The longest-path charge in `fxLoadNs` and `_fxLoadAt`, the setter and its
refusal, the restore rule (decision 8 and choice C), the device setting, session
schema 25 and its conversion (24 is the tracks' names, #2235). The app works out the armed selection, with its own
record of how Custom and FX mode were reached, and sends it when it changes and
again after the engine restarts. It also sends the input's balance and pan to the
lanes of a track with no take, through the existing mix command, when the track
gets the setting and when either changes. Without that the engine learns them
when the take starts, and the live signal moves to them there, over 10 ms.

Acceptance:

- No switch on: every charge is unchanged.
- Switch on: the charge matches the formula for 1 to 3 workers, and with none it
  adds the track jobs. With workers it is unchanged when the track or the input
  has no effects, including a track that has only lane effects.
- A change of a track's input that does not fit follows decision 8. A device
  start with another rate, buffer or worker count, and a new control assignment,
  do the same (choice C): no chain is switched off while ignoring the switches is
  enough.
- On a nearly full rig, a take prints the same effects with the switch on and
  off.
- A switch or an effect that does not fit is refused and changes nothing.
- A take is never refused.
- When armed and When recording charge the same.
- When armed, an input with a balance or a pan, and a stereo pair, sound the same
  before a take's first frame and after it.
- The engine is told of every change of the armed selection, once each.
- Record to Custom, Record to FX, Custom to FX, and each way back send nothing.
  Every other mode sends none, and so do Custom and FX reached from any of them.
- Stop in Record mode, and in Custom reached from Record, sends its mute with the
  mark. No other mute has it.
- A change of the pedal setup in Custom or FX mode does not change the armed
  selection.
- Entering FX mode with a wait or a first recording on the selected track, on
  When armed, leaves the armed selection as it is.
- A selection made in Custom or FX mode is sent only if the mode was reached from
  Record.
- After a load or a restart, the live track follows the current selection and
  mode.
- Save and load return all three choices. A schema 23 session opens with all off.
- Console measurement: the rigs of the `kFxTrackJobNs` runs with the switch on,
  at 48 kHz / 32, on When armed with a live track throughout and the selection
  changing every few seconds, for ten minutes each, with no dropout at a load the
  rule admits, and once with no workers. The constant is corrected if not.

Tests: `fx_cost_test.dart`, the repository's budget and restore tests, the
settings test, the session round trip, the migration test, and the control tests
for selection and every mode, with every way into and out of Custom and FX mode:
MODE, a Custom pedal, an external control, the cycle, and a session load in
Custom and FX mode.

### 3. Performance log and export

The log entry, its version, and both format documents. The input file follows
decision 10. The Live export's track notes say when the live input was heard
through a track.

Acceptance:

- A capture holds the live track at its start and every change of it at the exact
  frame, including changes from a selection or a mode with no take.
- Older captures read as before.
- The master matches the engine's output.

Tests: native capture tests, `packages/daw_export` reader tests.

The entry is `LE_PLOG_LIVE_TRACK` (337) in log version 28. A capture that starts
with every input on its ordinary path logs none at its start, and from version 28
on that is what a missing entry means.

### 4. The switch on the Sound page

Built in the style of the approved boards and the built screens, with no drawing
first. The pull request says at the top that it is a new look for the owner's
review and must not merge before it. It lists each choice made with the option
not taken, shows a real screenshot of every state, and lists what the design file
owes. The design file is updated after the review.

Acceptance: every state in "What the switch must show", semantics for screen
readers, and app screenshots in the pull request.

Tests: cubit tests, widget tests per state, screenshot suites.

Parts 2 and 3 depend on 1 and can be made in parallel. Part 4 depends on
both, and waits for the owner's review before it merges.

## Console test list

1. Guitar into a track with a drive, switch on. The take and the loop sound the
   same.
2. A long delay. It rings from the take into the loop.
3. Record straight into overdub, several passes. No jump in level or tone.
4. Switch off. Everything sounds as before.
5. Hear it live on Never, While recording and Always, each with a take, on both
   choices. On While recording: silent before and after the take, with the first
   note complete.
6. One input into two tracks with different effects, recording one after the
   other.
7. A stereo pair and an instrument.
8. Count-in, and waiting for the bar, on When armed and on When recording. Then
   cancel the wait. Then select another track while one waits (decision 14).
9. Mute the track and solo another during a take (decision 5).
10. A vocal microphone through a reverb and a compressor with the speakers on.
    Note when it starts to howl, with the switch on and off.
11. An octaver on the track. Is it still playable?
12. Fill the budget, then turn the switch on. It is refused with the message.
13. The heaviest rig that fits, ten minutes, while recording. No dropout.
14. Save, restart, load. Load a session from before the change.
15. Record a performance across a take, export it, and compare the master with
    what was heard.
16. Turn the switch during a take (decision 12).
17. Fade a track out, then overdub into it (decision 5).
18. When armed: play before, during and after a take, and into and out of an
    overdub. The sound does not change.
19. When armed on two tracks with different effects: change the selection while
    holding a chord, slowly and fast. No click, and the first track's reverb
    rings out.
20. Select a playing track with a long Pre delay. Listen for lost echoes in its
    loop.
21. Leave Record mode for Mute, Mixer and Tuner, and return, both idle
    and during a take. The sound returns to normal, and comes back.
22. When armed with a Pre delay: Stop in Record mode while playing, once with
    this track alone and once with another track playing on. The loop goes silent
    and the live sound does not change. Then Rec/Play. Then Stop in FX mode, and
    listen to the tail (choice B).
23. Load a session and restart with When armed on the selected track.
24. Assign FX to MODE. Hold a chord and go from Record to FX and back. The sound
    does not change. In FX mode, switch the track's effects while playing.
25. With the pedals as they come, hold a chord and go from Record to Custom, to
    FX, and back the same way. The sound does not change (choice A). Then reach
    FX through Mute with the mode chip. The normal sound is heard.
26. Enter FX mode from Record with a take waiting, during a first recording, and
    during an overdub.
27. Select another track in FX mode with an external control.
28. After a Stop in Record mode, mute the track in Mute mode and return to
    Record. The normal sound is heard.
29. Choose a smaller buffer on a nearly full rig with the switch on. The switch
    is ignored with a notice, and the loops keep their effects (choice C).

## Risks

- **Waiting jobs.** This is the first job that depends on another. If the
  measured cost exceeds the bound, the rule has to charge more, and fewer rigs
  will fit with the switch on.
- **Headphone routing.** A player who hears the input only in headphones hears it
  on the track's outputs while that track is the live track (decision 4).
- **Feedback.** The effects of a track raise the gain of an open microphone. With
  When armed this can happen on a selection alone, and a Stop in Record mode does
  not end it.
- **Sound that follows the selection.** Leaving Record mode or selecting another
  track to check it changes the live sound in the middle of playing. This is what
  the setting means, but it should be tried on stage.
- **Echoes lost on selection.** See "Printed chains".
- **Pitch effects.** Their delay is acceptable on a loop and may not be when
  playing live.

## Acceptance

- With the switch on, a take sounds the same while it is played and when it
  loops, apart from the differences this plan names.
- The recording is bit-identical with the switch on and off.
- With every switch off, the app sounds and costs exactly what it does today.
- The owner confirms or changes choices A to C in the review, and part 4 does not
  merge before it.
