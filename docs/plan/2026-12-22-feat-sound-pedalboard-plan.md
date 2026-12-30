---
title: "feat: the Sound page is a pedalboard"
type: feat
date: 2026-12-22
issue: SEG-248
---

## The Sound page is a pedalboard

## Overview

The owner did not accept the Sound page of SEG-240 (cards over an edit panel)
and approved a tappable prototype on 2026-12-22. Each input, track and output
is a pedalboard: what comes in on the left, its pedals in order on a cable, and
the speaker on the right. The bottom row picks which board is shown.

The prototype is the design. The app copies its sizes, colours, words and
motion on the same 1920x1080 canvas.

## What the page does

- **Board.** The pedals are the ones `FxStompPedal` already draws, with a
  socket on each side. A tap on a pedal's footswitch turns it on or off. A tap
  anywhere else on it opens it close up. Holding it lifts it.
- **Cables.** Plugs, slack that swings when a pedal moves, and a light that
  travels along the cable while sound can pass.
- **Ends.** The input or the tracks' mix on the left. On the right the speaker,
  whose ring is the level, and the outputs it plays through. An input also
  shows the tracks that record it.
- **Bottom row.** Inputs and instruments, the tracks, then All tracks, the
  backing, the click and the outputs. The two sides slide and fade at the edge
  when they do not fit. Levels turns the row into faders.
- **Several inputs in one track.** Two inputs with up to three pedals each
  stand one above the other. Anything larger has a box of inputs on the left
  and shows one input's pedals at a time. The labels say which pedals belong to
  one input and which are shared.
- **Shelf.** Pedals by kind, and ready-made and saved sounds by family.
- **Undo.** One step per edit, up to 30, for the page's life.

## Rules

**One line of pedals over racks.** A chain is a run of racks and single
effects. The board shows its entries as one line. An entry inserted or moved
between two entries of the same rack joins that rack. Beside its own rack it
stays in it. Anywhere else it is a single effect. It takes the placement of its
neighbour, so a rack never has two placements.

**The name of the sound.** A chain that is one rack shows the rack's name.
Anything else with pedals is "Your own sound".

**Undo restores a chain.** An undo step holds the entries from before the edit
and writes them back through the same admission and save path as any other
edit. A new session or another engine life empties the list.

**Copying.** A pedal copied to another board gets a new slot id, so a pedal
assignment never follows the copy.

**An unused lane is not shown.** A track's lane that has no recording and no
input is left out of the inputs box.

## Parts

Each part leaves the console working and removes what it replaces.

1. **p1, the edits.** `FxCubit`: insert at a place, move to a place, swap in
   place, copy to another destination, replace the whole sound, undo. No
   screen change.
2. **p2, the board.** The page on the pedalboard for every board with one line
   of pedals, with the close-up, the shelf, the levels and the bottom row.
   Removes `SoundMap` and the page's use of the edit panel.
3. **p3, several inputs.** The two-row board, the inputs box and the labels.
4. **p4, what SEG-246 lists.** Note or Time, Hear only this, which footswitch
   drives a pedal, and the input's Auto state. Pre and Post are replaced by
   Trails, one setting for the whole board of a track: On lets the echoes ring
   out after Stop, Off cuts them. A pedal that joins the board takes the
   board's setting. A live input has no such setting.

p2 and p3 merge together if p2 alone would leave a track of several inputs
without its inputs' effects.

## Risks

- **Drawing cost.** The moving light repaints on every frame. It has a
  layer of its own above the still cables, and stops under
  `MediaQuery.disableAnimations`. The cables repaint only while something
  moves. The cost is measured on the console before p2 merges.
- **Tails.** Moving or swapping a pedal rebuilds the chain and can cut a tail.
  This is so today.
- **Large controls.** The Harmonizer and the four-band EQ have more controls
  than the prototype draws. Their close-up scrolls.

## Acceptance

- Every flow in the prototype's videos works on the page.
- Each edit is saved, refused with its reason, and undone.
- Screenshots of every state in English, Spanish and Spanish at large text.
- The owner approves videos of the motion before p2 merges.
