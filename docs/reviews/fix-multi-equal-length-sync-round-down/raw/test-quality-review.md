## Test Quality Review (SEG-200 part 1, C engine)

Scope: `git diff 8ed0f087b HEAD` over `packages/segno_engine/src/test` (the SEG-200 changes; `master...HEAD` carries 1286 unrelated files). I did not run the suite (it is reported as passing).

### Plan success criteria vs new tests
- Multi take auto-finishes after one loop whatever the stored multiples: `test_multi_take_is_one_loop` (default 2, track 3 stored, take ends at LOOP_N, length and master stay LOOP_N). Pinned.
- Sync snapping 0.2, 0.6, 0.875, 1.5, 1.74, 1.75, 3.49, 3.5: `test_sync_take_snaps_to_the_looper_x_lengths` uses 32, 96, 140, 240, 278, 280, 558, 560 over base 160. All eight plan values are present. Exact-at-threshold rows (140, 280, 560) and just-below rows (278, 558) exist for 2x and 4x; the 1x threshold has no just-below row (139). No take beyond 4x (clamp). Sync only, no Band.
- Gate refuses Multi x2 and Sync 1/4, x3, x8: `test_looper_mode_gate_follows_the_looper_x_lengths` rows 1/4, 1/2, 1, 2, 3, 8. No x4 row (a fitting length the rule newly pins), no Band.
- Commit refuses: `test_session_commit_refuses_lengths_the_mode_breaks` rows Multi N/2N, Sync 2N/3N/N/2/N/4. No x8, no x4, no Band, no check that a refused commit leaves the rig untouched (test_engine_length.h does that for its own rows).
- D7: `test_length_multi_refuses_other_lengths` is strong (three edits refused, history unchanged, image unchanged, alone case re-clocks). `test_bounce_multi_refuses_a_longer_take` pins the 2x refusal and the empty destination; no positive one-loop Multi bounce.

### Moved or deleted tests that lost behaviour
- Deleted the render test of a fresh second track several loops long (#255): k>1 take with start_iter % k != 0 and the render epoch anchoring. The case is reachable in Sync and nothing else in test_engine_render.h/anchor covers it.
- `test_reverse_sync_divisions`: the stopped-then-toggled division case (toggle on a stopped division, launched next block, re-enters at index 0) became a toggle of the primary. The division path is no longer exercised.
- `test_follow_division_and_mode_switch`: dropped `master_length_frames == TF_LEN/2 && tempo_bpm == 120` after the switch; the "returns to recorded tempo" claim is no longer asserted (head_rate checks stay).
- `test_looper_mode_gate_multiples_and_divisions`: dropped the real Multi switch with equal spans and `master_length_frames == shortest take`. Only the gate answer is checked now.
- `test_structural_record_fence_keeps_cancellation`: `outstanding_count == 0` became `image_aware && trigger == 2 ? 1 : 0`. The comment says the next capture start reclaims it, but nothing asserts the reclaim.
- `test_record_second_press_in_start_block_waits_for_publication`: `empty_command == commands_posted` became `> before`; it no longer proves the ticket is the press's own command.
- `test_loop_multiple_rounds_up_partial` -> `test_sync_take_rounds_down_unless_near_the_next`: the tail is checked by export, not by playback of segment 1.
- `test_mode_switch_rechecks_spans_after_queued_crown` / `test_mode_presets_recheck_before_stopping`: 500/1500 (a third) became 500/2000 (a quarter). Non-power-of-two ratios (1/3, 3/4) are no longer refused by any test.

### Minor
- `test_take_taper_follows_a_wrapped_fixed_multiple_take` keeps its "fixed_multiple" name though no fixed multiple remains. The `e3` fixture comment "fixed multiple" at test_engine_core.c ~16171 is now false (Multi ignores it).
- No test shows that stored `default_multiple` / per-track multiples are ignored by Sync (only Multi is forced to 1 in `le_effective_multiple`).
- Anti-patterns: none (no tautologies, no empty tests).
