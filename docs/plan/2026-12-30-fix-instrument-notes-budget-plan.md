---
title: "fix: the notes of the instruments fit the time the console has"
type: fix
date: 2026-12-30
issue: SEG-341
status: waiting for the owner's approval
---

<!-- cspell:words KRONOS Kontakt -->

## The notes of the instruments fit the time the console has

## In one minute

**Today.** The console counts notes: 32 at most, whatever they cost. A light
sound can play 32 easily. Eight notes of a heavy one fill the time by
themselves. When the sound is late, for any reason, the app cuts the number of
notes by a quarter, shows a message, and stays there until you press Restore.

**With this plan.** The console measures what the notes cost while they play, and
keeps as many as fit. When one more does not fit, the oldest note fades out and
the new one starts. There is no message and nothing to restore. A late moment
with another cause does not cut notes.

**What changes when you play**

- In small and middle rigs, most light sounds (Drift, Electric, Analog, Operator,
  samplers) play all their notes, and can pass 32.
- Heavy sounds (many Wavetable sounds, big racks) keep fewer notes than they ask
  for. The more effects are on, the fewer.
- The notes of a chord start one after another, 0.7 ms apart. A MIDI cable spreads
  them about as much. When old notes must fade first, a note can start up to
  12 ms late.

**What it costs.** Some time is always set aside for notes, so an instrument can
play in any rig. That time comes from the effects, whether or not there is an
instrument. Rigs with one or two racks do not notice. Large ones get smaller, and
those with a rack on an output lose the most.

**Recommended:** approve it with 60 µs set aside.

### What only the owner can decide

**How much time to set aside for notes.** The first rows say on how many tracks
Ed's Rack still fits, beside the rig named. The last ones say what an ordinary
sound keeps in the largest rigs.

| | Today | 40 µs | **60 µs** | 80 µs |
|---|---|---|---|---|
| No other effects | 8 tracks | 7 | **6** | 5 |
| Ed's Rack on 2 inputs | 8 | 6 | **5** | 3 |
| Ed's Rack on 4 inputs | 7 | 4 | **3** | 2 |
| Ed's Rack on an output | 4 | 2 | **1** | 0 |
| On an output and 2 inputs | 3 | 0 | **does not fit** | does not fit |
| Drift keeps | | 8 voices | **12** | 16 |
| Analog keeps | | 4 | **6** | 8 |
| Operator keeps | | 2 | **4** | 4 |
| Wavetable and instrument racks keep | | 1 | **1** | 1 |

60 is recommended because it is the smallest of the three that kept every sound
tested in time at 48 kHz. With 40, the two heaviest racks were late in the largest
rig.

A saved session with more effects than fit opens with some of them held off, as
it does today when it does not fit.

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
whole period. With the engine's own 45 µs and the largest effects rig that still
fits, the worst sound reaches 642 of 667 µs at 48 kHz. Today 11 of the 38 would
pass 667 there. At 96 kHz two racks still pass it (see the limits). These are sums
of separate measurements, not a run of the app.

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
one instrument, and it is only read for an instrument with notes.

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

## How the time is shared

The effects say what they need, as today. The notes have the rest, and never less
than the amount set aside.

- `fx_cost.dart` gains `kNotesReserveUs = 60` for a 667 µs period, scaled with
  the period. `fxBudgetNs` gives the effects their budget without it, times the
  factor below: 150 of 468 µs. It is set aside whether or not there is an
  instrument, so adding one never fails and never switches an effect off.
- **The time for notes** is what the effects leave of the whole budget, and at
  least the reserve. The looper repository works it out where it works out the
  effects' load, and gives the engine one number, in nanoseconds a frame, at
  start and whenever it changes.
- The room goes to the engine **before** an effect that makes it smaller, so the
  notes give way first.

**A nanosecond on the audio thread is worth more than one on the other cores.**
Instruments render on the audio thread, before the effects are shared out over
three cores. The app already charges effects there 2.5 times their cost
(`kFxSerialFactor`), from runs on the console before #1914 removed most of what
made the callback late. The plan starts from the same 2.5 for notes. The console
check at the end measures it again, for notes and effects together. If it goes
down, the effects get back part of what the reserve takes, and the notes get more.

### How many voices each sound keeps

Calculated from the measured costs, with today's factor of 2.5. Each cell is an
ordinary sound, then the middle one of the 12 heaviest. The prototype kept a few
less in some heavy sounds.

