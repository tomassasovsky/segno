---
title: "fix: the effects and racks of an instrument ask for their memory"
type: fix
date: 2026-12-30
issue: SEG-330
status: approved by the owner 2026-12-30
---

<!-- cspell:words convolver -->

## The effects and racks of an instrument ask for their memory

## Overview

SEG-300 gave everything the size of a loop one rule for free memory. 1 GB always
stays free for the rest of the app, and whatever needs more drops the oldest Undo
steps first. The effects of an instrument, and the instruments inside a rack,
were left out: they take their memory out of that 1 GB without asking.

**Does a normal setup use it up? No.** Eight average racks take 70 MB at 48 kHz
and 134 MB at 96 kHz. In most sessions about 450 MB of the 1 GB is there for
them, and in the worst one logged about 200 MB. It takes all of this at once to
use it up:

- the memory is full of loops and Undo steps, as after a long session;
- then four of the heaviest presets are loaded at 96 kHz, or the eight heaviest
  at 48 kHz. In a session like the worst one logged, two or three are enough;
- nothing is recorded after that, because recording drops old steps until 1 GB
  is free again.

The kernel could then end the app, and every unsaved loop would be lost. So this
is not urgent, but what it costs is high, and the fix is small.

This plan:

- **They ask first.** When the memory is full, the oldest Undo steps go for them,
  as they do for a sample today. The loops that play are never touched.
- **There is room for them.** Loops leave 1 GB for the sounds of the instruments,
  more than the eight heaviest presets take. Undo steps use it until a sound
  needs it.
- **What was replaced is freed at once,** not at the next change.

**What it costs:** loops alone can fill about 5 GB instead of 6. Loops and Undo
steps together still get the 6 GB.

## What was measured

The real engine, with its allocations counted. MB are millions of bytes.

### What does not ask today

| What | Allocated in | 48 kHz | 96 kHz |
|---|---|---|---|
| **An effect of an instrument,** on its slot or on a rack's chain | `le_fx_strip_new` | | |
| Spectral Time | | 34 | 69 |
| Echo | | 6.4 | 12.9 |
| Delay | | 6.1 | 12.3 |
| Reverb | | 5.3 | 10.5 |
| Shifter, Filter Delay, Beat Repeat, each | | 3.2 | 6.4 |
| Hybrid Reverb, without its impulse response | | 2.8 | 5.6 |
| Grain Delay | | 2.3 | 4.7 |
| Roar | | 1.6 | 3.1 |
| Resonators | | 0.3 | 0.6 |
| each of the other 30 | | 0.2 or less | 0.3 or less |
| **The impulse response of a Hybrid Reverb,** in stereo | `le_fx_convolver_new` | | |
| 1 second | | 2.2 | 3.8 |
| 5 seconds | | 8.5 | 16 |
| 30 seconds, the longest | | 47 | 93 |
| a copy of those 30 seconds while it is built | `shape_response` | 12 | 23 |
| **A rack** | | | |
| the instrument of a chain: Meld | `le_rack_add_chain` | 13.4 | 13.4 |
| Wavetable | | 5.3 | 5.3 |
| Tension | | 3.3 | 3.3 |
| Operator | | 2.0 | 2.0 |
| any other | | 0.8 or less | 0.8 or less |
| all the rest of a rack: its chains, returns, note effects and delay lines | `instrument_rack.c`, `instrument_note_fx.c` | 0.2 | 0.3 |
| **A rig effect** on a loop, an input, an output or all tracks | `le_fx_prepare` | 0.6 or less | 1 or less |
| a worker's copy of a chain of them, for a print, a render or a stem | `engine_cache.c`, `engine_heard_tail.c`, `engine_render.c`, `perf_render.c` | 0.04 and its effects | 0.04 and its effects |

The eight slots' own instruments are allocated once, when the engine starts. They
are part of what the app takes when nothing is loaded. Wavetables lie inside
their instrument. Samples ask since SEG-300.

### What presets take

All the presets of Live 12 Suite and its packs that Segno plays, read with the
app's own reader: 1981, of which 875 are racks. The numbers are their effects and
the instruments in their chains, without samples.

