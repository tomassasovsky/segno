---
title: "fix: the notes of the instruments fit the time the console has"
type: fix
date: 2026-12-30
issue: SEG-341
status: approved by the owner on 2026-12-30, with 40 µs set aside
---

<!-- cspell:words arpeggiators Chromatone CPUTIME Daysleeper Kontakt Korg KRONOS -->

## The notes of the instruments fit the time the console has

## In one minute

**Today.** The console counts notes, 32 at most, whatever they cost. Eight notes
of a heavy sound can fill the time by themselves. When the sound is late, for any
reason, the app cuts the notes, shows a message, and waits for Restore.

**With this plan.** The console measures what the notes cost and keeps as many as
fit. When one more does not fit, the oldest fades and the new one starts. No
message, nothing to restore. A late moment with another cause cuts no notes.

**What you notice**

- Light sounds play all or most of their notes in small and middle rigs.
- Heavy sounds keep fewer. With Ed's Rack on only 2 inputs and 2 tracks, more than
  half of the instrument racks play one voice at a time (calculated).
- **Large effects rigs get smaller,** also without an instrument: with Ed's Rack on
  4 inputs, 4 tracks can have it instead of 7. Rigs up to that size do not change.

**What is not solved.** A note can still make the sound late in the fullest rigs, so
"it cannot happen" is not fully met. With Ed's Rack on 4 inputs and 4 tracks it is
2 or 3 of the 38 sounds tried, against 13 today (calculated). In the hardest bench test,
notes of a light sound raised the late periods from 1 to 7 up to 21 to 33 in 5
seconds. A late period is not always heard: the app had 24 in ten minutes, with no
notes and no dropout, in today's fullest rig.

**Approved** by the owner on 2026-12-30, with 40 µs set aside for notes.

### What the owner decided

The answer is the middle column.

**How much room do large rigs give up, so that notes stay in time?**

| | Nothing | **40 µs (chosen)** | 60 µs |
|---|---|---|---|
| **Tracks that can have Ed's Rack, with it on:** | | | |
| nothing else | 8, as today | **7** | 6 |
| 2 inputs | 8 | **6** | 5 |
| 4 inputs | 7 | **4** | 3 |
| an output | 4 | **2** | 1 |
| an output and 2 inputs | 3 | **0** | does not fit |
| **Sounds that can be late, effects at the limit:** | | | |
| of the 38 tried, most of them the heaviest | 6 | **4** | 1 |
| of 167 ordinary ones | 7 | **2** | 2 |
| **Drift, which asks for 20 voices, keeps there** | 4 | **4** | 9 |

The time the effects take was measured in the app on 2026-12-30, in three rigs. The
sounds and the voices are calculated from it, not played. In a rig that fits with
60, 40 gives the same notes: it only allows more rigs.

A saved session with more effects than fit opens with some held off, as today.

## What was measured

On the console, with 1,419 presets of Live's library read by the app's own
reader. All were run once on a Mac to find the heavy ones. Then 313 ran on the
console: the 12 heaviest of each kind and up to 16 others of each, taken at
random. 48 kHz, 32 frames: one period is **667 µs**, and all the sound must be
ready in it.

### What a note costs

µs a period. A voice is what the instrument uses to play a note; some sounds use
two or more for one note.

| Instrument | One voice, ordinary | One voice, heaviest | Whole sound, all its notes, ordinary | Heaviest |
|---|---|---|---|---|
| Electric | 1.3 | 1.5 | 46 | 50 |
| Impulse (2 presets) | 0.6 | 0.6 | 6 | 6 |
| Drift | 3.2 | 3.6 | 66 | 119 |
| Simpler | 4.3 | 30 | 8 | 194 |
| Collision | 4.6 | 13 | 31 | 111 |
| Tension | 5.0 | 8.4 | 63 | 158 |
| Sampler | 5.1 | 31 | 22 | 508 |
| Analog | 5.1 | 6.3 | 43 | 106 |
| Operator | 9.3 | 19 | 45 | 424 |
| Meld | 9.6 | 16 | 12 | 49 |
| Wavetable | 42 | 72 | 63 | 578 |
| Drum rack | 2.6 | 28 | 56 | 584 |
| Instrument rack | 15 | 66 | 134 | 662 |

- **One instrument can fill the period.** The issue says it cannot; that was
  true of the default sounds only. Ten of the 313 use more than the 468 µs that
  are left with no effects at all.
- **The kind of instrument does not give the cost.** Two sounds of one device
  differ by up to 40 times on the Mac. The default Wavetable sound is 9 times
  cheaper than the heaviest.
- **The effects inside an instrument** cost under 1 µs in most presets, 41 µs in
  an ordinary instrument rack and 182 µs in the heaviest drum rack.