| Instrument | Asks for | No effects (187 µs) | Ed's Rack on 2 inputs and 2 tracks (107 µs) | The largest effects rig (60 µs) |
|---|---|---|---|---|
| Electric | 32 / 32 | 32 / 32 | 32 / 32 | 32 / 32 |
| Drift | 20 / 32 | 20 / 32 | 18 / 29 | 12 / 15 |
| Analog | 8 / 16 | 8 / 16 | 8 / 14 | 6 / 7 |
| Tension | 12 / 12 | 12 / 12 | 12 / 12 | 4 / 5 |
| Collision | 6 / 11 | 6 / 11 | 6 / 11 | 6 / 6 |
| Sampler | 5 / 16 | 5 / 16 | 5 / 16 | 5 / 10 |
| Simpler | 1 / 12 | 1 / 12 | 1 / 12 | 1 / 10 |
| Operator | 7 / 28 | 7 / 13 | 6 / 6 | 4 / 2 |
| Drum rack | 15 / 20 | 14 / 4 | 14 / 1 | 10 / 1 |
| Wavetable | 1 / 8 | 1 / 3 | 1 / 1 | 1 / 1 |
| Instrument rack | 4 / 14 | 2 / 1 | 1 / 1 | 1 / 1 |

If the console check shows that notes can be charged at 1, the middle rig has
269 µs and the empty one 468 µs. The middle one of the heaviest Wavetable sounds
then keeps 5 and 8 voices, and of the heaviest racks 3 and 10.

These heavy sounds do not play all their notes well today either: they make the
sound late, and the app then cuts them to 24, 18, 13, 9 and 8.

**To give Wavetable more notes**, its code has to get cheaper. A voice costs 13
times a Drift voice, and it runs one sample of one voice at a time where Drift
runs four voices together. That is separate work, worth an issue after this one.

### The cases

| Case | What happens |
|---|---|
| Effects added after instruments | The effect is admitted by its own budget. The notes get less time, and the oldest fade within 5 ms if they no longer fit |
| An effect that does not fit | Refused, as today |
| A rack loaded into a full rig | It loads. Its notes share the reserve |
| Sample rate or buffer changed | The effects are checked as today. The time for notes is worked out again before the sound starts, and the measured costs start from nothing |
| Several instruments | One time for all of them, one order of age, as the 32 is today |
| A take that is over the budget (never refused) | The notes keep the reserve |

## How the engine keeps to it

`enforce_voice_budget` bounds time instead of a count. All of this is in one new
file, `instrument_budget.c`, called from `engine_instruments.c`.

1. **Measure.** Each period, for each instrument: the time of its voices, divided
   by the voices that sound or fade; the time of its effects; and in a period
   where a note starts, what that added. Each figure is the third largest of the
   last 16. Two odd periods change nothing, and a real rise counts after three.
   The devices that work in blocks of 1 ms do nothing in some periods, so an
   average or a minimum would be too low.
2. **Segno's own patches** (piano, synth bass and the rest) are rendered together
   by one synth, so they count as one more instrument with one figure.
3. **Predict.** Voices that sound, voices that fade, the instrument's effects and
   one start must fit the time for notes.
4. **A new note goes into a line,** and one leaves it for each 32 frames.
   - If it fits, it starts.
   - If not, the oldest notes fade, enough for every note in the line, and it
     waits while they do: 1 to 5 ms, by the device.
   - It starts anyway when no fade is running, or after 10 ms. So the line always
     moves, also when a string or a body rings on that nothing can fade.
   - A sound not measured yet is charged 20 µs a voice. Its second note waits for
     the first measurement, one or two periods.
   - Note-offs and the sustain pedal go through the same line while it holds
     anything, so nothing overtakes. A short drum hit still sounds.
   - If the line holds more notes than can sound together, the oldest of them do
     not start. The newest win, as today. A full line gives up its oldest note,
     never a note-off.
5. **A mono sound takes the voice it already plays.** Its new note adds no voice,
   so nothing fades for it, and legato and glide stay as they are. Each device
   gets one function that says how many voices its next note adds.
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
| Set time aside only when there is an instrument | Adding one to a full rig would then fail or switch effects off |
| Use the time of the whole callback | It includes every other late cause, so it would cut notes for them |
| Render instruments on the other cores | It would give more notes, but a track that records an instrument needs its sound first, so the order of all the work changes. Not needed to stop the late periods |
| A setting for how strict it is | One more thing to choose, for a case that should not exist |

## The parts

