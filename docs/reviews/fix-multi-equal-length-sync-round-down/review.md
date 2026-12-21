# Review: fix/multi-equal-length-sync-round-down (SEG-200 part 1)

2026-12-12. Five roles: VGV, architecture, test quality, simplicity and PR readiness. The raw reports are in `raw/`. The fixes are in commits 28a4bdcb9 and 4bfe5b8d0.

## Critical

- **FINDING-01** `architecture/recording-stays-inside-span-rule` (also VGV), `engine_process.c` le_sync_choose_ratio. The capacity clamp could turn ×4 into ×3. **Fixed:** the clamp now drops to the largest of 4, 2 and 1 that fits. Covered by `test_sync_capacity_clamp_stays_on_sync_lengths`.
- **FINDING-02** `architecture/recording-stays-inside-span-rule` (also VGV), `engine_process.c` finalize_new_track. With quantize off, a Sync or Band take could round up to ×3. **Fixed:** Auto follows the 7/8 rule to 1, 2 or 4 loops, and a forced multiple drops to an allowed one. Covered by `test_sync_take_without_a_primary_keeps_sync_lengths`.

## Important

- **FINDING-03** `architecture/span-rule-covers-every-path` (also VGV), `engine_session.c`. Span-imported takes skipped the mode check. **Fixed:** they are now checked against their span, with a commit test row.
- **FINDING-04** `architecture/control-and-commit-share-base`, `engine_session.c`. The commit measures against the master, while the gate measures against a crowned non-×1 primary. **Not fixed.** It needs a crown on a ×2 track. Left as a follow-up in the PR.
- **FINDING-05** `architecture/test-exercises-named-path`, the clamp test. It no longer reached the clamp. **Fixed:** the capture is now 1.77 loops.
- **FINDING-06** `vgv/repository-engine-rule-drift`, `session_repository.dart`. The repository still accepted a ¼ length. **Fixed**, and its test updated.
- **FINDING-07 to FINDING-10** `vgv/stale-comment` and `vgv/doc-accuracy`: the divisor field, the multiple setters' API docs, the `finalizeTake` doc and the length test comments. **Fixed.** The bindings were regenerated.
- **FINDING-11** `tests/deleted-test-lost-behavior`. The export render test was removed. **Part 2 (#2078) restores it.**
- **FINDING-12** `tests/moved-test-changed-code-path`, reverse. **Fixed:** a stopped half division is now reversed from index 0.
- **FINDING-13** `tests/weakened-assertion`, tempo. **Not taken:** a switch to Free keeps the follow tempo, so asserting 120 would be wrong. The comment now says what Free does.
- **FINDING-14** `tests/weakened-assertion`, the outstanding shadow slot. **Fixed:** the next arm reclaims it.
- **FINDING-15 to FINDING-17** `tests/boundary-coverage-gap`. **Fixed:** the tables now have rows for 0.87, 4×, 6× and 8×, a Band pass, and a check that a refused commit leaves the rig untouched.
- **FINDING-18 to FINDING-21** `pr-readiness/*`: the PR body and labels. **Fixed.**
- **FINDING-22** `simplicity/single-span-rule`. **Rejected:** `le_session_length_fits` is the structural guard. Free and Song accept any span, and the commit loop only runs in the shared-loop modes.

## Suggestions

- **Taken:** stale divisor-4 comments, the `feed_const` reuse, row structs in the new tables, and the Free/Song sentence in the commit comment.
- **Moved to part 3:**
  - the Sync card still draws a ¼ track;
  - the Later tracks note;
  - a ¼ commit fails with INVALID rather than MODE_MISMATCH;
  - reuse the v1 and v2 fixtures for the notice tests.
- **Left:**
  - positional input in one round-down row;
  - a positive one-loop bounce in Multi;
  - renaming the fixed-multiple taper test;
  - the loosened ticket assertion and the ⅓ row;
  - squash-message hygiene.

## /code-review, round 1 (high), at 594edc0fe

- **CR-1** A Sync take with no primary, pressed mid-loop, rounded down by its phase-locked head and dropped what was played past the loop top. **Fixed** in a1b3c943a: Auto rounds up to 1, 2 or 4 loops. Covered by `test_sync_take_without_a_primary_keeps_a_late_press`.
- **CR-2** A forced ×3 in Sync with no primary recorded three loops and kept two. **Fixed** in a1b3c943a: `le_effective_multiple` drops a fixed multiple to 4, 2 or 1 in Sync and Band.
- **CR-3** The commit measures against the master while the gate measures against the crown. **No change:** a switch into Sync or Band sets the master to the crowned track, and every Sync take is measured against the master, so the two cannot disagree on a saved rig.
- **CR-4** The Later tracks note still says Auto rounds up. **Skipped:** part 3 removes the row and its note, with Penpot.
- **CR-5** Stale docs about the no-primary fallback. **Fixed**, and the bindings regenerated.

## /code-review, round 2 (high, final), at 67103e0d5

CI was green at this commit, the Linux prefaulter test included.

- **R2-1 (important)** With a primary, a Sync take started mid-loop rounds down by its head position and loses what lies past the kept length. A take in Sync with a primary waits for the primary's loop top, except a sound start, which begins at the first sounding frame. **Fixed:** the owner chose to wrap. The length now follows the played duration, and the fold moves what the head wrote past it to the loop's start, in bounded runs per block while the track holds `a_layer_in_flight`. Covered by `test_sync_late_take_folds_into_one_loop`, `test_sync_late_take_folds_into_a_half` and `test_sync_long_fold_stays_ahead_of_playback`.
- **R2-2 (important)** Without a primary, an Auto take in Sync or Band kept recording past 4 loops, and finalize kept only the first 4. **Fixed:** an Auto take in Sync or Band ends at four loops, into overdub, as a fixed ×4 does. Covered by `test_sync_auto_take_ends_at_four_loops`, with and without a primary.
- **R2-3 (nit)** The record-start comment said Sync and Band round up. **Fixed.**
- **R2-4 (nit)** The Later tracks note is wrong for Multi and Sync. Same as CR-4: part 3.
- **R2-5 (nit)** A ¼ Sync session reports as corrupt layers. Part 3 maps it to the mode notice.
- **R2-6 (nit)** The note's text changed without a Penpot edit. Part 3 removes the row with its design PR.