- **At 96 kHz** with 64 frames, the period is the same 667 µs and notes cost
  about twice as much.

### Starting notes costs too

This is not in the issue. A Wavetable voice builds its waves when it starts. One
note usually costs up to 170 µs in that one period, on top of what it costs to
hold. A chord starts all its notes in the same period:

| Sound | Holding 8 notes | The period a chord of 8 starts in |
|---|---|---|
| Kitchen Sync (Wavetable) | 135 µs | **1,144 to 1,370 µs** |
| Daysleeper Swells Pad (rack) | 561 µs | 657 to 1,092 µs |
| MPE Synth Lab Kit (drums) | 618 µs | 988 to 1,015 µs |

So a chord on a sound that is cheap to hold can be late by itself. No limit on
the number of notes prevents that.

### Whether the engine can measure it

A prototype of the design below ran on the console in a scratch copy, with 38
presets, most of them the heaviest of their kind, and chords of 8 over held notes.
The worst of all 38:

| Time for notes | Held notes, worst 1 % of periods | The worst period of a chord |
|---|---|---|
| Today, no limit on time | 739 µs | 1,370 µs |
| 187 µs | 206 µs | 317 µs |
| 107 µs | 159 µs | 277 µs |
| 60 µs | 155 µs | 279 µs |
| 60 µs at 96 kHz | 246 µs | 440 µs |

It passes its room in the heaviest sounds, because one note always plays, and one
note of the heaviest racks costs more than 60 µs by itself. What matters is the
whole period: the engine's own 45 µs, the effects, and the worst period of the
sound.

**What the effects take in the app,** measured on the console on 2026-12-30: build
340, 48 kHz, 32 frames, no tracing, no instruments, four takes playing. "Most" is all
but the slowest 0.1 % of the periods, worked out from counts in steps of 83 µs.

| Ed's Rack on | The app's own figure | Most periods | Late | Dropouts |
|---|---|---|---|---|
| 2 inputs, 2 tracks, 1 min | 245 µs | 332 µs | 0 | 0 |
| 4 inputs, 3 tracks, 3 min | 342 | 410 | 0 | 0 |
| 4 inputs, 7 tracks, 10 min | 497 | 516 | 24 | 0 |

One factor does not describe this: it is 1.36, 1.20 and 1.04. **158 µs, plus 0.72 of
the app's figure,** does, within 5 µs in all three. A likely reason: the app has a
fixed cost that the figure leaves out (sound card, screens), and the figure takes the
worst way to share the effects over the cores. This replaces the 1.16 in the note at
`kFxBudgetShare`, which came from a traced run.

Limits of that run: the racks on tracks beyond the fourth had no take, all levels
were at zero, and no screen was changed and no take recorded. Setting up the fullest
rig did cause 49 late periods. There was no rack on an output, and no 96 kHz.

**Which of the 38 sounds can then be late,** calculated: the time of most periods,
plus the worst period of the sound, is over 667 µs.

| Ed's Rack on | Free for notes | Today | With this plan |
|---|---|---|---|
| 2 inputs, 2 tracks | 332 µs | 11 | 0 |
| 4 inputs, 3 tracks | 262 | 12 | 1 |
| 4 inputs, 4 tracks | 233 | 13 | **2 or 3** |
| The limit with 40 µs set aside | 210 | 15 | 4 |
| 4 inputs, 7 tracks | 149 | 21 | 5 |

The two are Mars Attacks and Daysleeper Swells Pad. Chromatone Kit is the third: it
passed with 60 µs of room and not with 40, and this rig has 53. At the limit, Plymouth
Kit and MPE Synth Lab Kit join the first two. It is not every chord: with 4 inputs and 4 tracks,
about 1 in 100 for Mars Attacks. Notes that are held also count. In today's fullest
rig, 40 µs of them would take the late periods from 24 to about 57 in ten minutes,
and 60 µs to about 87. That is why the plan does not let that rig stay.

Then another thread took the core for 1 ms, about every 6 ms, as a late cause
elsewhere would, while four sounds were held:

| The clock used | Periods made late | Held notes cut |
|---|---|---|
| Wall time, first run | 4 to 44 of 3,000 | **in all four sounds** |
| Wall time, second run | 65 to 90 | none |
| The audio thread's own time, first run | 63 to 99 | **none** |
| The audio thread's own time, second run | 30 to 112 | **none** |

The thread's own time (`CLOCK_THREAD_CPUTIME_ID`) stops while another thread has
the core, so such a period is not charged to the notes. Wall time depends on when
the late periods fall. One reading takes 0.34 µs, about 5 µs a period in all for
one instrument, and it is only read for an instrument with notes or with effects,
which go on without notes.

## How the cost is known

