---
title: "fix: loops and Undo steps never fill the RAM"
type: fix
date: 2026-12-26
issue: SEG-300
status: approved 2026-12-26
---

<!-- cspell:words Echoplex -->

## Loops and Undo steps never fill the RAM

## Overview

Nothing limits how much RAM the loops and their Undo steps take. When they fill
it, the kernel ends the app, systemd starts it again, and every unsaved loop is
lost. This was shown with the real engine, off the console ("What was tried").

This plan keeps 1 GB free at all times:

- **When Undo steps fill the rest,** the oldest ones are dropped, across all
  tracks. The loops that play are never touched, and the last overdub can always
  be undone.
- **When the loops alone fill it,** a take ends where the memory ends and plays
  on as a loop, as it does today at the maximum loop length.
- **A save** no longer needs as much memory again as the session it saves.

On the console that leaves about 6 GB for loops and Undo steps together. At
96 kHz it holds:

| Recorded | Minutes of loops and Undo steps |
|---|---|
| one input | 260 |
| one input with effects | 87 |
| four inputs with effects | 22 |
| eight inputs with effects | 11 |

At 48 kHz it holds twice that. Every lap of an overdub is one Undo step as long
as the loop.

The loops alone can only fill it when they are long and several inputs are
recorded with effects. At the default maximum of 1 minute, eight tracks with
eight inputs each still fit.

### What was tried

The engine ran with no sound card, faster than real time, at 96 kHz, in a
virtual machine with 1.5 GB of RAM and no swap. The trial is a small patch on a
copy of the engine. It drops the oldest steps and ends a take where the memory
ends.

| Case | Today | With the trial |
|---|---|---|
| One input with effects, a 60 s loop overdubbed lap after lap | ended by the kernel after 17 min | ran the whole 90 min; 81 steps dropped, the last 7 kept |
| Four inputs with effects, the same | ended after 3 min | ran the whole 12 min; one step kept, later laps joined it |
| One input, takes of up to 10 min, no overdub | ended after 57 min | the fourth take ended after 3 min; the fifth did not start; the loops kept playing |

With the trial, free memory never went below 511 MB. Dropping a step of 69 MB
took at most 0.84 ms, and one look at the free memory 12 to 18 µs, both on a
Mac's processor.

The trial does not cover takes over other loops, the save, or the other things
in "What else asks". Nothing was run on the console.

### Rejected

- **Loops or Undo steps on the drive, a swap partition, a lower rate, a
  question.** The owner rejected these for SEG-288 and for this issue.
- **A fixed number of Undo steps.** A step takes from under 1 MB to several
  hundred, so no number is right.
- **A fixed amount of memory set aside for loops,** as hardware loopers have. It
  would have to assume the most that sounds, backing tracks and pages can ever
  need, and the loops could not use the rest.

