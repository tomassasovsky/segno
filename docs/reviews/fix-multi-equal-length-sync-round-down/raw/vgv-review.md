# VGV Code Review: fix/multi-equal-length-sync-round-down (SEG-200 part 1)

Reviewed: `git diff origin/master...HEAD` at 28a4bdcb9, with a clean working tree apart from this report. Local `master` is stale at 784c42dac. `origin/master` is fdcf6f332, the #2075 merge that this branch reverts. The code is in `packages/segno_engine/src/core`, the native tests, and six Dart tests. This pass includes the newest commits: ab903774c (plan wording) and 28a4bdcb9 (test rows, refused v1/v2 fixtures, Linux rt rig in Sync, stale divisor-4 comments).

## Summary

The engine change is small and coherent. `le_mode_span_fits` is now the single span rule: Multi needs `len == base`, and Sync and Band need ½, 1, 2 or 4 times the base. In Multi, `le_effective_multiple` returns 1, which removes the special case `le_multi_auto_span` and the `multi_span` parameter of `le_length_fit_check`. `le_sync_ratio_pow` is now a plain integer loop over the 7/8 threshold. The session commit refuses rigs that break the mode. Overall the diff simplifies the engine. Commit 28a4bdcb9 covers most of the test gaps from the first pass. The snap table now has 0.87 and 6× rows and runs in Sync and Band. The gate table has 4× and Band. The commit table has 4×, 8× and Band, and checks that a refused commit leaves the rig untouched. Most of the stale quarter comments are fixed.

One correctness problem still blocks the merge. In Sync and Band, a later take falls back to the ordinary multiple rule when the crowned primary is empty or holds anything other than one plain loop. That fallback still records whole multiples outside {½, 1, 2, 4}. The capacity clamp in `le_sync_choose_ratio` can also turn a ×4 into a ×3. Either way the engine builds a Sync rig that its own new commit check refuses, so a session saved today fails to open. The remaining items are doc and comment drift, plus the Dart pre-validation, which still admits the quarter.

## Critical: must fix before merge

- **packages/segno_engine/src/core/engine_private.h:4020 (le_effective_multiple), engine_process.c:2245 (finalize_new_track), engine_process.c:2036 (le_sync_choose_ratio)**: Sync and Band can still produce ×3 tracks (and ×5 or more), and the new rule refuses them at session commit and at the mode gate.
  - Why: `le_sync_quantize_active` returns 0 in three cases:
    - The crowned primary is empty. `le_primary_reconcile` keeps the crown on the empty track after the primary is cleared while siblings hold audio.
    - The primary holds a division.
    - The primary holds a multiple other than 1, for example after a crown handoff.

    In each case later takes use `le_effective_multiple`. That returns the Auto round-up `ceil(record_pos/base)`, or a stored ×3 default or per-track multiple (`kDefaultMultiples` still offers ×3). Separately, `le_sync_choose_ratio` clamps k to `max_loop_frames / base`, which gives k = 3 when the base lies between cap/4 and cap/3. Every one of these paths leaves a track at 3×base. `le_engine_commit_session` now returns `LE_ERR_MODE_MISMATCH` for that track, so the user's newly saved session fails to open. Decision D3 accepts the loss of old sessions, not of sessions this engine writes after the change.
  - Fix: Make every later-take path in Sync and Band land in {½, 1, 2, 4}:
    - In Sync and Band, have `le_effective_multiple` snap K and the Auto round-up to 1, 2 or 4.
    - Clamp the capacity case to the largest power of two that is at most the capacity in loops.

    Add native tests:
    - Clear the primary, record a three-loop take in Sync, then save and commit.
    - Use a base above cap/4.

## Important: should fix

- **packages/session_repository/lib/src/session_repository.dart:2210-2235**: The pre-validation at session open still accepts `live * 4 == base`, and its comment and message still say "half or a quarter".
  - Why: The engine now returns `LE_ERR_INVALID` for a quarter-length track. A ¼ session passes the typed `SessionCorruptLayers` guard and then fails later as a raw engine error. Part 1 is meant to drop the quarter across the stack.
  - Fix: Drop the `live * 4 != base` clause and the "quarter" wording, then update the test that covers this guard.

- **packages/segno_engine/src/core/engine_private.h:1913-1915**: The `a_sync_divisor` field comment still reads "2 or 4 = this track's OWN buffer holds exactly 1/2 or 1/4 of the primary's length".
  - Why: 28a4bdcb9 rewrote the other divisor-4 comments but missed this one, the field's own definition. 4 is no longer a value the field can hold.
  - Fix: Change the comment to say 2 is the half division and the only nonzero value.

