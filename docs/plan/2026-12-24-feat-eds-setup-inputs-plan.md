---
title: "feat: Ed's setup also sets which input each track records"
type: feat
date: 2026-12-24
issue: SEG-280
---

# Ed's setup sets which input each track records

The owner approved this plan on 2026-12-24, with the recommended answer to
both questions at the end.

Line numbers are from `9702be70d`. `LR` is
`packages/looper_repository/lib/src/looper_repository.dart`.

## What changes for the player

Library > New session > Ed's setup names tracks 1 to 4 and gives three of them
a sound. It leaves the inputs alone, so by default all four record input 1.
With this change it also sets the inputs:

| Track | Records |
|---|---|
| Guitar | guitar |
| Boom | guitar |
| RC20 | guitar and mic |
| Vox | mic |

The sheet shows which input is the guitar and which is the mic, and the player
can change both before starting. After that, the inputs are the tracks' own
settings, changed where they are today.

The layout comes from a third-party guide to the Looper X
(<https://www.benrowlandsmusic.com/blogs/guides/sheeran-looper-x-10-things-to-set-up-first>).
Ed Sheeran's crew has not published his routing, so the app does not say that
it is his.

This reverses one decision of the first plan, which left the inputs to the
player (`docs/plan/2026-10-29-feat-eds-setup-loop-template-plan.md`). RC20 has
no effects since SEG-279, so its inputs are what sets it apart.

## How it works today

- A track records one input per lane, up to 8 lanes. Two inputs on one track
  are two lanes. A stereo pair takes two lanes (LR:6834).
- A lane with no stored input records the input of its own number (LR:1075).
  Lane 0 records input 1 and lane 1 records input 2.
- `Session.forNewLoop` keeps every track's inputs, with `Keep your effects,
  tempo and pedal setup` on or off (`session.dart:1543`). Applying the rig
  writes them for empty tracks too.
- Applying a session does not check that an input exists. A lane set to a
  missing input records silence, with no message
  (`engine_process.c:11475`).
- The app stores no type for an input. It stores a name the player can type or
  pick from What's plugged in (Vocal mic, Guitar, Piano). `boardInputGlyph`
  already reads guitar and mic words out of that name, in English and Spanish
  (`board_glyphs.dart:203`).

## Decisions

**D1. The sheet has two choices, Guitar and Mic.** They show only with Ed's
setup chosen. Each is a row with one cell per input, under the input's own
name:

```
Guitar    [ Input 1 ]   Input 2     Input 3
Mic         Input 1   [ Input 2 ]   Input 3
```

A stereo pair is one cell. The list is the one the Sound page shows
(`SoundRig.of`), without the inputs the console excludes. The sheet is sized
for its tallest state, so it does not resize when Ed's setup is chosen.

**D2. The first choice comes from the names, then the order.** An input named
as a guitar or bass starts as Guitar, and one named as a mic starts as Mic. A
choice no name settles takes the first input the other does not have. With no
names at all that is input 1 for the guitar and input 2 for the mic. The name
reading moves out of the Sound page's view code to a place both screens can
import. Choosing one input for both is allowed, and RC20 then records it once.

**D3. The template carries the inputs per track.** `NewLoopTemplate` gains
`trackInputs`, channel to list of inputs, with pairs already expanded. The
session layer does not know about guitars and mics. `rigForNewLoop` turns it
into `laneInputs`, `laneCounts` and `laneOutputs`, and `Session.forNewLoop`
takes those three as it takes the chains.

For each track in the template:

- The lane count is the number of inputs, and lanes past it lose their stored
  input. Otherwise a track that had three inputs would keep recording the
  third.
- Every lane has its input written, never left to the default.
- The same input is never on two lanes of one track.
- Every lane plays to the outputs lane 0 had, so RC20's guitar and voice come
  out of the same place.

Tracks 5 to 8 keep their inputs.

**D4. The inputs are checked again at the start.** `SessionCubit.newLoop`
already checks the effects budget again once the running take has ended. It
checks each input with `LR.isSource` at the same point. If one has gone, no new
session starts and a message says that the inputs changed. The outgoing session
is saved first, as it is for the budget.

**D5. No device connected.** The two rows are replaced by a line saying that
the tracks keep their inputs, and the template leaves the inputs as they are.
Start new session stays available.

**D6. Hearing the inputs live does not change.** A new session never switches
an input's Hear it live on or off. With Auto, a mic is heard only while a track
that records it is about to record or recording. So on Auto the mic is silent
while Guitar or Boom records. That is what Auto means today, but it will be more
noticeable with this layout.

## What it does not do

- It does not store a type for each input.
- It does not change the levels, the pairs or the interface's switches.
- It does not check the effects budget for the input effects that RC20 will
  copy when it records two inputs. Those that do not fit are recorded into the
  take, as on any track today.

## Build

One pull request, after `tomassasovsky/segno#2298` (SEG-279).
`tomassasovsky/segno#2235` (SEG-252) edits the same sheet and is still a draft,
so the later of the two takes in the other's changes.

1. `Session.forNewLoop` takes the three lane maps; `NewLoopTemplate.trackInputs`
   and `rigForNewLoop` fill them.
2. `SessionCubit.newLoop` checks the inputs and has an error for one that is
   gone, with its message.
3. `NewLoopCubit` holds the inputs offered and the two choices, and builds the
   template from them.
4. The sheet's two rows, the text of the Ed's setup card, English and Spanish.
5. The Penpot card and its `c/` note, with the segno-design snapshot.

## Tests

- `session_mapping_test.dart`: the four tracks' lanes; a track that had three
  inputs ends with one; pairs; tracks 5 to 8 unchanged; the same with Keep your
  effects off.
- `session_cubit_test.dart`: an input that has gone refuses the start and leaves
  the live rig as it was.
- `new_loop_engine_test.dart`, opened with two inputs instead of one: Guitar
  records input 1 only, Vox input 2 only, RC20 both.
- `new_loop_cubit_test.dart`: first choice by name, by order, with one input,
  with a pair and with no device.
- `library_page_test.dart` and the Library screenshots: the rows in both
  languages, with one, two and eight inputs.
- On the console: record each track with a guitar in input 1 and a mic in
  input 2.

## Questions, answered by the owner on 2026-12-24

**Q1. Where do the first choices come from?**

- (a) **Chosen.** The input names, then input 1 for the guitar and input 2
  for the mic (D2).
- (b) Always input 1 and input 2. Simpler, but wrong for a player who has
  already named a mic on input 1.

**Q2. What happens with a single input?**

- (a) **Chosen.** All four tracks record it, RC20 once, and the sheet shows
  the one input without a choice. The setup still works for someone with only a
  guitar.
- (b) Ed's setup cannot be chosen with fewer than two inputs.
