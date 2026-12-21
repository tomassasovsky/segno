# Architecture Review: fix/multi-equal-length-sync-round-down (SEG-200 part 1)

Date: 2026-12-12. Head reviewed: `28a4bdcb9`; the working tree is clean apart from the review folder.

Diff base: the local `master` ref is about 290 commits behind `origin/master`, so `git diff master...HEAD` pulls in unrelated history. This review read `git diff origin/master...HEAD`, which holds the revert of #2075, the SEG-200 engine change, its tests, and the docs.

The coordinator noted that `le_session_length_fits` stays next to `le_mode_span_fits` on purpose, as the structural guard. This review does not ask to remove it.

## Layer Separation

- Violations found: 0.
- The Dart changes are comments (`looper_repository.dart`, `session.dart`, `loop_recording_page.dart`), ARB copy, and regenerated FFI bindings. None of them adds an import or a dependency, and none copies a listed skip.
- The C changes stay inside `packages/segno_engine/src/core`.

## The span rule: one place?

`le_mode_span_fits` (`engine_private.h:4203`) is now the only place the rule is written. Multi requires `len == base`. Sync and Band require ½, 1, 2 or 4 times the base. It has these callers:

- the control gate, `le_spans_fit_mode` (`engine_commands.c:4433`);
- the audio switch guard, `le_looper_mode_switch_blocked` (`engine_process.c:860`);
- the undo and redo history gate (`engine_commands.c:3047`);
- length edits through `le_length_fit_check` (`engine_core.h:305`), on both the control side (`engine_commands.c:3743`) and the callback side (`engine_process.c:5959`);
- bounce, and bounce undo and redo (`engine_commands.c:6511`, `:6514`, `:6631`);
- the session commit (`engine_session.c:714`).

The Multi-only `multi_span` and `span_split` logic is gone from both length-edit sites, so the control and audio length checks still share one verdict. `le_multi_auto_span` is fully removed, and every former use now reads `le_effective_multiple`, which returns 1 in Multi.

The recording paths still do not stay inside the rule, though. Two of them produce lengths that the predicate refuses afterwards (findings 1 and 2). The commit also measures against a different base than the gate does (finding 3).

## Findings

### Critical

**1. The Sync capacity clamp can make a ×3 track.** `engine_process.c:2041`
- `le_sync_choose_ratio` clamps `k = 1 << p` to the capacity in loops (`max_loop_frames / base`). With p = 2 and a capacity of three loops, it publishes a ×3 Sync track.
- `le_mode_span_fits` now refuses ×3. The rig then breaks its own mode: the session saves but cannot reopen (`LE_ERR_MODE_MISMATCH` at commit), and a switch back into Sync is refused.
- Fix: clamp to the largest power of two that is at most the capacity in loops (4 → 2 → 1).

**2. Sync and Band takes with quantize inactive still round up to any multiple.** `engine_process.c:2250`
- `le_sync_quantize_active` returns 0 in three cases: the crowned primary was cleared or undone while a sibling kept audio (the crown stays, with length 0), the crowned primary is not ×1, or the primary is a division. The crown can be moved to any track (`LE_CMD_CROWN_PRIMARY`, `engine_process.c:6062`).
- In those cases `finalize_new_track` falls to `le_effective_multiple`. Auto rounds up to any whole multiple, and the Later tracks row offers ×3. A Sync rig can then hold a ×3, ×5 or ×8 track.
- Before this PR such rigs fit Sync (`len % base == 0`). Now the session the user just saved does not reopen.
- Fix: in Sync and Band, snap every non-defining take to {½, 1, 2, 4} of the base. One way is to make `le_effective_multiple` or the finalize branch apply `le_sync_choose_ratio` whenever the mode is Sync or Band. Then add a native test that clears the primary, records a 3-loop take, and checks that commit accepts the saved rig.

### Important