- **packages/segno_engine/src/core/engine_session.c:706-707**: A staged track whose import span differs from the base skips both the length check and the new mode check.
  - Why: The commit handler then parks a spanned track at `k = len / span` laps (engine_process.c:6803-6808). A spanned take of two or three spans therefore still loads in Multi as a multi-loop track. That breaks the one-loop-length rule this part enforces everywhere else.
  - Fix: For a spanned track, check `le_mode_span_fits(mode, span, len)` instead of skipping it, and add a commit test case.

- **packages/looper_repository/lib/src/looper_repository.dart:7373**: The `finalizeTake` doc was reverted to "rounded up to whole base loops", which it now says for every mode.
  - Why: In Multi, a finalized later take is now exactly one loop. In Sync with a primary, a take rounds down unless it reached 7/8 of the next length. The doc is wrong for both modes this PR changes.
  - Fix: Give the outcome per mode: one loop in Multi, the 7/8 rule in Sync and Band, and the Auto round-up elsewhere.

- **packages/segno_engine/src/core/segno_engine_api.h:3506-3516**: The public docs for `le_engine_set_track_multiple` and `le_engine_set_default_multiple` say the value "Applies to the next recording".
  - Why: Neither value applies in Multi, as the private header at engine_private.h:268-272 says. Sync and Band with an established primary ignore both values too. The FFI bindings copy this text, so the Dart side inherits the wrong contract.
  - Fix: Add that the value is stored but not applied in Multi or in Sync/Band with a primary, then regenerate the bindings.

- **packages/looper_repository/test/length_native_test.dart:14 and :84**: The file doc says the rig is "Multi, so neither re-clocks the rig", but `setUp` now switches it to Sync. The in-test comment "A half base is not a Multi span next to track 0" explains a refusal that happens in Sync.
  - Why: In Sync, channel 0 is the crowned primary with a dependent, so the primary rule (engine_core.h:302) refuses `firstHalf`. No Multi span rule is involved. The comments name the wrong reason, which will mislead whoever next changes either rule.
  - Fix: Make the file doc say Sync. Make the comment say that a Sync primary with dependents refuses a length edit.

## Suggestions

- **packages/segno_engine/src/core/engine_session.c:699-700**: The new sentence "This holds in every mode; Free and Song accept any span, so the check below does not cover it" describes a loop that never runs in Free or Song, because those modes return earlier. The line is also over 80 columns.
  - Suggestion: Delete the sentence, or say that the length check applies to Multi, Sync and Band. Reflow the line.

- **lib/l10n/arb/app_en.arb:4105, app_es.arb:1978**: The Later tracks note says "Auto rounds up to whole loops". The Defaults scope still shows it in Multi, where every later take is one loop and the row has no effect.
  - Suggestion: Part 3 removes the row, so this is accepted for now. Until then, hide the note in Multi or reword it so it makes no claim about Multi.

- **packages/segno_engine/src/test/test_engine_core.c (test_sync_take_snaps_to_the_looper_x_lengths)**: The input is a constant 2.0. The test checks the length a rounded-down take keeps, but not which audio survives in a 1.5-loop take.
  - Suggestion: Feed positional input in one round-down row so the test pins which loop is kept.

- **test/session/session_conversion_test.dart**: The v1 and v2 fixtures now pin that those old sessions fail to open with `modeMismatch`. This is correct under D3.
  - Suggestion: Point part 3's refusal notice at these two tests, so the notice is checked against real fixtures.

## Simplicity Assessment

- Lines that could be removed: about 10, all stale comments or the dead quarter clause in the Dart guard.
- Unnecessary abstractions: none added. The diff removes `le_multi_auto_span` and the `multi_span` parameter.
- YAGNI violations: none. `default_multiple` and `target_multiple` stay stored but unused in Multi, which is accepted until parts 3 to 5.
- Complexity verdict: minor tweaks needed.

## Testing Assessment

- New code with tests: yes. The 7/8 threshold, the mode gate, commit refusal, the Multi length-edit refusal and the bounce refusal each have native tests, and these now cover Band and the boundary rows.
- Test quality: meaningful. Two cases are missing: the Sync fallback that produces ×3, which is the Critical item, and a check of which audio a round-down keeps.
- State management test coverage: part 1 changes no cubit or bloc.
- UI component test coverage: not applicable. Only a doc comment and ARB text changed.
- Native suite: `run_native_tests.sh` passed locally (ALL PASSED, exit 0). The run started before 28a4bdcb9 landed, while those edits were being made in the working tree, so it may have built a mix of states. The suite should be rerun on 28a4bdcb9.