| | 48 kHz | 96 kHz |
|---|---|---|
| A rack, on average | 9 | 17 |
| The heaviest one | 84 | 165 |
| Eight average racks | 70 | 134 |
| Eight racks at random, the most in 200,000 draws | 254 | 510 |
| The eight heaviest | 493 | 937 |

### What the 1 GB has left for them

SEG-300 read the console's log (its plan, "The check on the console"). The app
itself takes about 300 MB. What runs beside it grew by less than 300 MB in most
sessions, and by 573 MB in the worst. That leaves about 450 MB in most sessions
and 200 MB in the worst.

## How it works

### They ask before they allocate

The size of a strip of effects is known before it is built, and so is that of an
impulse response. The function that gives the size to ask for also gives the size
to allocate, so the two cannot differ. Three calls ask: an instrument's effects,
the effects of a chain, and the instrument of a chain. They ask the way a sample
does today (`le_take_room`), and the newest Undo step always stays.

The audio thread has no part in this. It does not ask, wait, lock, allocate or
free.

### Loops leave 1 GB for sounds

Without this, a sound would be refused when the loops alone have filled the
memory. Even an average rack of 9 MB would then leave its slot silent. So
everything that stays in memory leaves 1 GB for sounds: a take, a length edit, an
input added to a loop, effects recorded with it, a Bounce, an audio file. Undo
steps may lie in that 1 GB, because they can go when a sound needs it.

1 GB holds the effects of the eight heaviest presets at 96 kHz.

### When no step can go at that moment

While an Undo, a Clear or an Open is under way, steps cannot be dropped for a
moment. With the memory full, a sample that is loaded right then is refused
today, and its slot stays silent. With this plan a sound takes what is missing
out of the 1 GB that stays free for the app, but never more than half of it. The
next sound or the next recording drops the steps that give it back.

### What was replaced is freed

When a slot gets other effects, the old ones stay in memory until its effects
change once more. Two Spectral Times at 96 kHz keep 137 MB that way. They will be
freed at the next poll, as a replaced rack is today.

### What still does not ask

Rig effects, note effects and the small parts of a rack. Each is 1 MB or less,
and a rig of 100 effects takes about 40 MB at 48 kHz and 80 MB at 96 kHz. That
comes out of the 1 GB that stays free, and as soon as something records the rule
restores it.

## What was tried

A trial on a copy of the engine, about 150 changed lines:

- With the memory full of loops and 12 Undo steps, an instrument's effects, an
  impulse response, a chain's instrument, a chain's effects and a sample were each
  loaded. The oldest 6 to 8 steps went, as many as each needed. The newest stayed,
  and the loops were the same, bit for bit.
- With the memory full of loops alone, a new Record was refused, and the sounds
  still fitted into the room the loops had left.
- The size asked for was the size taken in 1131 cases: all 41 effects at three
  rates, and 1008 impulse responses of different lengths, channels and shapes.
- The existing tests of the memory, takes, instruments and racks pass unchanged.

Nothing was run on the console.

## What the player sees

- Nothing new. No message, no choice.
- A sound that is loaded while the memory is full costs the oldest Undo steps.
- Loops alone end earlier. At 96 kHz they can hold:

| Recorded | Minutes today | With this plan |
|---|---|---|
| one input | 260 | 214 |
| one input with effects | 87 | 71 |
| four inputs with effects | 22 | 18 |
| eight inputs with effects | 11 | 9 |

At 48 kHz they hold twice that. At the default longest loop of 1 minute there is
one case that meets the new end: eight tracks with eight inputs each, all with
effects, at 96 kHz. The last of those takes then ends a few seconds early.

## Rejected

- **To ask, and leave no room for sounds.** See "Loops leave 1 GB for sounds".
- **To let sounds use the app's own 1 GB for good** when no step is left. With
  the heaviest presets and a session like the worst one logged, the kernel could
  still end the app.
- **512 MB for sounds.** It holds the eight heaviest presets at 48 kHz, but only
  the three heaviest at 96 kHz. Loops alone would get 5.5 GB.
- **To restore the 1 GB also while nothing records.** Tried: rig effects would
  not have to ask either. But after an overdub made with the memory full of
  loops, its first lap was dropped at once, and Undo no longer reached the loop as
  it was before the overdub.
- **A smaller Spectral Time,** with buffers as large as its settings need. The
  settings can change while it plays.

## The part

