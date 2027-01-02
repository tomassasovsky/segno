---
title: "feat: the pads of an instrument share the console's cores"
type: feat
date: 2027-01-01
issue: SEG-341
status: active
---

<!-- cspell:words CPUTIME Pearlescent -->

## The pads of an instrument share the console's cores

## In one minute

**Today.** The effects of inputs and tracks run on three cores. An instrument runs on one, all its
pads and effects one after another, while the other two wait. Four pads of Crisp Kit struck
together need about three times the time a large rig leaves.

**With this plan.** Each pad, or each chain of a rack, goes to whichever core is free: its notes
and its effects together. The sound is the same, bit for bit, and comes no later.

**What you notice**

- Drum kits play more pads together. Crisp Kit, of 3.4 pads struck (calculated):

| Ed's Rack on | Pads that start today, with the two fixes | With this plan |
|---|---|---|
| 2 inputs, 2 tracks | 1.7 to 2.2 | about 3.2 |
| 4 inputs, 3 tracks | 1.1 to 1.9 | 1.5 to 2 |

- Racks of two or more heavy chains make the sound late less often. No rig loses an effect.

**What is not solved.** The large rig still does not play the whole kit. Mars Attacks still keeps
one note in both rigs. A sound that is one long row of effects gains nothing: Frozen Rings Pad and
MPE Glorious Chord at 96 kHz.

**The idea was effects only.** Moving the notes too gains more for the same hand-over.

## What is known

One period is **667 µs** at 48 kHz with 32 frames, and at 96 kHz with 64. Every figure is marked:

- **Measured:** on the console on 2027-01-01, by a bench beside the idle app, 48 kHz, 32 frames.
  Crisp Kit: held 100 ms, its pads spread over 4 periods.
- **Mac:** processor time on a Mac times 4.5. Good for shares and ratios, not for µs.
- **Calculated:** worked out from those two. **Assumed:** not checked.

"The two fixes" come first: dear notes take turns, and a silent pad's effects stop.

**Measured,** µs a period, the middle one and the slowest 1 %:

| Sound, both fixes | Room for notes | Voices | Effects | What plays |
|---|---|---|---|---|
| Crisp Kit | 67 (4 inputs, 3 tracks) | 14 | 79 / 108 | 1.1 to 1.9 pads start; 2.4 voices after 20 ms |
| | 106 (2 inputs, 2 tracks) | not noted | not noted | 1.7 to 2.2; 2.4 |
| | 200 | 28 / 59 | 121 / 163 | 3.2; 4.7 |
| | 240 | 55 / 83 | 130 / 179 | 3.4; 8.4 |
| Mars Attacks | 67 | 111 / 132 | 67 / 85 | one note |

Without a limit, the whole callback of the bench is 238 / 309 for Crisp Kit (313 / 371 before the
fixes) and 769 / 881 for Mars Attacks. About 75 of that is not the instrument.

**Mac,** how the work divides:

| Sound | Chains side by side | The dearest chain | What must wait for all of them |
|---|---|---|---|
| Crisp Kit | 16 pads, 10 to 14 awake | a quarter to a third of the kit | a third of the effects: the reverb return, and the slot's Utility and Glue |
| Mars Attacks | 2 | half | three quarters of the effects |
| MPE Depth Pressure Pad | 1, which holds the others | 44 % | little |
| Duality, Cycle, Pearlescent | 2 | 52 to 72 % | almost nothing |
| Frozen Rings Pad | 2 | a quarter | 70 % |
| MPE Glorious Chord | not a rack | all | all |

## 1. Where the work is split and joined

The callback works in this order today:

```
commands and MIDI -> notes chosen -> INSTRUMENTS -> loop 1: recording, tracks
   -> round: inputs and tracks on 3 cores -> loop 2: outputs
```

**A new round, inside INSTRUMENTS and before loop 1.** It cannot be part of the existing round,
for two reasons found in the code:

- A take records the instrument's sound in loop 1, frame by frame, so the finished sound must be
  there before loop 1 starts.
- The chain of an instrument's own input (`le_fx_monitor_job`) reads that sound in the existing
  round. It would have to wait for other jobs of its round.