| Way | For | Against |
|---|---|---|
| A figure for each preset | Known before the first note | Wrong as soon as a knob moves or the player saves a sound. 1,400 figures to measure again after every change to a device |
| A figure for each device and setting | Known before the first note | Hundreds of settings that multiply each other. One figure a device is wrong by up to 40 times |
| **The engine measures it** | Right for every sound, knob, rack, sample rate and future device, with no table | The first note of a sound starts before its cost is known |

**Pick: the engine measures it.** Its one weakness is small, because notes start
one at a time: the first note always plays, and the second already has a figure.

The effects keep their table. They run all the time, and the app must say whether
one fits before it is added.

### Notes and effects together

The real engine ran on the console with its two effects workers, Ed's Rack on
inputs, tracks and an output, eight tracks playing, and chords of 8 on an Operator
sound. The notes were charged at 1, 1.5 and 2.5 times their cost: at 2.5, they get
the time the effects leave divided by 2.5.

**A quiet console, 25 seconds (37,500 periods) each:**

| Ed's Rack on | Notes charged at | Voices | Late periods | Worst period |
|---|---|---|---|---|
| 4 inputs, 3 tracks | no notes | 0 | 2 | 1,021 µs |
| | 1 | 19 | 1 | 684 |
| | 2.5 | 7 | 0 | 664 |
| 4 inputs, 7 tracks | no notes | 0 | 15 | 1,202 |
| | the least, 60 µs | 5 | 8 | 911 |
| An output, 1 input, 4 tracks | no notes | 0 | 6 | 822 |
| | the least, 60 µs | 6 | 2 | 773 |

The late periods here do not come from the notes: there are as many without them.
In shorter runs, charge 1.5 looked the same. If this were all, 1 would do.

**With a copy of 8 MB sixty times a second on another core,** about one full screen
for each picture drawn, 5 seconds (7,500 periods) each. Late periods, and the
worst:

| Ed's Rack on | No notes | Charged at 1 | 1.5 | 2.5 |
|---|---|---|---|---|
| Nothing | not run | 15, 841 µs | not run | 0, 503 µs |
| 2 inputs, 2 tracks | 0, 634 µs | **232, 1,455** | 29, 1,254 | 1 to 2, 1,189 |
| 4 inputs, 3 tracks | 1 to 7, 1,035 | **164, 1,426** | 48, 1,338 | 21 to 33, 1,647 |
| An output | not run | 12, 704 | not run | 0, 512 |

**So 2.5 stays.** When the memory is busy, everything on the audio thread takes
longer, one thing after another, and 1 leaves no room for it. In this test 1.5 is
too low; between 1.5 and 2.5 nothing was tried. 2.5 is not free of late periods
either: with 4 inputs and 3 tracks, notes raise them from 1 to 7 up to 21 to 33.

In today's fullest rig, 4 inputs and 7 tracks, the same copying gives 64 to 87 late
periods with no notes, 80 to 95 with 30 µs of notes and 124 to 160 with 60 µs: about
double, with a light sound. The app played eight tracks of effects for ten minutes
with no dropout (the note at `kFxSerialFactor`), so this copying is harder on the
engine than the app was then.

**One very dear note in the fullest rig is late sometimes.** With a Wavetable sound
made to cost 140 µs a voice, twice the dearest real one, 4 inputs and 7 tracks had
120 late periods of 37,500, against 5 without notes. Unlimited, as today, every
period was late.

**What a bench without the app cannot show:**

- The sound card, the drawing of the screens, a change of screen, and a take being
  recorded. The copying only stands in for the drawing.
- The app's priority. The bench ran at 20 beside the app, which was idle, and the
  app uses 80. Anything above 20 could interrupt the bench. That may be where the
  single late periods come from, but it was not shown.
- Real presets. These were two sounds made from settings, one light and one heavy.

So the bench can say which charge is better than another, not that the app has no
late period. The console check in the app decides that.

## How the time is shared

The effects say what they need, as today. The notes have the rest, and never less
than what is set aside for them.

