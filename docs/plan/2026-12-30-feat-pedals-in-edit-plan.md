---
title: "feat: change a recorded track's pedals in Edit"
type: feat
date: 2026-12-30
issue: SEG-349
status: drawing approved by the owner 2026-12-30
---

## Change a recorded track's pedals in Edit

## Overview

In the companion app's Edit section a track gets a **Pedals** button. It opens
the board from the Sounds section with the pedals the track was recorded with.
The player switches them, turns their knobs, moves, adds and removes them. A
moment later the track sounds that way, and the song is sent that way.

The console makes the new sound out of the take, with its own effects, and the
tablet fetches it. So it sounds as the console does, and there is no second copy
of the effects.

Approved drawing: <https://claude.ai/artifact/Cant1FcHRW3mrkF2K6rDCV>.

## The owner's examples

1. I open a take in Edit, touch a track and then Pedals: I see the pedals it was
   recorded with, set as they were.
2. I change a pedal: a moment later the track sounds that way, in time.
3. I touch "As played": the original is back.
4. I send the song: it goes out with the changed pedals.
5. The console is off: the pedals say so, and earlier changes still play.

**Must not change:** the take on the console, the console's own sounds, and what
plays while a new sound is made.

## What was found first: whole-track pedals are missing in Edit (SEG-362)

