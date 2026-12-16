---
date: 2026-12-16
topic: fx-time-setting
issue: SEG-218
---

# Effects set by time instead of by note

## What We're Building

Five effects take their time only as a note value, so the song's tempo always
sets it: the Looper X delay, the Harmonizer's two voice delays, the low-pass
filter's LFO, the Pumper and the Slicer. With no tempo they run at 120 BPM, and
a tempo change moves them.

Each of these settings gets two buttons, **Note** and **Time**. Note is the
list there is today. Time is a slider that the tempo does not move.

The owner wants it for three things:

- playing live with no loop, where there is no tempo to follow;
- keeping an effect as it is through a tempo change;
- setting an exact time or speed, as on a pedal.

## Why This Approach

Looked at: Boss RC-505mkII, RC-600 and SL-2, Eventide H90, Strymon TimeLine and
Mobius, Line 6 Helix, Fractal FM3 and Ableton Live.

- Nearly all show a delay's time in ms. LFO speeds are mostly in Hz. Slicers
  have no shared convention.
- They keep one setting and change how it is read. None adds a second effect.
- A free LFO runs on its own. Some restart it when the effect switches on.

Approaches considered:

| Approach | Verdict |
| --- | --- |
| A Note / Time choice on each setting | Chosen. One effect, one place to look |
| A separate "free" copy of each effect | Rejected. Five more effects to pick from and to keep in step |
| A tempo of its own for each effect | Rejected. It answers in BPM, and the owner wants ms and Hz |

Screens shown to the owner: two buttons above the setting; a small switch on
the label line; an entry in the list; one button that flips; both choices
beside the setting. The flipping button was turned down because it reads as on
and off.

## Key Decisions

Decided by the owner (2026-12-16):

- **All five effects** get it.
- **Screen:** two full-size buttons, Note and Time, above the setting. Under
  them is the list or a full-width slider.
- **Units:** Hz for the filter's LFO and the Pumper, ms for the delays and the
  Slicer.

Proposed, for the owner to approve with the plan:

- **Note is the default.** Factory presets and saved chains sound as they do
  now, sample for sample.
- **Pressing Time copies the note's length at the current tempo**, so the
  effect's rate does not jump. It copies every time it is pressed. Pressing Note goes
  back to the note chosen before.
- **Ranges:**

  | Setting | Range | Why it stops there |
  | --- | --- | --- |
  | Delay | 1 to 1000 ms | Its line holds one second |
  | Harmonizer voice delay | 0 to 2000 ms | Its line holds two seconds |
  | Slicer step | 10 to 1000 ms | Its line holds one second, and a shorter step is mostly fade |
  | Filter LFO | 0.05 to 20 Hz | |
  | Pumper | 0.1 to 20 Hz | |

- **The Slicer's long steps:** past about 666 ms, patterns that reach back more
  than one step play some slices dry. A quarter note under 90 BPM does that
  today. The range keeps the long steps so Time can copy such a note.
- **In Time, a cycle starts when the effect switches on**, and then runs on its
  own. Nothing else restarts it.
- **The Harmonizer gets a choice for each voice**, since each has its own
  delay.
- **A pedal or MIDI control stays on what it was mapped to.** One mapped to the
  note list moves nothing audible while the effect is on Time. Note / Time and
  the new slider can be mapped like any other control.

## Open Questions

None for the owner beyond approving the proposals above. For the plan to settle:

- how a render starts a free cycle, so that it repeats;
- how a Segno-only control is described without the presets' own keys, which
  saved chains are recognised by.
