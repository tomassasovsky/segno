---
issue: SEG-200
date: 2026-12-12
status: agreed
---

# Multi tracks are all one length, and Sync rounds a take down

## What We're Building

The owner reported two faults on the installed console:

- In Multi, later tracks do not all have the master's length.
- In Sync, a take rounds to the wrong length.

Multi should behave as the Looper X manual describes it: "four looper tracks locked to the same length" (`docs/plan/2026-07-22-song-mode-spec.md` §1). Every later take in Multi is one master loop long, as if every track had ×1 selected. A take that ends early is padded to the loop. A take that is still recording when the loop ends finishes by itself and continues into overdub. The Later tracks setting and any per-track length do not apply in Multi.

In Sync and Band, a later take snaps to ½, 1, 2 or 4 primary loops. These are the Looper X's lengths ("half, double, or quadruple"). It rounds **down**, unless the take reached 7/8 of the next allowed length:

| Take, in primary loops | Snaps to |
|---|---|
| under 0.875 | ½ |
| 0.875 to 1.75 | 1 |
| 1.75 to 3.5 | 2 |
| 3.5 and over | 4 |

Today the take goes to whichever length is nearest on a log scale, and ¼ is also allowed.

## Why This Approach

**Where Multi's rule lives.** Three options were considered:

- **The engine decides (chosen).** In Multi, `le_effective_multiple` returns 1. Every caller then agrees on one rule: the auto-finish, the write-head wrap, the overdub pre-arm, the take taper and the capture display.
- **The app decides.** The repository would send ×1 to the engine whenever the mode is Multi. Rejected: the engine would still accept other multiples from sessions and imports, so the rule could be broken by a path that skips the app.
- **Both decide.** Rejected: the same rule kept in two layers.

**How Sync rounds.** Four options were considered:

- **Nearest length on a log scale (today).** Rejected: the owner reported it. A take of 1.5 loops goes to 2, which adds silence the player never played.
- **Plain floor.** Rejected: a take pressed a little early, at 1.97 loops, would become 1 loop and lose almost a whole loop of playing.
- **A fixed time tolerance, for example a beat or 250 ms.** Rejected for now. It matches how late a player actually presses better, but it needs a tempo or a constant, and the owner chose a fraction.
- **Floor, unless the take reached 7/8 of the next length (chosen).** The owner chose it ("Round down unless near next"). It does not depend on the tempo, and it keeps a take pressed slightly early.

**Layers.** The rule change ships first, on its own, as part 1. Part 2 removes the Later tracks setting and the per-track multiples, which Multi now ignores and Sync and Band never read. That removal is a larger change across the engine API, settings, the session schema, the Recording page and the Penpot design. Shipping it separately keeps a working product between the two steps (AGENTS.md: grow in layers).

## Key Decisions

- **Multi = ×1 in the engine.** The owner said: "The behaviour should be the same as if all tracks had 1x selected on track length."
- **Later tracks is ignored in Multi.** The owner chose "Ignored in Multi". Part 2 removes the setting entirely, because the Looper X has none ("Do the same as the Looper X").
- **Sync and Band round down unless the take is near the next length.** The threshold is 7/8 of the next length. The owner chose "Round down unless near next".
- **¼ is dropped.** Allowed lengths are ½, 1, 2 and 4, as on the Looper X. Owner, 2026-12-12: "Drop ¼".
- **#2075 is reverted and not used.** The owner said it "didn't work well" and asked that it not be taken as context.
- **Draft PR #2076 is the starting point for part 1.** It already has the Multi ×1 rule and the 7/8 round-down. It needs the ¼ removal, a plan and a code review before it can merge.

## Open Questions

- **Saved sessions with a Multi track at ×2.** Should they open with that track cut to one loop, open unchanged, or be refused? There is no backward compatibility to keep (AGENTS.md), so the plan chooses one and says so.
- **Sync takes that already used ¼.** A saved Sync session can have a ¼ track. Does it open as ½, or is it refused? The same principle applies.
- **The DAW export renders an armed Sync take of 2 or 4 loops one loop late.** RECORD_START is logged one frame before recording begins. This bug existed before SEG-200, but the new rules make it easier to hit. Should it be fixed inside SEG-200 or in a separate issue?
- **Part 2 needs a Penpot change.** The Recording page loses its Later tracks row and the note under it. That needs a segno-design PR.
