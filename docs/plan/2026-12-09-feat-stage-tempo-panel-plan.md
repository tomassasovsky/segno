---
title: "Tempo, count-in and click from the stage footer"
type: feat
date: 2026-12-09
issue: SEG-194
---

# Tempo, count-in and click from the stage footer

Tracking: SEG-194, `needs-merge`. The design is the owner's clickable
prototype, flow "Tempo before the first take" in
`docs/brainstorm/ux-flow-audit-designs/owner-three-flows.html`. It gives the
layout and the wording; the app's own widgets, theme and notices draw it.

## What changes

1. **The panel.** Tapping the tempo in the stage footer opens a panel above
   the footer, 820 wide, its left edge on the stage's side inset and its
   bottom edge 22 above the footer. A scrim dims the stage behind it; a tap
   on the scrim, Done, or Escape closes it. It is not a route: the tempo
   block holds an `OverlayPortal`, so the panel goes away with the footer
   when a foot mode replaces the stage.
2. **Its rows**, top to bottom as in the prototype:
   - Tempo: minus, the figure, plus, `BPM · 4/4`, and Tap tempo.
   - Count-in: Off, 1 bar, 2 bars, 4 bars (`kCountInBarOptions`,
     `countInLabels`).
   - Hear click: the Tempo tab's four choices in the Tempo tab's order.
   - All loop settings (closes the panel and opens Loop settings on Tempo &
     click) and Done.
3. **The same writes.** The panel calls `TempoCubit.setTempo`, `tapTempo`,
   `setCountInBars` and `setClickMode`, the calls the Tempo tab makes. No new
   cubit. The rows are disabled by the same snapshots
   (`recordStartSnapshot.canEdit`, `clickModeSnapshot.canEdit`) and show the
   same reasons. With Start recording on Sound, the Count-in row carries
   `loopTempoCountInSoundNote`.
4. **The footer.** The tempo block reads
   `84.0 BPM  4/4 · Count-in 1 bar · Click: Recording`. Its slot takes two
   of the strip's five shares and the clock, the output level and the mode
   pill one each, which keeps the clock on the stage's centre line. The
   count-in and click are at 20 px, so the longest pair in Spanish fits at
   1920 px; in a narrower window what does not fit is shortened with an
   ellipsis inside the slot.
5. **The count-in while it runs.** The top bar's centre shows `Count-in 4` in
   place of the session name for the count-in's beats, and over a standing
   must-act message; a passing message takes the line for its time. The
   footer no longer swaps the signature for the count, since it now names
   the count-in setting.

## Files

- `lib/looper/view/stage_tempo_panel.dart` (new): the panel and its rows.
- `lib/looper/view/stage_footer.dart`: the tempo block opens the panel and
  shows the count-in and click; the slot widths.
- `lib/looper/view/stage_top_bar.dart`: the running count-in in the centre.
- `lib/looper/model/tempo_lock.dart` (new): the tempo lock as a pure function
  of `LooperState`, used by the panel and by `ReadoutCommands`, which holds
  the same rule privately today.
- `lib/l10n/arb/app_en.arb`, `app_es.arb`: the footer's two phrases, the
  panel's title for assistive technology, All loop settings, the step
  buttons' names.
- Tests: `test/looper/view/stage_tempo_panel_test.dart` (new),
  `test/looper/view/tracks_view_test.dart` (the footer group),
  `test/screenshots/tracks_screenshots_test.dart` (panel open, panel with a
  locked tempo, the longer footer in Spanish, the count-in in the top bar).
- Penpot, page Stage: the footer, the panel and the count-in state, each
  with a `c/` note; a segno-design snapshot PR.

## Decisions

The owner answered these on 2026-12-09.

1. **Tempo changes while loops play.** Minus, plus and Tap act at once while
   recorded loops follow the tempo, as on the readout. The panel shows the
   readout's sentence for this, that the change alters the timing of the
   recorded loops, in amber under the tempo.
2. **Step size.** 1 BPM a press. Holding repeats (after 400 ms, then every
   100 ms, the readout's timing) and stops at 30 and 300. Tenths and an
   exact tempo stay in All loop settings. This does not depend on SEG-146.
3. **Tempo lock.** The rule is built here as one pure function of the looper
   state, shared with the readout's commands. While the lock holds (no bar
   grid, no follower, a take armed or recording, MIDI clock) minus, plus and
   Tap are dimmed, a touch on them writes nothing, and the readout's line
   says why. SEG-144 reuses the function for the Tempo page.
4. **Click names.** The Tempo tab's names and order: Off, First recording,
   Recording, Play & record. PR #2057 removes the other set.

The issue's other questions, as built: the Sound note is shown in the panel;
the footer's width is covered by the wider slot and a Spanish screenshot; the
count-in takes the session name's place for its beats, which holds when the
name becomes a button (SEG-193).

## Done when

The issue's list: the footer opens the panel and no route is pushed; each
control writes the setting the Tempo tab writes; a locked tempo is dimmed
and a touch on it writes nothing; the stage screenshots with the panel open
and with the longer footer match Penpot.
