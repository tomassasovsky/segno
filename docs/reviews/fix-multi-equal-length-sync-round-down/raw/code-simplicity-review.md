# Simplification Analysis (SEG-200 part 1, commit 28eb7e705)

## Core Purpose
Multi holds one loop length; Sync/Band fit 1/2, 1, 2, 4 with a 7/8 round-down; the quarter is gone; the session commit checks the mode span rule.

## Unnecessary Complexity Found
1. Duplicated span logic. le_session_length_fits (engine_core.h:240) is now a strict superset of nothing: for every mode that reaches the commit loop (Multi/Sync/Band; Free/Song return earlier at engine_session.c:690), le_mode_span_fits (engine_private.h:4203) already implies it (Multi len==base; Sync 1/2,1,2,4). The commit (engine_session.c:707-716) runs both, with two error codes (INVALID then MODE_MISMATCH) for one rule. The audio-thread recheck (engine_process.c:6813) uses the old helper only, so a raw post of a Multi 2x track still publishes there.
   Fix: delete le_session_length_fits; call le_mode_span_fits(mode, base, len) at both sites. Update test_session_commit_refuses_lengths_the_mode_breaks (the N/4 row then expects MODE_MISMATCH). Saves about 8 lines and one rule.
2. Stale divisor-4 / quarter text left behind:
   - engine_process.c:1999 "2 or 4 = a division"
   - engine_process.c:8979-8980 "stepping down (4 -> 2)" in sync_division_positions_frame doc
   - engine_private.h:1915 "exactly 1/2 or 1/4 of the primary's length"
   - engine_session.c:~685 commit comment "exactly base/2 or base/4"
   - engine_process.c:6819 "A saved base/2 or base/4 track"
   - engine_process.c:2023-2030 BUG 2 paragraph still motivates with base=17, n=4 and "step the requested divisor down"; one line now suffices (half of an odd length does not tile).
   - le_sync_choose_ratio tail comment is rewrapped awkwardly (engine_process.c:2047-2057), and the BUG 2 paragraph line at ~2026 exceeds the wrap.
3. Loops that now run once or twice:
   - le_sync_choose_ratio: the former `for n` loop is correctly an `if`. OK.
   - le_sync_ratio_pow: the p loop runs 3 iterations; could be three explicit compares but the loop is clear. Leave.
4. Divisor stays a general integer (a_sync_divisor, le_length_fit.divisor = base/len, `a_sync_divisor < 2` tests, `n` loops in 4771/9016) though only 0 or 2 occur. Parts 3-5 may change this; do not remove now, but do not add more generality.
5. Test helpers: three new hand-rolled 64-frame chunk loops duplicate existing helpers.
   - test_engine_core.c:31065 (gate test, left -= 64), 32432 (base_len loop in the helper at the former line 382 edit), 32709 (snap test).
   - feed_const(e, v, n, NULL, NULL) (test_engine_core.c:3462) and tg_feed(e, v, n) (:5522) already do exactly this. Use one, or promote tg_feed to the shared helper and delete the loops. Saves about 12 lines and the `out[64]` locals.
6. Parallel arrays in new tests (len/want/mode in the commit test, played/want_k/want_div in the snap test, len/multi_open/sync_open in the gate test) could be a small row struct; stylistic, optional. The snap test's `if (want_div == 0)` branch could instead assert length == (div ? base/div : k*base).

## Code to Remove
- engine_core.h:236-243 le_session_length_fits and its two call sites' extra check. About 10 LOC.
- Estimated LOC reduction: about 10 production, about 12 test, plus about 8 comment lines trimmed.

## YAGNI Violations
- None new. General divisor field kept for parts 3-5 per the plan.

## Final Assessment
Total potential LOC reduction: small (about 1% of the diff).
Complexity score: Low
Recommended action: Minor tweaks only. Fix the stale comments and the duplicated span helper.