**The same workers, the same hand-over.** `engine_workers.c` lets threads claim jobs of a numbered
round, the callback claims too, and it waits only for jobs already started. That code gets a job
function as an argument, so it serves both rounds. No new thread.

**What a hand-over costs.** 2.5 µs of the callback's middle period (measured in October, two
workers), and 5.2 µs as the app charges it, with the workers' late start. The plan charges 5.2 for
the new round. That two rounds in one period cost twice one is assumed; part 1 measures it. With
fewer than two jobs there is no round.

**After the join,** the callback goes on as today: the chains added in their order, the returns,
the slot's own effects.

## 2. What one job is

| | The chain's effects only | **Voices and effects (chosen)** |
|---|---|---|
| The callback does first | all voices | only what cannot move (below) |
| Hand-overs | one | one |
| A rack inside a pad | effects wait for the inner sum: a round for each level | the whole pad is one job |
| Memory moved between cores | the sound of every chain, both ways | the finished sound, one way |
| Risk | small: effects share nothing | the devices must share nothing (section 5) |

**Crisp Kit and Mars Attacks at 48 kHz,** µs the callback is busy. "Today" is measured; the others
are calculated from it, with the Mac's shares and 5 µs for the round:

| Sound and notes that play | Today, both fixes | Effects only | **Voices and effects** |
|---|---|---|---|
| Crisp Kit, as with 67 µs of room | 93 | 69 | **60** |
| Crisp Kit, 3.2 pads start | 149 | 105 | **89** |
| Crisp Kit, 3.4 pads start | 185 | 138 | **105** |
| Mars Attacks, one note | 178 | 181 | **127** |
| Mars Attacks, no limit | 694 | 697 | **388** |

**In the two rigs:** with effects only, Crisp Kit plays little more than today with 4 inputs and 3
tracks, and about 2.5 to 3 pads with 2 and 2. With both it plays 1.5 to 2, and about 3.2. Mars
Attacks keeps one note in both rigs, over the room, either way.

**The six racks at 96 kHz,** 64 frames, one note each, **Mac** µs, the middle period and the
slowest 1 %. The room without effects in the rig is 175 µs. Neither of the two rigs fits at 96 kHz
today; the least room, 40 µs, applies to any rig at its limit, and none of the six fits that,
before or after.

| Sound | Today | Effects only | Voices and effects |
|---|---|---|---|
| Duality Brass | 280 / 564 | 192 / 383 | **158 / 344** |
| Cycle Chimes | 374 / 598 | 258 / 394 | **213 / 338** |
| MPE Depth Pressure Pad | 493 / 878 | 488 / 873 | **336 / 717** |
| MPE Pearlescent Tides Pad | 543 / 942 | 454 / 718 | **408 / 667** |
| Frozen Rings Pad | 456 / 932 | 458 / 933 | 435 / 900 |
| MPE Glorious Chord | 221 / 505 | the same | the same |

Only Duality Brass comes under the room. The slowest 1 % stays high because Hybrid Reverb and
Spectral Time do their work in every second or fourth period.

**The special cases**

- **Racks inside a pad** belong to the pad's job, with their own returns.
- **A rack with one chain that holds the others** (Depth Pressure) is one job until part 3 opens it: the jobs are the
  chains of the first rack, from the top, with two or more. What is above runs after the join.
- **Returns and the slot's effects** need the sum, so they stay on the callback.
- **Only chains that are awake** are jobs, the dearest of the last period first, so the cores end
  at about the same time. The order does not change the sound.
- **A chain with an arpeggiator or another note effect that keeps time:** it starts notes while it
  renders, and a note takes its number from a counter all instruments share. Its voices stay on
  the callback; only its effects are the job.
- **Sets that leave** (5 ms after a knob changed a rack) are jobs of the same round, and their
  voices count until they have faded. In part 1 they stay on the callback.

## 3. How the time is shared and measured

**The rule in one line:** notes pay for the time the callback is busy with instruments, not for
the sum of what three cores did.

- **The effects budget does not change,** and instruments add nothing to it. Every rig that fits
  today fits after. Charging instruments there would take effects from rigs that have them today,
  so that is rejected.
