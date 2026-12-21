---
title: "feat: the redesign, one stage you never leave"
type: feat
date: 2026-12-20
issue: SEG-227
---

## The redesign: one stage you never leave - Epic

## Overview

The owner and an agent drew the console's new UI on 2026-12-20, in the design
canvas "Segno redesign designs" (about 130 boards on 19 pages), after a study of
screen pedals, loopers and touch consoles ("Segno redesign proposal"). The owner
asked to build it part by part and ship a version with it.

The stage becomes the only home screen. Everything else (foot modes, notices,
tempo, editing, effects) happens on it or in panels over it, and Settings
becomes Setup.

## What does not change

The engine, the pedal link, the footswitch hardware and what each pedal does.
The parts change how the console looks and where things are reached.

## Design source and writeback

The canvas is where the design was agreed; the Penpot file **segno-ui** stays
the app's design source (`AGENTS.md`). Each part carries its own canvas boards
into Penpot, as a new page per area (`Redesign / Stage`, `Redesign / Foot
modes`, ...), and opens a segno-design PR with the refreshed snapshot, linked
both ways with the app PR. The `c/` notes on each Penpot board carry the
rules text of the matching canvas "rules" board.

## Parts

One Jira Task per part, under SEG-227. Each part is one PR (or a short stack)
that leaves the console working, in this order. Earlier parts never wait on
later ones.

| Part | Issue | What changes | Canvas pages |
| --- | --- | --- | --- |
| 1 | SEG-228 | The top band, the menu over the stage, the touch lock | Look and feel (TopBand, Motion), Stage (StageMenuOpen, StageLocked, MenuLockStates) |
| 2 | SEG-229 | Track columns (Meters, Waves, Rings), overdub amber, sky focus, Setup › Appearance | Look and feel (Tokens, TrackMeter, TrackCol, TrackRing), Stage |
| 3 | SEG-230 | Notices in the band and on the track's column | Stage notices |
| 4 | SEG-231 | Foot modes inside the columns, flat pedal cards, pedal colours | Foot modes, Foot mode ideas (4, 12b), Stage: Mixer |
| 5 | SEG-232 | Tempo panel, count-in, backing, performance recording | Tempo, click and backing; Performance recording |
| 6 | SEG-233 | Edit panel over the stage, Sound view, effect flows | Edit, Sound and Instruments; Effects |
| 7 | SEG-234 | Setup home and pages, keyboard | Library and Setup; Setup pages; Keyboard |
| 8 | SEG-235 | Library, new session, backups, "session" wording | Library and Setup; System (backup); User flows |
| 9 | SEG-236 | System screens and audio interface pages | System screens; Audio interface |
| 10 | SEG-237 | 7-inch readout countdown and views | 7-inch readout |
| 11 | SEG-238 | Instruments, instrument editor, external pedals, Custom setup | Edit, Sound and Instruments; Instrument editor; External pedals and MIDI; Custom setup |

Open issues the parts take in: SEG-197 (part 11, after its open parts land),
SEG-201 and SEG-94 (part 7), SEG-140 (part 7), SEG-183, SEG-177 and SEG-193
(part 8), SEG-196 (part 11), SEG-137 (answered by the canvas's User flows).

## Part 1: the top band, the menu and the lock

### What the player sees

The stage's top bar becomes the **top band**, 112 px high on the 15.6-inch
screen:

- Leading: the session name (32/700), and under it the foot mode as an
  outlined chip in the mode's colour ("MIXER MODE"), only outside Tracks.
- Trailing, before the buttons: the tempo (44/800, tabular figures) with
  "BPM · 4/4" under it, then the loop mode in capitals with its start rule
  under it ("Starts on the bar", "Starts at loop end", "Starts at once").
  Tapping the tempo opens today's tempo panel; tapping the loop mode opens
  Loop settings on its Loop mode tab, as the footer does today.
- A **menu** button (64 × 64, three lines) and a **Lock** button with a word.

The menu opens as a sheet growing out of the menu button (160 ms open, 120 ms
close, ease-out; a fade with reduced motion). The stage behind dims to 40% and
keeps playing. Tiles: **Sessions** (the Library, with the session name and
when it was saved), **Sound** (today's Effects), **Instruments**, **Setup**
(today's Settings), **Record performance** (start or stop, the same as
holding Bank). A tile, the close cross, a tap outside or an encoder press
closes it.

**Lock**: one tap locks. The menu button goes; the Lock button turns white and
reads "Locked · hold to unlock". A touch anywhere else shows "Locked · hold
the lock button to unlock" in the band for 2 s and does nothing else.
Holding the button fills it with sky from the left over one second; letting
go early empties it in 150 ms. Pedals, the encoder and expression pedals keep
working while locked.

The footer's readouts move up: tempo, loop mode and the count-in (the band's
centre shows the beats left of a running count-in, as the bar does today).
The footer's elapsed clock and output level go with it; the output clip
warning becomes a band message, which the bar already supports (#1562).
The record light stays in the band, left of the tempo, while a performance
records (part 5 restyles it as the red REC timer).

Leaving the top bar: the Library icon (now Sessions), the Tuner button (the
Tuner foot mode is reached from the Mode pedal, as today), Settings (now
Setup) and the bank button. The bank changes from the Bank pedal, as on the
console today. The band matches its board exactly, so the view menu, Reset
mixer, the Backing & click button, the CPU figure and the record light leave
it in this part: the stage shows the Track view until part 2 (Setup ›
Appearance › Track view) and part 4 (the Mixer foot mode) bring the other
views back, Backing & click returns in part 5's tempo panel, and recording
shows in the menu's Record performance row until part 5's REC timer.

### How it is built

- `lib/looper/view/stage_top_bar.dart` becomes the band: the message slot,
  count-in and session name keep their widgets; the trailing group is
  replaced by the tempo and loop mode readouts (moved from
  `stage_footer.dart`), the menu button and the lock button.
- `stage_footer.dart` goes; its tempo panel host and loop-mode link move with
  the readouts.
- New `lib/looper/view/stage_menu.dart`: the sheet, an `OverlayEntry`-free
  `Stack` child of `TracksView` so it dims only the stage.
- The lock is a view rule over state that already exists for the readout's
  locked controls. A new `StageLockCubit` (one job: locked or not) lives in
  `lib/looper/cubit/`, created in `TracksView`'s `BlocProvider`. While
  locked, an `AbsorbPointer` covers the stage except the band's lock button,
  and a touch on it raises the 2 s hint through the band's message slot.
  Keyboard shortcuts and the pedal stream do not pass through pointer
  events, so they keep working.
- Strings go to the ARB files; no new package.

### Tests

- Widget tests for the band (each readout, the foot-mode chip, the menu and
  lock states), the menu (each tile's route, close paths), and the lock
  (touch ignored, hint shown, one-second hold unlocks, early release does not,
  a pedal action still reaches `LooperBloc`).
- `StageLockCubit` unit tests with `blocTest`.
- The stage screenshot suites re-rendered and compared with the Penpot
  boards.

### Acceptance

- The band matches the TopBand, StageMenuOpen and MenuLockStates boards at
  1920 × 1080.
- No stage control is reachable by touch while locked, except the lock
  button; footswitches and the encoder work.
- Every destination the old top bar and footer reached is still reached
  (Sessions, Sound, Instruments, Setup, tempo panel, Loop settings, Tuner
  through Mode).

## Parts 2 to 11

Each gets its own plan section here when it starts, written from its canvas
pages and the code it touches, in the same shape as part 1.