| Part | What | Lines, about |
|---|---|---|
| 1. Engine | `instrument_budget.c`, the line, the room command, native tests. Until a room is set the count of 32 stays, so nothing changes for the player | 800 |
| 2. App | The reserve, sending the room, and everything in "What is removed", the count of 32 with it | 700, mostly removed |
| 3. Wavetable starts | Unison voices that need the same wave copy it instead of building it again. The sound is the same to the bit | 100 |

Then the console check, which sets the factor for notes. Part 3 is separate
because it stands alone: it takes an ordinary Wavetable start from 60 µs to 24 µs,
so fewer notes are given up for it.

## Tests

**Native**, with the test clock the engine already has, so the machine's speed
does not matter:

- With voices of a known cost, the notes that sound never cost more than the room,
  for one device, two devices, a rack and a drum rack.
- The order: let go first, then the oldest held, across instruments.
- 32 notes in one block: one starts for each 32 frames, the newest that fit are
  the ones that sound, and none waits more than 10 ms and its turn.
- The first note of a second instrument while the first holds notes; a note that
  waits while a string rings on; a line full of notes, then their note-offs. No
  note is stuck.
- Legato and glide on a mono sound in a small room: the same to the bit as with no
  limit.
- Patches beside a device: both are counted, and the oldest goes first.
- An arpeggiator in a rack in a small room keeps its timing.
- A note-off that arrives while its note is in the line: the note sounds, then
  ends.
- One period measured at 100 times its cost, then two: no note fades.
- A note dearer than the room still plays, alone.
- A smaller room fades the oldest notes and leaves no step in the sound.
- Changing the sound, clearing it, unplugging MIDI and replacing a rack with notes
  in the line: nothing is stuck and nothing plays late. Run with the address and
  thread checkers.
- With no room set, the sound is the same to the bit as before. A call with 0
  frames fades nothing.

**Dart**: the effects' budget without the reserve; the room sent at start, before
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
   Ed's Rack on four inputs and three tracks, and Ed's Rack on two inputs and two
   tracks, with that sound, a heavy rack and a heavy drum rack. No late period.
   Run at factor 2.5 first, then lower until one is late, and keep the step
   before.
4. In the largest rig: Crisp Kit, whose effects alone cost 195 µs; eight
   instruments at once; and a change to a heavier sound while notes are held.

## Limits that remain

- **The heaviest racks in the largest effects rigs can still be late.** One note
  always plays, and one note of Mars Attacks or Daysleeper Swells Pad takes 240 to
  280 µs to start at 48 kHz and up to 440 µs at 96 kHz. At 48 kHz they fit with
  25 µs to spare, on paper. At 96 kHz two of the 38 sounds do not fit.
- **The effects of an instrument are not notes, and fading notes does not make
  them cheaper.** In 18 of the 313 presets they cost more than 60 µs, and in two
  drum kits about 190 µs.
- **Two of 28 instrument racks** cost over 300 µs to start one key, because the key
  plays a chord. If the console check finds them late, a rack gets a line of its
  own.
- **An instrument costs a little while silent:** 3 to 10 µs. Eight of them can use
  most of 60 µs.
- **After a heavier sound or knob arrives, the figure is right after three
  periods,** 2 ms. Only about a tenth of a period, 67 µs, is spare for that.
- **The thread's own time also grows when the other cores keep the memory busy,**
  and may include work the system does in an interrupt. The third largest of 16
  covers short ones. Longer ones were not tested.
- **Why the owner's console was late that evening is still not known.** Chords on
  heavy sounds are enough to explain it, but nothing was logged.
- 1,419 presets were read here and 1,981 in SEG-330. The difference was not looked
  into. 97 made no sound in the Mac run: most are Meld sounds that the test struck
  with 24 notes at once. The Meld figures come from the 13 that did sound and
  can be low for the rest.

## Acceptance criteria

- [ ] No setting, message or button about the number of notes remains.
- [ ] The console scenario fails before parts 1 and 2, and passes after.
- [ ] Ten minutes in the app with the heavy sounds over both rigs: no late period.
- [ ] A late period with another cause leaves every held note playing.
- [ ] At 48 kHz, a chord on any of the 38 sounds tested here starts with no click
      and no late period, in the largest effects rig.
- [ ] No note starts more than 10 ms and its turn in the chord late.
- [ ] Ed's Rack on four inputs and three tracks still fits; on four it is refused.
- [ ] The default Electric and Analog sounds keep all their notes over Ed's Rack
      on two inputs and two tracks.
- [ ] With no room set, every existing sound test passes unchanged.