A track has two places for pedals: on what one input recorded (a lane's chain),
and on the whole track (the Track stage chain). The stems hold the first only,
on purpose, because the Live set puts the second on a group track. Edit plays
the stems, so it leaves the whole-track pedals out. Presses of those pedals are
not in `events.log` at all.

The owner's December takes have whole-track pedals on most tracks. A board that
shows them while Edit does not play them would be wrong, so SEG-362 comes first.

A take from before SEG-362 plays its whole-track pedals as they were set when
the recording started. The take holds nothing more. Its stems are already
rendered without them, and rendering them all again would block Record, so the
missing track is remade like a changed one, with the take's own pedals, when the
take is opened in Edit.

## How it works

```text
tablet                                console
Pedals opened      -- GET pedals -->   reads the take and its log
                   <- board, knobs, foot presses
pedal changed      -- POST pedals -->  the same board, as it is now described
(quiet for 0.5 s)  -- GET sound  -->   remakes the track, from start to end
                   <- how far it is
                   -- GET pieces, the one being heard first -->
each piece that is here plays in place of the old sound
```

### One file for each track

The render writes `stems/heard/track<c>.wav` for a track with whole-track
pedals: stereo, the lanes at their pans through the Track stage chain, with the
track's gain, fades, mute and solo. A remade track is the same file with other
chains. Without other chains it is the same render, sample for sample.

### How fast

The console rendered a 3 min 12 s take with 18 stems and as many dry ones in 30
seconds (2026-12-30), so one track takes a few seconds. It is made from start to
end in one go: effects ring on, so a part made alone would not be the same. Only
the download goes by what is being heard.

### In pieces

The tablet stores a remade sound as pieces of 20 seconds, each a WAV file of its
own, written under another name and renamed when it is whole. So a piece is there
or it is not: no file is played while it is written, nothing has to remember
which parts came, and Send can tell at once whether a sound is complete. The
console renders one file and answers with the frames of the piece that is asked
for, once they are rendered.

### One queue on the console

Remakes wait in one queue, one at a time. A newer request takes the place of an
older one only for the same device, take and track, so two tablets, or two
changed tracks, never stop each other. Asking how far a sound is never stops one.

The remake is made like the listening copies (`listening_copies.dart`): `arm`
tells it to stop and does not wait for it, and renaming or deleting a take waits
until it has let go of the take's files. It looks for a stop while it loads, not
only between blocks. It does not make Record busy.

### Foot presses and moved knobs

The console reads which pedals the track had, and what changed during the take:
switches and knobs, each at its frame. The new sound keeps them, except for a
switch or a knob that the player sets by hand in Edit. That one then stands
still for the whole track. Undo and "As played" bring its changes back.

When the pedals themselves were exchanged during the take, the board shows the
set that sounded longest, and a change puts that set on the whole track.

## Situations

| Situation | What happens |
|---|---|
| Nothing changed | The original files play. Nothing is made |
| Changed back to how it was | The same: the original files |
| Another change while a sound is made | That track's render stops and starts with the newest one |
| Two tracks changed, or two tablets | They wait in the queue; none stops another |
| Undo to an earlier change | That sound is still on the tablet for as long as Edit is open, and plays at once |
| The console records | "Waits while Segno records". Record always wins: it stops a remake at once, and the tablet asks again afterwards |
| The console finishes a take's stems | The remake waits for it |
| The console plays loops | The remake runs, as the stems of a take do |
| The console goes away | The board locks with "Connect to Segno to change the pedals". Sounds that are here still play. What was on its way is asked for again on the next connection |
| The console restarts, or removed an old sound | It answers "not known": the tablet sends the pedals again, once |
| The render fails | The old sound stays, and a notice says that the new one could not be made. It is asked for again at the next change |
| Send while a sound is not complete | Send fetches the rest first and shows it as part of its progress. Without the console it says that the new pedals need Segno, and sends nothing. It never mixes old and new sound |
| Send from the Takes page, Edit closed | The same: the check is in what both use |
| Listening on the Takes page | Its reader takes the same files as Send, so what is heard is what is sent |
| The take was deleted on the console, or its drive is out | The board locks the same way |
| Another person records with other sounds on the console | No effect: the pedals come from the take |
| Inputs that sounded clean while recorded with effects ("heard" recording) | While the pedals in front of the loop are as they were, the recorded sound of them stays. Changed, the clean recording runs through the new ones |
| A muted square that is brought in | From the dry stems, as today. Once the pedals are changed, through them: a second sound of the track, made without its mutes, and only when the edit has such a square |
| A hosted plugin among the pedals | It is shown and cannot be switched, as the render cannot run it. It was not in the stems either |
| No room on Segno | As the listening copies: a remake starts only when the disk keeps what a recording needs. Otherwise a notice says so |
| No room on the tablet | The notice that muted squares have today; the old sound stays |
| Edit closed while a sound comes | What is here stays; the rest is asked for when the take is opened again |
| An edit saved by an older app | Its version is not read, as today's rule for edits says |
| A take got only to listen to | No Edit, as today |

## Where files are

- Console: `remade/` in the app's cache folder on internal storage, never in the
  take and never on a USB drive. The oldest are removed above 2 GB, never one
  that is being made or fetched, and never the only one. A take's sounds go when
  it is deleted, and all of them at the start of the app.
- Tablet: `remade/` in the take's folder. When the take is opened, the files that
  its edit does not use are removed.

## Messages

| Route | Answers |
|---|---|
| `GET /takes/<id>/pedals` | For each track: its board and knobs in the shape of the Sounds section, and its foot presses |
| `POST /takes/<id>/pedals/<track>` | The pedals the player wants, by slot: which, in what order, on, and what each knob is set to. The answer is the board described the same way, and the name of its sound: a digest of the pedals and of how the take is rendered |
| `GET /takes/<id>/remade/<track>/<name>` | Queues the sound when it is not there. Waiting, or how many frames are ready and of how many, or failed, or no room |
| `GET /takes/<id>/remade/<track>/<name>/<piece>` | The frames of that piece as raw stereo samples, once they are ready |

The answers tell apart "no such take", "sound not known" and "failed". A remade
piece does not end the device's download of a take, nor the other way round, and
the tablet asks for one at a time. The pedals request has a limit of its own,
64 KB instead of 4: a board can hold 64 pedals.

The first two change nothing on the console. A track is its looper channel, or
`input-<n>` for one played live.

## Parts

Each part is one pull request and leaves `master` working.

### Part 1: a take stores what whole-track pedals did, and the render plays it (SEG-362, engine)

- Every change of a Track stage chain is logged under the codes of a lane's chain
  with lane -1: type, count, parameter, switch, chain switch, and entries of a
  recipe. Log version 30.
- `stems/heard/track<c>.wav` for each track with a Track stage chain at arm or in
  the log, and `"tracks"` in `stems/stems.json`.
- Proof: a take played live with every kind of change to that chain, compared
  with the stem.

### Part 2: Edit plays it (SEG-362, console and app)

- The console lends the new files. Edit and the Takes page play them, draw their
  picture and send them, with one rule for which file a track uses. The pans are
  already in them. Dry squares stay on the lanes.
- Files: `performance_repository`, `takes_repository`, `edit_repository`.

### Part 3: the engine remakes one track (SEG-349)

- `le_perf_remake_begin(engine, take, spec, out)`, with poll and cancel, in a slot
  of its own beside the stem render. `spec` is JSON: the channel, each lane's
  chain and the Track stage chain in the manifest's own shape, and the switches
  and knobs that move, by frame and slot. The logged changes of the pedals are
  then left out; everything else of the log stays, but for the mutes when the
  spec says so.
- Proof: a spec that says what the take says gives the same file, byte for byte.
- Files: `perf_render.c`, `segno_engine_api.h`, the Dart engine.

### Part 4: the console reads a take's pedals and serves the sound (SEG-349)

- `daw_export` reads which pedals a track had and what moved. The disarm snapshot
  gets the chains as they were seen in the take, so that pedals recorded after
  the start have their names and looks. Without them a pedal gets the plain look
  of its kind.
- `performance_repository` makes and keeps remade sounds, in a queue of its own
  beside `ListeningCopies`.
- The routes above, in `companion_protocol`, `companion_server_client` and
  `lib/companion/application/take_boards.dart`.

### Part 5: the app fetches a remade track (SEG-349)

- `console_link_client` with the pretend console, `takes_repository`: the pedals
  of a take, and a sound by pieces with the wanted place first.

### Part 6: Edit keeps and plays changed pedals (SEG-349)

- `edit_repository`: a track's pedals in the edit, its document, Undo and Redo,
  the pieces of a remade sound that are here, playing and sending.
- `EditCubit`: opening, changing, asking after a quiet half second, waiting for
  the console.

### Part 7: the Pedals board (SEG-349)

- The board, dialogs, notes, row captions and squares of the drawing. Screenshots
  of every drawn screen beside the drawing.
- `docs/COMPANION.md`: the limit goes, the section is described.

### Part 8: tracks that were played live (SEG-349)

- The same for an input: its raw recording through its monitor chain, with the
  logged changes of that chain, its level and its mute.
- Until then the Pedals button is not on such a track.

## Success Criteria

```success-criteria
GOAL: In Edit a player changes the pedals of a recorded track and hears and sends it that way.

SUCCESS CRITERIA:
- A take logs every change of a Track stage chain, and the heard stem matches what the engine played | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- A remade track with the pedals of the take is byte for byte the file of the render | verify: bash packages/segno_engine/src/test/run_native_tests.sh
- The packages and the app pass their tests | verify: the Very Good CLI test tool on each touched package and on apps/companion
- Every drawn screen matches the drawing | verify: manual 1. Render apps/companion's screenshots. 2. Compare each with its screen in the drawing
- On the console a changed pedal is heard within 5 seconds in a take of 3 minutes, and a recording can start at any moment | verify: manual 1. Install the build. 2. Change a pedal with the tablet and time it. 3. Press Record while a sound is made
- The owner hears the change in time and likes it | verify: manual 1. Open a new take on the tablet. 2. Change, undo, "As played", send

NON-GOALS:
- The effects of an output or of all tracks together: they are in no track
- Changing the take on the console, or its Ableton project
- Loading a whole ready-made sound onto a track in Edit

VERIFICATION COMMAND: bash packages/segno_engine/src/test/run_native_tests.sh && dart analyze && dart run tool/check_no_widget_methods.dart
```

## Risks

- **Size of the files.** A stereo track of three minutes is 74 MB. The piece being
  heard comes first, so the wait does not depend on it. Measure it on the owner's
  Wi-Fi in Part 5; a smaller format is the next step if it is slow.
- **Many files open.** A take of 20 minutes has 60 pieces for a track. Measure on
  the tablet in Part 6, before the board is built, and open only what is near the
  playhead if it matters.
- **Loops that play while a sound is made.** The stem render already runs then.
  Check the audio callback's load on the console in Part 4.