Two other loopers do the same as this plan.
[SooperLooper](https://sonosaurus.com/sooperlooper/doc_commands.html) gives up
its oldest Undo steps when its loop memory is used up. The
[Echoplex Digital Pro](http://www.loopers-delight.com/tools/echoplex/Echoplex_Manual.pdf)
(page 4-61, Overflow set to Play) loops what was recorded up to the end of the
memory.

## What the player sees

- **Undo** goes back as far as the memory reaches. Nothing is shown when an old
  step goes, as today when a track has used its 256 steps.
- **A take that reaches the end of the memory** becomes a loop and plays. Over
  other loops it ends at the end of a loop, so it stays in time.
- **A long overdub with no older step left to drop** becomes one Undo step. Undo
  then removes the whole overdub.
- **Record on an empty track does not start** when the loops alone have filled
  the memory. The app already shows a notice for a refused Record. It says that
  the track was still clearing, which would be wrong here. In this case it says:
  "The memory is full. Clear a track to record more." This is the only new text.
- **Leaving a session after some of its saved steps were dropped** keeps the
  saved one as it was and saves the rig as a new session beside it. The app does
  this today whenever a saved recording is no longer in the rig (SEG-138).

## How it works

### One rule for free memory

`engine_decode.c` has a rule for backing tracks: they load only while 512 MB
stay free (`LE_MEM_RESERVE_BYTES`). It moves to a file of its own,
`engine_memory.c`, and becomes the rule for everything that takes memory the
size of a loop. The number goes up to 1 GB ("The check on the console").

- **What is free** is the kernel's `MemAvailable`, less the 1 GB, less what has
  been handed out but not filled yet. The kernel counts a buffer only once it is
  written, so the engine keeps count of the rest: the unfinished jobs of the
  background prefaulter, and what a worker was given for a decode or a render.
- **Everything asks before it takes.** The control thread drops steps until the
  request fits. A worker's request waits until the control thread has done that.
- **The audio thread takes no part.** It does not ask, wait, allocate or free.
- **It also looks four times a second** while something records. When the rest of
  the app takes more, further steps are dropped until 1 GB is free again.
- Where the free memory is not known (macOS, Windows) there is no limit, as
  today.

### What is dropped, in this order

1. The converted copies of SEG-288, once they exist.
2. Buffers that no loop or step uses. A Clear, a new session and an edit after an
   Undo leave them behind, and today they stay allocated.
3. The oldest Undo steps of all tracks. Every step already carries its place in
   the order of the edits (`seq`). A session does not keep that order, so of the
   steps it was opened with, the track that has the most gives first.
4. Redo steps, the ones farthest away first.

A step leaves the bottom of its track's history, the way it does today when the
track has used all 256. A Redo that needs it goes with it: after a Peel and an
Undo, Redo would otherwise be refused from then on.

A Peel keeps how many Peels lie beneath it, and its Undo puts the overdub back
under them. A Peel that is dropped is no longer counted. Today it still is: on a
track that has used all 256, pressing Undo twice can bring two overdubs back in
the wrong order, and a session saved between the two presses does not open.

### When a buffer may be freed

Today a dropped step's buffer is used again and stays allocated. Freeing it is
new, and a mistake there would crash the app. A buffer is freed only when all of
these hold. If one does not, the next oldest step goes instead.

- **Nothing else names it.** Two steps can share one. After Record, Clear and
  Undo, the Clear on Redo names the loop that plays.
- **Nothing is under way on its track:** a Clear the callback has not carried out
  yet, an Undo of a length edit or of a Bounce that waits for its answer, a take
  still being moved into its length, an Open.
- **The callback has finished a block** that began after the track's playing loop
  last changed. The control thread numbers each change. The callback reads the
  latest number as a block begins and reports it as the block ends.

A request names everything it needs, all inputs and their effects, before a
buffer is chosen. Otherwise making room for the second input could free the
buffer just made for the first.

A buffer's number is used again after it is freed. That is rare today and will be
common, so whatever remembers a number from one poll to the next is checked or
cleared when its buffer is freed.

### The last overdub can always be undone

Room for one step of the largest loop is kept free, or taken up only by steps
that can be dropped. Takes, length edits and Bounces must leave it. A take counts
itself, as it may be the largest.

The newest step is dropped only for the first lap of a new overdub. For later
laps the engine goes on without a new step, as it already does when none is
ready in time: the lap joins the step before it.

An overdub whose first step does not fit does not start, as today when its memory
cannot be had. That can only happen with the memory full of loops and two
overdubs at once.

### How long a take can get

Today one number ends a take: the maximum loop length. Each take gets a limit of
its own, up to that maximum. The callback uses it in the ten places where it
decides a take's length by the maximum today, so a take ended by the memory ends
as one at the maximum does.

- **The limit runs ahead of the recording,** by a minute or by what is free if
  that is less, and moves on with it. Old steps are dropped so that it can. When
  none are left it stays where it is, and the take ends there.
- **It only goes up,** so the callback never finds itself past it. What lies
  between the recording and its limit counts as handed out.
- **Over other loops it moves by whole lengths,** in Sync and Band from ½ to 1, 2
  and 4 loops. When the tempo comes from another device it moves by whole bars.
  With a tempo set in Segno the take ends on the beat nearest to its limit, as a
  press there would (SEG-321).
- **In Multi, and with a fixed number of loops or bars,** the whole length must
  fit when Record is pressed.
- **It counts from where in the loop the take began.** The control thread works
  out the length with the same code the callback ends the take with. A take that
  may go on as an overdub asks for its first step as well.

The control thread moves the limit about 60 times a second. A take would end
early only if the app hung for as long as the limit is ahead.

### What else asks

| What | Today | With this plan |
|---|---|---|
| Doubling or halving a loop, trimming a first take, a Bounce, an input added to a track with a loop, an overdub with effects over a take recorded without | do not ask | drop old steps; refused only when none are left |
| A backing track, a preview in the Library | refused when 512 MB would not stay free | drop old steps first |
| What a performance recording copies while it runs, its stems, Save selected audio | do not ask | drop old steps first |
| Sounds with samples: Ableton presets today, SF2 later | do not ask | drop old steps first |
| Converted copies (SEG-288) | not built | take only what is free, and drop nothing |
| A save, the start and end of a performance recording, the repair of a damaged session | hold whole recordings in the app | go through them in blocks |

The prints of effects keep their own limit of 192 MB. They are usually made long
before the memory is full. Above 44.1 kHz the limit is higher, and what goes past
192 MB asks as well (SEG-288).

### Saving

A save copies every loop and every Undo step before it writes the first, so it
needs as much memory again. On the console that ends the app from about 3.5 GB,
which is 50 minutes of overdubbing one input with effects. This is read from the
code, not tried.

SEG-288 has the fix as its Part 4: a save holds one recording at a time. It moves
here, because dropping steps does not help a player whose save then ends the
app. Two things are added to it:

- **It reads and writes in blocks,** the mixdown as well. One recording alone can
  take 460 MB. The start and the end of a performance recording use the same
  code: today they hold 1.15 GB for one 10 minute take with effects.
- **Steps can be dropped while it runs.** The loops that played when it began
  stay until they are written. An older step that is dropped meanwhile is left
  out. It was at the bottom of its track's history, so the saved session is
  complete without it. SEG-288's plan starts the save again instead, and during
  a long overdub that might never end.

### Opening

Today an Open holds the session more than twice, so opening one of about 3 GB
ends the app. This too is read from the code. SEG-288's Part 2 reads the session
straight into the engine, and uses this rule: the loops that play come first,
then the Undo steps from the newest to the oldest, as far as they fit. A session
whose loops alone do not fit is refused before the current one is cleared.

Part 2 stays in SEG-288. It should follow this plan's Part 2 closely, so that a
large session that can be saved can also be opened.

## Parts

### Part 1: the rule and the Undo steps

- `engine_memory.c`: the rule, the count of memory handed out, and dropping.
- The layers of an overdub ask (`le_post_dub_shadows`, the standbys).
- `bench_memory_full`, which made the measurements above, joins the engine's
  other benches.

Tests (native, with the free memory set by the test):

- With little memory free, the oldest step of all tracks goes first, also when
  it belongs to another track than the one being overdubbed.
- Everything a history can hold at its bottom: an overdub, a Peel, a length
  edit, a Bounce with its other tracks, a Clear.
- Each case of "When a buffer may be freed": Record, Clear, Undo; Record,
  Overdub, Peel, Undo; a Clear during an overdub; an Undo of a length edit still
  waiting; an Undo and a Redo while a performance is recorded; an Open half way.
- What plays is the same, bit for bit, as with plenty of memory.
- After every drop, Undo, Redo and Peel reach exactly the steps that are left.
- Two engines in step with the same random presses of Record, Stop, Undo, Redo,
  Clear, Peel, length edits and Bounce, one of them dropping steps at random
  moments: both play the same until an Undo reaches a dropped step.
- The last overdub can be undone when nothing else is left.
- The callback allocates nothing and faults no page while steps are dropped. The
  same with a real callback thread under the address and thread sanitizers.

On the console, in normal use and without filling its RAM: the most memory the
app takes while pages open, sounds load and an update is prepared. If that comes
near 512 MB, the number goes up. It did: see "The check on the console".

### Part 2: the save

SEG-288's Part 4 with the two additions above. The start and end of a performance
recording and the repair of a damaged session go through the same code.

Tests: the saved session is byte for byte the one today's save writes, and so are
the performance's files. Each takes under 64 MB beyond the engine. A save with
overdubs, Undo, Clear and dropped steps during it.

### Part 3: how long a take can get, and the rest

- The take's own limit, in every mode.
- Everything in "What else asks" that exists.
- The notice for a Record that finds the memory full, in English and Spanish.

Tests: a take that meets the end of the memory in each mode and with each number
of loops and bars, pressed at the top and in the middle of a loop, with and
without rec/dub, over a loop of an odd length, with a clock from another device,
and two takes at once. It keeps all it recorded up to its end, stays in time with
the other tracks, and leaves them unchanged.

### The check on the console

Done on 2026-12-29. **The number goes up from 512 MB to 1 GB.**

What stays free has to cover what everything but the loops takes after the loops
have filled the rest. The console writes the app's memory and the free memory to
a log once a minute (`segno-profile-recorder`). It holds 418 hours of use since
29 November, so nothing had to be run on the console.

- **Beside the app** (graphics, the kernel, other programs) the memory in use
  grew by up to 573 MB within one run of the app, at the end of a recorded
  performance on 28 December. It grew by more than 400 MB in 4 of the 46 runs of
  half an hour or longer, and by more than 300 MB in 13.
- **The app itself.** The log does not separate the loops from the rest of the
  app's memory. On the day of the check the rest was about 300 MB.

Counting all of those 300 MB as growth, that is about 870 MB. 512 MB does not
cover it, and 1 GB does.

The log does not say what grows beside the app. On the day of the check the
largest part of it was graphics memory: 435 MB with the app idle. The kernel
cannot take that back without swap.

### With SEG-288

- This Part 1 goes in before SEG-288's p3, which adds the copies to the same
  rule.
- Both change the same functions in `engine_commands.c`. Whoever merges second
  brings their branch up to date.

## Limits that remain

- With the memory full of loops and nothing left to drop, a new take cannot
  start until a track is cleared. Nor can a second overdub at the same time.
- Undo does not reach steps that were dropped, also after saving and opening.
- A session from a computer with more memory can open without its oldest steps,
  or not at all when its loops do not fit.

## Acceptance criteria

- [ ] In the virtual machine, each case of "What was tried" runs to its end, and
      so does a save after each.
- [ ] With little memory free, the oldest steps go first and the loops that play
      stay whole.
- [ ] The last overdub can always be undone.
- [ ] The audio thread never waits, allocates or frees.
- [ ] A take that meets the end of the memory plays on as a loop, in time.
- [ ] A backing track loads while old Undo steps fill the memory.
- [ ] Loops, backing tracks and SEG-288's copies use the same rule.