> time for notes = (whole budget − effects' load) ÷ 2.5

- **40 µs are set aside,** for a period of 667 µs, and scale with it
  (`kNotesReserveUs` in `fx_cost.dart`). The effects then have 368 µs of today's
  468, because the 40 count 2.5 times. It is set aside with or without an
  instrument, so adding one never fails and never switches an effect off.
- **The 2.5** is today's `kFxSerialFactor`, used for notes too. They run on the
  audio thread, before the effects are shared out over three cores.
- **The engine's own clock readings count.** They take about 5 µs a period for each
  instrument that plays. The last one is read at the end, so the others are part of
  what is measured, and they leave less for notes.
- The looper repository works the time out where it works out the effects' load. It
  gives the engine one number, in nanoseconds a frame, at start and whenever it
  changes, and **before** an effect that makes it smaller, so the notes give way
  first. More time is given only once the engine no longer runs the effect that
  left, at the next look at the engine (every 16 ms).

**The ways that were compared,** with the effects at the limit each one allows.
Calculated.

| Set aside | Tracks beside 4 inputs | Of 38, can be late | Of 167 ordinary | Of 146 heaviest | Ordinary sounds that lose notes there |
|---|---|---|---|---|---|
| Nothing, 60 µs from the spare time | 7 | 6 | 7 | 16 | 43 % |
| Nothing, 40 µs from the spare time | 7 | 6 | 7 | 16 | 63 % |
| 20 µs, and 20 from the spare time | 6 | 5 | 3 | 8 | 63 % |
| **40 µs** | **4** | **4** | **2** | **3** | 63 % |
| 60 µs | 3 | 1 | 2 | 0 | 43 % |

- **Below 40, ordinary sounds become late too.** From 40 to 60 they do not get better:
  the two that are left are racks whose one note costs too much.
- **What 60 would add** is three of the heaviest of the 38 in time at the limit. It
  would cost one or two tracks in most large rigs.
- **Keeping every rig** was the aim, and these figures do not support it: the notes
  would more than double the late periods of the fullest rig.
- In a rig that fits with 60, the notes have the same time with 40. The 63 % is only
  for the larger rigs that 60 would refuse.

### How many voices each sound keeps

**Calculated,** not played, from the measured costs, with 2.5, part 3 below and 5 µs
for the clock. Each cell says how many voices sound of those the sound asks for. The
prototype kept a few less in some heavy sounds.

**Ordinary sounds,** the middle one of up to 16 taken at random:

| Instrument | No effects (187 µs) | Ed's Rack on 2 inputs, 2 tracks (107 µs) | 4 inputs, 3 tracks (69 µs) | 4 inputs, 4 tracks (53 µs) | The least (40 µs) |
|---|---|---|---|---|---|
| Electric | 32 of 32 | 32 of 32 | 32 of 32 | 31 of 32 | 21 of 32 |
| Drift | 20 of 20 | 18 of 20 | 12 of 20 | 6 of 20 | 4 of 20 |
| Analog | 8 of 8 | 8 of 8 | 8 of 8 | 5 of 8 | 3 of 8 |
| Tension | 12 of 12 | 12 of 12 | 6 of 12 | 3 of 12 | 2 of 12 |
| Collision | 6 of 6 | 6 of 6 | 6 of 6 | 6 of 6 | 5 of 6 |
| Sampler | 5 of 5 | 5 of 5 | 4 of 5 | 4 of 5 | 3 of 5 |
| Simpler | 1 of 1 | 1 of 1 | 1 of 1 | 1 of 1 | 1 of 1 |
| Operator | 7 of 7 | 6 of 7 | 4 of 7 | 2 of 7 | 1 of 7 |
| Drum rack | 14 of 15 | 14 of 15 | 13 of 15 | 10 of 15 | 5 of 15 |
| Wavetable | 1 of 1 | 1 of 1 | 1 of 1 | 1 of 1 | 1 of 1 |
| Instrument rack | 3 of 4 | 1 of 4 | 1 of 4 | 1 of 4 | 1 of 4 |
| **Sounds that lose any note** | 10 % | 20 % | 37 % | 50 % | 63 % |

**The heaviest sounds,** the middle one of the 12 heaviest:

| Instrument | No effects (187 µs) | 2 inputs, 2 tracks (107 µs) | 4 inputs, 3 tracks (69 µs) | 4 inputs, 4 tracks (53 µs) | The least (40 µs) |
|---|---|---|---|---|---|
| Electric | 32 of 32 | 32 of 32 | 32 of 32 | 28 of 32 | 19 of 32 |
| Drift | 32 of 32 | 27 of 32 | 16 of 32 | 12 of 32 | 8 of 32 |
| Analog | 16 of 16 | 14 of 16 | 7 of 16 | 5 of 16 | 3 of 16 |
| Tension | 12 of 12 | 12 of 12 | 7 of 12 | 4 of 12 | 2 of 12 |
| Collision | 11 of 11 | 9 of 11 | 7 of 11 | 5 of 11 | 3 of 11 |
| Sampler | 16 of 16 | 16 of 16 | 10 of 16 | 7 of 16 | 5 of 16 |
| Simpler | 12 of 12 | 12 of 12 | 9 of 12 | 4 of 12 | 2 of 12 |
| Operator | 12 of 28 | 5 of 28 | 2 of 28 | 1 of 28 | 1 of 28 |
| Drum rack | 4 of 20 | 1 of 20 | 1 of 20 | 1 of 20 | 1 of 20 |
| Wavetable | 4 of 8 | 1 of 8 | 1 of 8 | 1 of 8 | 1 of 8 |
| Instrument rack | 1 of 14 | 1 of 14 | 1 of 14 | 1 of 14 | 1 of 14 |

**Many racks play one voice at a time,** also in middle rigs. Of the instrument racks
that ask for more, 7 of 12 ordinary ones and 10 of 12 heavy ones do so with Ed's Rack
on 2 inputs and 2 tracks. Of the drum racks, 2 of 16 and 10 of 12.

The heavy sounds do not play all their notes well today either: they make the sound
late, and the app then cuts them to 24, 18, 13, 9 and 8.

**To give Wavetable more notes**, its code has to get cheaper. A voice costs 13
times a Drift voice, and it runs one sample of one voice at a time where Drift
runs four voices together. That is separate work, worth an issue after this one.

### The cases

| Case | What happens |
|---|---|
| Effects added after instruments | The effect is admitted by its own budget. The notes get less time, and the oldest fade within 5 ms if they no longer fit |
| An effect that does not fit | Refused, as today |
| An instrument rack loaded into a full rig | It loads. Its notes share the time set aside |
| Sample rate or buffer changed | The effects are checked as today. The time for notes is worked out again before the sound starts, and the measured costs start from nothing |
| Several instruments | One time for all of them, one order of age, as the 32 is today |
| A take that is over the budget (never refused) | The notes keep the time set aside |

## How the engine keeps to it

`enforce_voice_budget` bounds time instead of a count. All of this is in one new
file, `instrument_budget.c`, called from `engine_instruments.c`.

1. **Measure.** Each period, for each instrument: the time of its voices, divided
   by the voices that sound or fade; the time of its effects; and in a period
   where a note starts, what that added. Each figure is the third largest of the
   last 16. Two odd periods change nothing, and a real rise counts after three.
   With fewer than three measurements the cost is not known, so an odd period
   right at the start fades nothing either.
   The devices that work in blocks of 1 ms do nothing in some periods, so an
   average or a minimum would be too low.
2. **Segno's own patches** (piano, synth bass and the rest) are rendered together
   by one synth, so they count as one more instrument with one figure.
3. **Predict.** Voices that sound, voices that fade, the instrument's effects, the
   clock readings and one start must fit the time for notes.
4. **A new note goes into a line,** and one leaves it for each 32 frames.
   - If it fits, it starts.
   - If not, the oldest notes fade, enough for every note in the line, and it
     waits while they do: 1 to 5 ms, by the device.
   - **If it would not fit even alone,** fading everything would not help. Then only
     notes of its own instrument fade for it, and it starts. A pad on another
     instrument plays on. That period can cost what the other notes had, at most
     the whole time for notes, and this note.
   - It starts anyway when no fade is running, or after 10 ms. So the line always
     moves, also when a string or a body rings on that nothing can fade.
   - A sound whose cost is not known is charged 20 µs a voice, or the least one
     took so far if that is less. Its second note waits for the third measurement,
     at most 10 ms. Without even one measurement it waits at most 1,536 frames
     (32 ms at 48 kHz), which is three periods of 512, the largest the app offers;
     then it starts at the 20 µs. So a sound that is never measured cannot stop the
     line. Until then none of its waiting notes is dropped and nothing
     fades for them: with 40 µs of room, the 20 µs would leave 2 notes of the first
     chord of 8 on any sound, however light. The last note of such a chord starts
     6.7 ms late with periods of 32 frames, 9.3 with 64, 10.7 with 128, 5.3 with
     256 and 10.7 with 512 (calculated with the test clock, at 48 kHz).
   - **A release goes into the line only if its own key or pedal is still waiting
     there,** or if a pedal press waits there and its key sounds: done at once, it
     would overtake the pedal, which then would not hold the note. Every other
     release is done at once. This matters because every
     controller message below 64 releases notes and the pedal for its controller
     (`le_instruments_midi_event`), so one turn of a knob would fill the line. A
     pedal press waits while anything is in the line, so it cannot overtake an
     earlier note-off. A short drum hit still sounds.
   - If the line holds more notes than can sound together, the oldest of them do
     not start. The newest win, as today.
   - **When the line is full,** the oldest note does not start, and what waited
     behind it happens in its order up to the next note. Its release stays in the
     line, because the same key can also hold a note that already sounds. No note
     can stick.
   - **Notes that do not fit even alone share one place,** whatever plays them: one
     of them sounds at a time.
5. **A mono sound takes the voice it already plays.** Its new note adds no voice,
   so nothing fades for it, and legato and glide stay as they are. Each device
   gets two functions: how many voices its next note adds, and how many that
   notes started play and do not fade. What runs on without a voice does not
   count: Electric's output stage runs for 3 s after the sound is loaded, and the
   body of a Tension string rings on. It takes 0 to 1.1 µs of 32 frames on a Mac.
6. **Which note goes first:** the order of today. The oldest that was let go or
   is held by the pedal, then the oldest that is held, over all instruments.
7. **No click:** each device's own fade, as today. A fading voice is charged until
   it ends, which today it is not.
8. **One note always plays,** whatever it costs.

The line is an array of 512 events, made with the engine. Nothing on the audio
thread waits, locks or allocates. A note "waits" only by staying in the line until
a later period.

Notes a rack makes itself (arpeggiators, chords) start at once, at their exact
place. They are measured like any other, and the oldest notes fade in the next
period if they do not fit. The prototype did the same.

Clearing the sound, removing an instrument, changing its sound and unplugging a
MIDI port also clear its notes from the line. "Is this key held" looks in the line
too. A call with 0 frames does nothing here.

With no room set, nothing is bounded and every note starts at once, so the tests
that compare exact samples do not change.

## What is removed

- `_watchOverload`, `polyphonyReductions`, `restoreVoiceLimit`,
  `minimumVoiceLimit` and `defaultVoiceLimit` in
  `packages/instrument_repository/lib/src/instrument_repository.dart`;
  `voiceLimit` and `voiceLimitReduced` in its state; the line in its README.
- `_PolyphonyLine` in `lib/instruments/view/instrument_card.dart`,
  `restoreVoiceLimit` in the cubit, and `instrumentsPolyphonyReduced` and
  `instrumentsRestore` in both languages.
- `le_engine_set_voice_limit`, its command, `voice_limit` in the snapshot, and
  the simulated engine's copy. Each device keeps its own number of voices, which
  is part of the sound.
- Their tests, in the repository, the cubit and the engine package.

**When a period is late for another cause** (SEG-90), the engine counts it as
today, and nothing else happens. No code reads that counter to change notes.

## How others do it

- **Korg KRONOS** is the closest: effects and voices share one processor, the
  number of voices depends on what each sound costs, and the instrument lowers it
  by itself when needed. The player has nothing to do; a page shows the load.
  ([Operation Guide, "About polyphony"](https://myweb.liu.edu/jmeschi/kronos/KRONOS_Op_Guide_E10.pdf))
- **Access Virus TI**: the number of voices depends on the features a sound uses,
  and playing notes are taken for new ones when it is full.
  ([Sound on Sound](https://www.soundonsound.com/reviews/access-virus-ti))
- **Kontakt** ends voices when the processor is close to its limit, and lets the
  player choose how strict it is.
  ([Options](https://docs.native-instruments.com/online-guides/kontakt-player-manual/en/options-dialog))

This plan does what KRONOS does. It leaves out Kontakt's choice.

## Where it meets SEG-330

SEG-330 (effects ask before they take memory) changes the same file. This plan has
no rule about memory.

- Both touch loading a sound in `engine_instruments.c`: SEG-330 asks for all its
  memory there; this plan clears the measured costs and the line when a new sound
  arrives. **SEG-330 goes first**, and this work starts from it.
- SEG-330 frees replaced effects at the next poll, as a replaced rack is today.
  The measuring reads an instrument's effects on the audio thread only, before
  they are given back, so it never sees freed ones.

## Rejected

| Idea | Why not |
|---|---|
| Keep `_watchOverload` and make it smarter | It acts after the sound was late, and cannot tell why |
| A lower fixed number of notes | Cuts Drift, which is cheap, to protect Wavetable |
| Shorter fades instead of a line | A cut inside one period clicks, and a chord would still start all at once |
| Keep every rig, with the notes in the spare time | 6 of the 38 sounds and 7 of 167 ordinary ones could be late at the limit, and notes would more than double the late periods of the fullest rig. It is the first choice in the table at the top |
| Set it aside only when there is an instrument | Adding one to a full rig would then fail or switch effects off |
| Charge notes at 1 | Up to 232 late periods in 5 seconds when the memory is busy, against 1 or 2 at 2.5 |
| Use the time of the whole callback | It includes every other late cause, so it would cut notes for them |
| Render instruments on the other cores, now | More notes, but more late periods in the bench. The next step after this plan, if one measurement allows it. See below |
| A setting for how strict it is | One more thing to choose, for a case that should not exist |

### Rendering the notes on the other cores

Tried in the prototype, for Wavetable and Operator.

**The order in a period.** The sound of an instrument is read by the loop that
records and mixes the tracks, by the chain of an input that monitors it, and by a
track that carries it live. The loop comes first, and the effects go to the other
cores after it. So the notes need a round of their own before the loop: the
callback starts the notes, hands out the voices, waits for all of them, adds them
up in a fixed order, and runs the instrument's effects.

- **Delay:** none. It all stays inside the period.
- **The same sound:** yes, to the bit, with both devices, if each voice has its own
  buffer. So the tests that compare exact samples would hold.
- **Speed:** 8 heavy Wavetable voices went from 1,164 to 446 µs for a typical whole
  period, and 30 Operator voices from 347 to 165.
- **It needs the 2.5 as well.** At 1, with the memory busy, it had 20 to 21 late
  periods with Ed's Rack on 2 inputs and 2 tracks, and 105 to 115 on 4 and 3. At 2.5
  it had 8 and 22. The audio thread alone had 1 to 2 and 21 to 33 there, with fewer
  voices: 8 to 10 against 18, and 4 to 5 against 7.

**It gives more notes.** Sounds that lose any note, calculated:

| | No effects | 2 inputs, 2 tracks | 4 inputs, 3 tracks | The least (40 µs) |
|---|---|---|---|---|
| Ordinary, this plan | 10 % | 20 % | 37 % | 63 % |
| Wavetable, Operator and racks on three cores | 7 % | 16 % | 35 % | 57 % |
| **Every instrument on three cores** | 7 % | 11 % | **20 %** | **42 %** |
| Heaviest, this plan | 37 % | 64 % | 78 % | 92 % |
| Wavetable, Operator and racks on three cores | 24 % | 64 % | 78 % | 92 % |
| **Every instrument on three cores** | 21 % | 35 % | **47 %** | **79 %** |

So three instruments are not worth it, and all of them are: with 4 inputs and 3
tracks, about half as many ordinary sounds lose notes. The rows for racks assume one
core for each chain. Only Wavetable and Operator were built.

**Why it is not in this plan all the same**

- **It had more late periods.** In twelve quiet runs each, 54,000 periods in all, it
  had 58, and the audio thread alone 6. The period waits for two more threads, once
  more each time. The bench ran at a low priority, so this may not hold in the app.
  But the rule here is that notes do not make the sound late, and today's evidence
  is against it.
- **It does not remove the clicks that are left.** They come from one note that costs
  too much. One voice stays on one core, and so does its start.
- **It does not replace this plan.** The limit, the line, what fades, the time set
  aside and the whole app part stay. What changes is measuring and predicting: the
  audio thread's own clock does not see work done on another core. Each job would
  read the clock of the thread it runs on, and the prediction would share the sum
  over three cores.
- **Cost:** an estimate of 1,000 to 1,500 lines. The sampler and Meld start waiting
  notes in the middle of a block, so their voices cannot simply be handed out.

**The next step after this plan,** in its own issue: measure it at the app's own
priority, with Wavetable and Operator as in the prototype. If it has no more late
periods than the audio thread alone, build it one instrument at a time. Each works
alone, because one not yet moved stays on the audio thread.

## The parts

| Part | What | Lines, about |
|---|---|---|
| 1. Engine | `instrument_budget.c`, the line, the room command, native tests. Until a room is set the count of 32 stays, so nothing changes for the player | 1,700, in three pull requests: the devices (400), the budget (1,150), and the tests for the address and thread checkers (150) |
| 2. App | The time set aside, sending the room, and everything in "What is removed", the count of 32 with it | 700, mostly removed |
| 3. Wavetable starts | Unison voices that need the same wave copy it instead of building it again. The sound is the same to the bit | 100 |

Then the console check in the app. Part 3 is separate
because it stands alone: it takes an ordinary Wavetable start from 60 µs to 24 µs,
so fewer notes are given up for it.

## Tests

**Native**, with the test clock the engine already has, so the machine's speed
does not matter:

- With voices of a known cost, the notes that sound never cost more than the room,
  for one device, two devices, a rack and a drum rack.
- The order: let go first, then the oldest held, across instruments.
- A note dearer than the room, while another instrument holds a pad: the pad plays
  on, and only the note's own instrument gives notes up.
- A knob turned from 127 to 0 while notes wait: nothing enters the line. A line full
  of presses and their releases, then one more note: the oldest note does not
  start, its release stays, and no note is stuck.
- The clock readings count: with a clock that costs time, fewer notes are kept.
- 32 notes in one block: one starts for each 32 frames, the newest that fit are
  the ones that sound, and none waits more than 10 ms and its turn.
- The first note of a second instrument while the first holds notes; a note that
  waits while a string rings on; a line full of notes, then their note-offs. No
  note is stuck.
- Every device after its sound is loaded: it counts no voice before its first
  note, which starts at once.
- A sound whose time always reads 0: its second note and another instrument's note
  behind it start within 1,536 frames and their turn, with periods of 32 to 512.
- Legato and glide on a mono sound in a small room: the same to the bit as with no
  limit.
- Patches beside a device: both are counted, and the oldest goes first.
- An arpeggiator in a rack in a small room keeps its timing.
- A note-off that arrives while its note is in the line: the note sounds, then
  ends.
- One period measured at 100 times its cost, then two: no note fades. The same for
  the first measurements of a new sound, beside a pad.
- A chord of 8 on a new sound, light or heavy, starts complete where it fits, with
  periods of 32 to 512 frames.
- A note dearer than the room still plays, alone.
- A smaller room fades the oldest notes and leaves no step in the sound.
- Changing the sound, clearing it, unplugging MIDI and replacing a rack with notes
  in the line: nothing is stuck and nothing plays late. Run with the address and
  thread checkers.
- With no room set, the sound is the same to the bit as before. A call with 0
  frames fades nothing.

**Dart**: the effects' budget without the time set aside; the time for notes with no
effects, with some, at the limit and over it; the room sent at start, before
an effect lands, and after a sample rate change; a late period changes nothing in
the instruments' state.

**On the console:**

1. `bench_instruments` gains a scenario that needs no Live files: Wavetable with
   both oscillators, 8 unison voices, both filters and every modulation on. On a
   Mac it costs about 1.2 times the heaviest Wavetable preset. Chords of 8 for a
   minute must have no period over the budget. **It fails today**: that preset
   alone takes 578 µs to hold.
2. The same with another thread that takes the core for 1 ms: held notes stay.
3. In the app, for ten minutes each with a take recorded and a screen change:
   Ed's Rack on two inputs and two tracks and on four and four, three times with no
   notes, then with that sound, a heavy rack and a heavy drum rack. No dropout, and
   no more late periods than the highest of the three runs without notes. If there
   are more, the time set aside or the factor goes up before the release.
4. In the largest rig: Crisp Kit, whose effects alone cost 195 µs; eight
   instruments at once; and a change to a heavier sound while notes are held.

## Limits that remain

- **A note can still make the sound late in the fullest rigs.** One note always
  plays, and one note of Mars Attacks takes up to 279 µs in a period at 48 kHz. On
  paper that is 2 or 3 of the 38 sounds with Ed's Rack on 4 inputs and 4 tracks, and 4
  with the effects at the limit. At 96 kHz notes cost twice as much, up to 440 µs,
  and the app was not measured there. More sounds will be late.
- **Some things were not measured in the app:** a rack on an output, a screen change,
  a take being recorded, and any rig between 4 inputs with 3 tracks and with 7.
  There the line through the three rigs is used.
- **The effects of an instrument are not notes, and fading notes does not make
  them cheaper.** In 18 of the 313 presets they cost more than 60 µs, and in two
  drum kits about 190 µs.
- **Two of 28 instrument racks** cost over 300 µs to start one key, because the key
  plays a chord. If the console check finds them late, a rack gets a line of its
  own.
- **An instrument costs a little while silent:** 3 to 10 µs. Eight of them can use
  all of 40 µs.
- **After a heavier sound or knob arrives, the figure is right after three
  periods,** 2 ms. With the effects at the limit, 210 µs are free for that and the notes together.
- **The thread's own time also grows when the other cores keep the memory busy,**
  and may include work the system does in an interrupt. The third largest of 16
  covers short ones. When it lasts, the notes measure dearer and fewer are kept.
- **Why the owner's console was late that evening is still not known.** Chords on
  heavy sounds are enough to explain it, but nothing was logged.
- 1,419 presets were read here and 1,981 in SEG-330. The difference was not looked
  into. 97 made no sound in the Mac run: most are Meld sounds that the test struck
  with 24 notes at once. The Meld figures come from the 13 that did sound and
  can be low for the rest.

## Acceptance criteria

- [ ] No setting, message or button about the number of notes remains.
- [ ] The console scenario fails before parts 1 and 2, and passes after.
- [ ] Ten minutes in the app with the heavy sounds, with Ed's Rack on two inputs and
      two tracks and on four and four: no dropout, and no more late periods than the
      highest of three runs without notes.
- [ ] A late period with another cause leaves every held note playing.
- [ ] At 48 kHz, a chord on each of the 38 sounds tested here, with Ed's Rack on four
      inputs and four tracks: no dropout. Those with a late period are written down.
- [ ] No note starts more than 10 ms and its turn in the chord late, or 32 ms and its
      turn on a sound that was never measured.
- [ ] Ed's Rack on four inputs and four tracks still fits, with and without an
      instrument. On four inputs and five tracks it is refused.
- [ ] A note too dear for the room fades no note of another instrument.
- [ ] The default Electric and Analog sounds keep all their notes over Ed's Rack
      on two inputs and two tracks.
- [ ] With no room set, every existing sound test passes unchanged.
