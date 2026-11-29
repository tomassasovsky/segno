---
issue: SEG-116
status: Product direction agreed; event correlation and copy need implementation
---

# External pedal multi-target feedback

## What We're Building

When one external control changes several targets, show the resulting target
states together instead of naming only the first target or letting separate
notices replace each other. The owner selected the bottom-card composition,
with its shadow removed, for this detailed feedback.

Expression-pedal movement must remain a single live update, not a stream of
queued notifications. The existing presenter already reuses one notice ID,
updates at most every 100 ms, retains only the newest pending value, and lets
the final value remain for 1.5 seconds after movement stops.

## Why This Approach

Three realistic presentations:

1. **Keep one compact top-bar message.** This fits the existing design and
   avoids covering the tracks, but `first target +N` does not identify the
   other changes.
2. **Stack one toast per target.** Every result is named, but one press creates
   a pile that covers the console; rapid value changes would make the pile
   worse unless separately coalesced.
3. **One aggregate bottom card.** A single card lists the changed targets and
   their resulting `ON`/`OFF` states. It preserves the one-notice behavior,
   gives the batch enough room to be read, and is non-modal. This is the
   selected visual direction. Material 3 describes snackbars as short updates
   shown at the bottom of the screen
   ([guidelines](https://m3.material.io/components/snackbar/guidelines)).

The aggregate card should receive only the latest expression value while the
pedal moves; it should update in place at the existing 10 Hz ceiling and never
enqueue one card per sample.

## Key Decisions

- The detailed multi-target preview is a bottom card with no drop shadow.
- Show the card only when one event changes multiple targets; retain the
  existing top-bar treatment for one discrete action or one moving value.
- Use a neutral batch icon in the header and explicit `ON`/`OFF` text per row;
  omit the per-row circle icons and the global success check.
- Show at most three target rows, followed by `+N more` for larger batches.
- If one physical pedal event completes an assigned action and changes
  multiple targets, summarize both outcomes in the same card.
- `OFF` is a successful resulting state, not an error. In the example, Reverb
  and Delay were successfully turned off and Rack was successfully turned on.
- The current feedback model reports only changes that landed; refusals have
  their own existing notice. The card should not imply that an `OFF` result
  failed.

## Implementation Constraints

- The action and target changes must be associated with the same physical
  event; do not merge unrelated feedback based only on timing.
- The current feedback types report an assigned action and changed targets
  separately. Implementation needs to correlate them and choose concise
  header copy without replacing the explicit per-target `ON`/`OFF` rows.
