# Track start and Track stop (SEG-201)

In Sync, a track that is stopped and played again comes back in the middle of
its phrase, because its position follows the song position. A player who goes
from a 9-bar chorus back to a 4-bar verse wants the verse to start from its
bar 1.

## Decisions (owner, 2026-12-13)

1. **Track start**: Aligned or Immediate. Aligned: a Play on a stopped track
   waits for the primary track's next loop top and plays the track from its
   own beginning. Immediate: as before. Aligned is for Play only: an unmute
   stays instant and in place.
2. **Track stop**: Now (as before), End (finish the current pass) or Fade
   (the track's Fade time).
3. **STOP in Tracks mode**: Mute (as before, the default) or Stop. On Stop,
   the STOP pedal stops the selected track and REC/PLAY on a stopped track
   plays it.
4. Actions **Stop track** and **Play track** for external pedals, MIDI and
   Custom.
5. Stopping the primary in Sync, with STOP = Stop, stops everything, and
   REC/PLAY brings it all back.
6. Action **Play all**, on no pedal by default: unmutes every track that has
   audio and starts them, on the loop top when Aligned. In Song and Band it
   brings back the primary and the last section.
7. No "second STOP plays all" setting.

Defaults keep today's behaviour. Track start defaults to Immediate.

## What existed

- `LE_CMD_STOP` and `LE_CMD_PLAY` stop and start one track, at once. A Play
  keeps the track's phase with the loop.
- "Playback: Once" already stops a track at the end of its pass and restarts
  it from its beginning.
- Song and Band already queue one section behind another, with progress.
- A count-in already holds Plays that join it.
- The Rec-mode Stop already waits for an overdub's grid end (#1782).
- A Fade already runs on the sample clock and is logged for the export.
- No setting chose any of this for a track, and the app's STOP in Tracks mode
  mutes.

Track start and Track stop use that machinery. They add the waits, not a
second transport.

## Part 1: engine and repository

`le_engine_play_aligned` and `le_engine_stop_track_when` (now, end, fade, and
whether every track stops too). `le_engine_play` and `le_engine_stop_track`
do what they did.

At most one start or stop waits on a track (`le_track_wait`,
`engine_track_wait.inc`), and one stop of the whole rig beside them:

| Wait | Lands | Then |
| --- | --- | --- |
| Start | the shared loop's next top | the track plays from its beginning |
| End | the end of the track's pass, in its direction and at its speed | stopped |
| Fade | the fade-out reaches silence | stopped, its own Fade back |
| A capture's end | the end record timing gives it | stopped, or the fade begins |

- **A second press.** Stop on a waiting stop stops the track now. Play on a
  waiting stop calls it off; a fade comes back at the same pace. Play, Stop or
  Record on a waiting start calls it off.
- **Where there is no top to wait for.** From a stopped rig, and in Free, an
  Aligned track starts at once from its beginning. From a stopped rig the
  tracks that start with it do the same. Song's sections always started from
  their top. A Band section still follows the section that sounds, and lands
  from its beginning.
- **The loop runs on for a waiting start** even if every other track stops.
- **Captures.** A take or an overdub ends first, on its record-timing grid.
  An overdub stopped with End records to the end of its pass.
- **A stop of the whole rig** (`all`, or the running primary in Sync) names
  no tracks. When it lands, whatever runs stops on that frame, a track started
  meanwhile included. Play or Record on one track calls that track off; on the
  track the stop was asked on, it calls the whole stop off.
- **A stop is never dropped by something else.** It is judged each frame by
  what the tracks do then, so it lands however a capture ends: another
  track's Record, a mute, an Undo or a new record timing.
- **What runs the loop** is one question with one answer on each side of the
  ring: a sounding or recording track, a waiting start, or a Band section due
  at the next top.
- **Stopped alone.** Starting anything on a stopped rig resumes the loops
  that were playing. A track the player had stopped alone before that stays
  stopped until it is played.
- **The track's own Fade** is not the stop's: the snapshot, a session save, a
  Bounce and a Clear read the Fade the player left. After the fade-out the
  engine drops the track's effect tails, which would sound again as the Fade
  returns. A hosted plugin keeps its own tail.
- **What ends a wait**: Clear, Undo to empty, Cut, a mode or primary change,
  a loaded session, an external Start or Stop, a reopened device. Undo of a
  layer, Reverse, Speed, Transpose, solo and a tempo change leave it, and the
  landing follows them.

### Performance log and export

No new log entry and no format change. A waiting Play is logged when it
lands. A stop logs its fade as Fade entries and its Stop when it lands. A
capture armed during a wait hears the same.

### Audio thread

No allocation, no locks. A rig with no wait pays one compare a frame. Effect
tails are dropped for one track a block.

## Part 2: app

- Loop page: Track start, Track stop, STOP in Tracks mode, stored with the
  other loop settings (no session format change).
- STOP and REC/PLAY in Tracks mode, the pedal lights, Stop track, Play track
  and Play all.
- What a waiting or ending track shows on the main screen and the 7-inch
  readout, help texts, refusals.

## Risks

- A STOP that waits can look like a STOP that did nothing: the track must
  show the wait from the press.
- `all` and the primary's stop land on one frame, whichever track carries the
  wait.
- The clock must never read as held between a start and a stop that land on
  the same top, or the rig's stopped loops would all come back.