- **The 40 µs set aside do not change.** They buy more: a kit gets more done in them.
- **The room is the same number,** from `notesRoomNs`, and the 2.5 stays. It covers a period in
  which memory is busy. Three cores may suffer more from that than one (in October, 61 % slower
  against 16 %, with far heavier copying than the app does), so the figure is not lowered here.

**Measuring on another core.** Each job reads the clock of the thread it runs on
(`CLOCK_THREAD_CPUTIME_ID`) at its start, between voices and effects, and at its end, and writes
both times into its own record, which the callback reads after the join. So a worker held up by
something else does not make a note look dear, as on the audio thread today. One reading is 0.34
µs (measured): for Crisp Kit 10 to 14 µs in all, shared by three cores.

**From the records to the busy time.** The jobs are claimed in a known order, the dearest first.
So the engine lays their costs out over the cores in that order:

> busy = the callback's part + hand-over + the core that ends last

With no workers that is the plain sum, today's figure. The app's own rule for effects (`fxLoadNs`)
assumes the worst order instead. For Crisp Kit that would add about 15 µs that are not used
(calculated), most of what the plan wins in the large rig.

**Before a note starts,** the limiter must guess where its voices land:

- The rack says which chains a key plays, so each of those jobs grows. Four pads on four chains
  then count as spread over the cores.
- A voice of a chain not yet measured counts as the average of the chains that were, on its own
  job. With none measured it counts as the guess of today.

Which note waits and the 10 ms limit stay as they are.

**Who owns a cost.** A chain does. Its identity is a hash of everything it plays: the instrument,
the effects and the note effects with their values, the samples and tables (where they play, their
length, channels and rate), and for a rack inside it the chains it holds. Its place in the kit is
not part of it. When the callback takes a new set, a chain with the identity of one in the set
before gets that one's costs, and any other is unknown until three blocks have measured it. So a
knob, a pad that is added, removed or moved, and another kit need no rules of their own.

**When a set is taken.** Once, as the block begins, before the notes, the count and the plan. All
of them then see the same voices.

**What a note takes to start** is what the block took beyond the voices at their own chains'
costs, and is learned only in a block where all of those are known.

**When a worker comes late,** or does other work, the round keeps the callback longer than the
layout says. The rack learns by how many µs (the third largest of the last 16 periods, like every
cost), and plans with it. It is forgotten with time, to a third in half a second, also while nothing
is played that could measure it. A round is never planned dearer than the plain sum: where it would
be, the callback plays the chains one after another. A worker that only starts late can hide behind a
longer job, so the first periods with more pads may be over the room until it shows.

**Which note gives way** is the oldest on the cores that end last: one let go first, then one that
is held. A pad on another core beside a longer one stays. Where two cores end together, one note
alone wins nothing, so the next one follows, until the block fits or one note is left. Where the
cores that end last have no note that may go, for example the newest one beside effects that ring
out, it is the oldest of all. Each step ends one voice and none starts, so there are at most as many
steps as voices.

## 4. Other sizes

- **Two or more instruments.** One round for all of them, never one each: the chains of every rack
  are jobs, and an instrument that is not a rack is one job with its slot's effects. Two plain
  instruments then run side by side, which today they do not. The joined racks finish one after
  another on the callback.
- **No workers** (a computer with few cores, or workers refused): the callback runs the jobs in
  order. The figures are today's. One worker: two cores in the rule.
- **64 to 512 frames.** The round costs the same each time, so it weighs less in a longer period.
  A rack works in parts of 256 frames, so 512 frames take two rounds: 10 µs in 10.7 ms at 48 kHz.
- **96 kHz.** A note costs twice as much and the round does not.

## 5. Safety, and the same sound

| What is written | By whom, when | Why it is safe |
|---|---|---|
| Notes, pedals, expression | the callback, before the round | the round starts with a release, a claim acquires |
| A new set (any knob in a rack) | the app's thread hands it over; the callback takes it as the block begins | workers see one set for the whole round |
| A set that is no longer used | handed back by the callback after the join | no worker can hold it |
| New samples and tables | atomics in each device; the one job that runs the device takes them | one reader at a time, and the round orders them |
| The counter for note numbers | only when a note starts | the callback starts all notes; chains that start their own do not move |
| Clock, tempo, the rack's time | the callback, before the round | each job gets its own copy; today `render_held` changes the one they share |
| The sound, the time it took | the job, in its own memory | the callback reads it after the join |