**3. The commit and the gate measure Sync against different bases.** `engine_session.c:714` vs `engine_commands.c:4429`
- The gate (`le_ctl_mode_base`) and the audio switch (`le_mode_base_channel`) measure Sync and Band against the crowned primary's span.
- The commit measures against `base_frames`, the master length (`looper_repository.dart:5976`).
- When the crowned primary is not one master loop (a crown handed to a ×2 track), the two disagree. A rig the gate accepts, with a track 4× the primary, is 8× the master and fails at commit. The reverse case also exists.
- Fix: in the commit, measure against the staged primary's length, or refuse a crown that is not ×1 in Sync and Band so that the primary always equals the master.

**4. Span-imported tracks skip the mode check at commit.** `engine_session.c:708`
- `if (span > 0 && span != base_frames) continue;` skips both the structural check and the new `le_mode_span_fits` check.
- On apply, the track gets `k = len / span` (`engine_process.c:6799-6806`). A Multi session saved after a retime with a track two spans long therefore opens as a ×2 Multi track. That contradicts D7 ("a session with a longer Multi track does not open").
- Fix: for a span track, check `le_mode_span_fits(mode, span, len)` before the `continue`, and add a commit row with `le_engine_import_span`.

**5. The capacity-clamp test no longer reaches the clamp.** `test_engine_core.c:32627`
- `test_sync_round_up_finalize_respects_max_loop_frames` relies on a 44-frame take over a 30-frame base ("~1.47x … nearest-ratio k=2", lines 32630 and 32650) to make the clamp step k down.
- Under the 7/8 rule, 44/30 is below 1.75, so k is already 1 and the clamp never runs. The test passes without covering the code it is named for, and its comments describe the removed log2 rule.
- Fix: capture at least 1.75× the base, and add a case where a capacity of three loops that expects ×2 (finding 1).

### Suggestion

**6. A ¼ track and a ×3 track fail at commit with different codes.** `engine_session.c:708`
- The structural guard stays, as decided. Because it runs first, a saved Sync ¼ track returns `LE_ERR_INVALID`, while ×3 returns `LE_ERR_MODE_MISMATCH`. The commit test pins this (`{SYNC, N/4, LE_ERR_INVALID}`).
- Part 3 shows the mode notice only for `modeMismatch`, so old ¼ Sync sessions would keep the generic notice.
- Fix: in shared-loop modes, run the mode check first (or map a ¼ length to `MODE_MISMATCH`), or have part 3 treat `invalid` at commit the same way.
- The new comment at `engine_session.c:699` says "Free and Song accept any span, so the check below does not cover it". Free and Song return before this loop, so that reason does not apply here. Reword it.

**7. API docs dropped the Multi exception.**
- `segno_engine_api.h:3505-3516` (`le_engine_set_track_multiple`, `le_engine_set_default_multiple`) now says the value "applies to the next recording". In Multi it is stored but not used (`le_effective_multiple` returns 1).
- The `looper_repository.dart:7373` doc says a finished live take is "rounded up to whole base loops". In Multi it is exactly one loop.
- `AudioEngine.commitSession` (`audio_engine.dart:1531`) does not mention the new `modeMismatch` result. Part 3 will branch on that result.
- Fix: restate the Multi case in each doc and name `modeMismatch` in the Dart contract.

**8. The Sync mode card still draws a ¼ track.** `lib/looper/view/loop_settings/loop_mode_page.dart:253`
- The Sync diagram's first row is four 60-wide blocks, a quarter-length track. The engine no longer records that length, and no SEG-200 part removes the drawing.
- Fix: redraw the row as a half division in part 3, and update the Penpot frame with a `c/` note.

Not a finding (part 3 owns it): the Later tracks row (`loop_recording_page.dart:444`) is still offered and enabled in Multi, where the engine ignores it. Its reworded note, "Multiples of the first loop", is false there until part 3 removes the row.

## State Management Assessment

- No cubit or bloc changes. No business logic moved into views.

## Dependency Direction

- No new dependencies. Clean.

## Package Structure

- No new packages.

## Verdict

Fix the two Critical findings before merging. Both let the engine record a rig that its own span rule refuses afterwards, so a session the user just saved fails to reopen. Findings 3 to 5 should be fixed in this PR, because they are where the control side and the commit stop agreeing on the rule.