One pull request, in the engine, and one line of behaviour in the app (after a
refusal it does not hand over an effect without its impulse response again):

- `instrument_fx.c`, `instrument_fx_hybrid.c`, `instrument_fx_convolver.c`: the
  size of a strip and of an impulse response before they are built.
- `engine_instruments.c`: one function asks for everything a sound needs, samples
  included. A replaced strip is freed at the poll.
- `engine_take.c`, `engine_memory.c`: the 1 GB for sounds.

Tests (native, with the free memory set by the test):

- An instrument's effects, an impulse response, a chain's instrument, a chain's
  effects and a sample, each with little memory free: the oldest steps of all
  tracks go first and no more than it takes, the newest stays, and what plays is
  the same, bit for bit.
- The same with loops alone: the sounds fit into the room the loops left. A take
  ends before that room, and a new one is refused.
- A sound that is loaded during a Clear and during an Open, and the limit of half
  of the app's 1 GB.
- The size asked for is the size taken, for every effect at three rates and for
  impulse responses of different lengths, channels and shapes.
- A replaced strip is gone at the next poll.
- The callback allocates nothing while a sound is loaded and steps go.

They share one set of loops and steps. CI's sanitizer jobs have a limit of 30
minutes, and SEG-328 shortened the memory tests to stay under it.

## What was built differently

- **The spare lap of an overdub leaves the 1 GB for sounds too.** During an
  overdub the engine keeps a buffer ready for the next lap. The track keeps it
  afterwards, and nothing can take it back yet (SEG-343). So when the loops alone
  fill the memory, an overdub goes without one, and all of its laps are one Undo
  step. Otherwise each lap is a step of its own, as before.
- **The newest Undo step is no room for a sound,** because it never goes for one.
  A long take that was cleared last could otherwise hold all of that room.
- **During an overdub** a sound takes nothing out of the app's 1 GB. An overdub
  can last for minutes, and older steps can go while it does.
- **A sound takes only what will come back.** Every command on its way to the
  audio thread holds up dropping a step for a moment, also that of a fader. With
  the memory full of loops alone, nothing comes back after it. So a sound takes
  from the app's 1 GB only when the steps and the buffers that wait for a command
  are enough to give it back. Only while a session opens is that not known.
- **A slot whose new effects are refused plays without any.** It used to keep
  those of the sound before it, and their memory. Without them the next try
  often fits.
- **An audio file that is loaded while a session opens** may use the 1 GB for
  sounds. No step can go before the session is open, and the file would be
  refused although it fits.
- **Taking all effects off** never asks, so it always works.
- **The converted copies of loops recorded at another rate** (SEG-288) came
  after this plan. Their loops play on without them, so their memory counts as
  free. But a sound is written at once, and a copy takes a few blocks to go. So
  until it is gone, the sound takes that much out of the app's 1 GB, and at
  least half of that stays. The copies also leave the 1 GB for sounds: one is
  made only while 2.5 GB would stay free.

## Limits that remain

- With the memory full of loops alone, more than 1 GB of new sounds is refused.
  The slot then stays silent, as it does for a refused sample today, or plays
  without its effects.
- **A sound asks piece by piece:** each sample, each chain and its effects, and
  the slot's effects. When a later piece is refused, the Undo steps that went for
  the ones before it are gone. That is so for the samples today.
- **The app sends a refused sound again** with every snapshot, 60 times a second,
  and copies its samples each time. It does that today. It is SEG-345.
- The buffers that are kept ready for the next overdub, 64 MB at most, may lie in
  the 1 GB for sounds.
- **Samples take far more than they should.** Every zone of a sampled preset holds
  a copy of its whole file. Eight of the presets need 1 to 3.9 GB for files of 24
  to 62 MB. They ask for it, so the app is safe, but they cost most of the Undo
  steps or stay silent. This affects normal use more than anything in this plan.
  It is SEG-333.

## Acceptance criteria

- [x] With little memory free, the effects of an instrument and the chains of a
      rack drop the oldest Undo steps, and the loops that play stay whole.
- [x] With the memory full of loops alone, the eight heaviest presets still get
      their effects.
- [x] The last overdub can always be undone.
- [x] The audio thread never waits, locks, allocates or frees.
- [x] No new message, setting or choice.