- **Bit-identical.** A chain does not depend on another while it renders; chokes happen when a
  note starts. The callback adds the chains in today's order, so every sum is the same. All
  threads treat very small numbers alike (`le_flush_denormals`).
- **Memory.** One sound of 256 frames in stereo for each chain that can be a job, 2 KB, made with
  the set and never on an audio thread. 128 chains are 256 KB.
- **Read so far:** the devices' code keeps its state in the instance, and the shared tables I
  found are built once. That is a search, not a proof. Part 1 tests it with the thread checker and
  every device and effect on two threads at once.
- **The workers' stacks** are 512 KB. Part 1 checks that every device fits.

## 6. Parts

Each leaves master working, with its tests. All sizes are estimates.

| Part | What | Lines | What the console must show before it merges |
|---|---|---|---|
| **1** | The round takes a job function. The chains of a rack are jobs, one rack at a time; the job record, its clock. The limiter still counts the sum, so no more notes play yet | 800 | The bench, Crisp Kit without a limit: the whole callback from 238 / 309 to at most 180 / 250. Mars Attacks from 769 / 881 to at most 500 / 620. Cost of the second hand-over with nothing to do: at most 5 µs. In the app, ten minutes with 4 inputs and 3 tracks, Crisp Kit: no dropout, no more late periods than before |
| **2** | The limiter counts the busy time, and where a note lands | 600 | Same bench with limits: at 67 and 106 µs at least as many pads as the table in the first section, and the instruments' slowest 1 % no higher than today. The app, ten minutes in both rigs: no dropout |
| **3** | All instruments in one round, plain ones too; a rack with one chain is opened | 500 | Two instruments at once in both rigs; the six racks at 96 kHz with and without seven loops: fewer late periods than before for the four racks that gain, no more for the other two |

**Part 1 is the smallest that gives most:** every kit takes less time at once. Part 2 turns that
time into more pads.

**Tests in every part:** the same notes with 0, 1, 2 and 3 workers give the same sound bit for
bit, for a kit, nested racks, returns, chokes, an arpeggiator, a knob turned while notes play, and
32 to 512 frames. Each is broken once on purpose to see it fail. Part 2 uses the limiter's test
clock, which counts work and not time.

**Random kits in part 2.** Hundreds of scenes with pads of different costs, strikes, holds, knobs
turned without a note, kits changed while others load, pads added and moved, and late workers. What
must hold in every block: the plan fits the room unless one note is left; the real block does too,
but for three measured blocks and 15 ms after something new, and while a fade runs beside a note
that has waited its 10 ms; no note fades while everything fits; no chain has the cost of another.

**If the console says otherwise**

- The callback falls by less than half of what is calculated: stop after part 1 and look at the
  time jobs take on a worker against the callback (memory that moves between cores). Do not start
  part 2.
- The callback waits for a job that other work holds up: the same risk as with the effects of
  inputs and tracks today. The new round counts its waits apart.

## 7. What is not solved, and what was decided

**Not solved**

- **The large rig and a whole kit.** Crisp Kit with 3.4 pads needs about 105 µs and has 67. About
  40 of the 105 are the reverb and the slot's effects, which stay serial.
- **Mars Attacks, still one note at a time.** Its one note needs about 127 µs.
- **One long row of effects.** Only cheaper or more evenly spread effects help there. Hybrid
  Reverb and Spectral Time first; that is separate work.
- **A note that is dear to start.** What is built when it starts stays on the callback.
- **A worker held up after it took a job.** The callback waits for it, and nothing limits how long.
  The longest wait in a run of 17 s was 267 µs (measured on 2027-01-02, Crisp Kit without a limit),
  so a period with 106 µs of room could take about 370 (calculated). The limiter does not prevent
  it; it only learns from the third such period. The round of effects has the same wait.

**Decided**

1. **The time that is won gives more pads,** not more spare time. The 2.5 already holds the
   safety, and part 1 shows whether it does.
2. **When four pads do not fit, the newest pad wins,** in the large rig too, as today. Whether low
   drums should stay instead is judged by ear after part 2.
