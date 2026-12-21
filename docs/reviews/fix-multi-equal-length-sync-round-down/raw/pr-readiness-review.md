# PR Readiness Review: PR #2076 (SEG-200 part 1)

Branch `fix/multi-equal-length-sync-round-down`, base `origin/master` (fdcf6f332). Local `master` is stale at 784c42dac, so it was not used as the base. Draft PR, title "fix(loop): Multi tracks are one loop long, Sync rounds down (SEG-200)".

## PR Readiness Review

### Formatting
- Status: Clean
- `dart format --output=none --set-exit-if-changed` on the 9 changed Dart files: 0 changed.

### Static Analysis
- Not rerun (the user reports `dart analyze` clean).
- Note: `packages/segno_engine/analysis_options.yaml` excludes `lib/src/generated/**`, so the 126-column generated doc line is not a lint failure.

### Debug Artifacts
- Artifacts found: 0
- No `DBG` strings anywhere in `packages/segno_engine/src/`.
- Informational: 9 added `printf("test_...\n")` lines in `packages/segno_engine/src/test/` (e.g. `test_engine_core.c:4945`). These are test-name banners. The same pattern is used about 830 times on master in `test_engine_core.c`, so they follow convention and are not debug leftovers.
- No added TODO/FIXME/HACK, merge markers, `@Skip`, or `skip` annotations. No secrets.

### FFI Bindings
- Regenerated `dart run tool/ffigen.dart` in a scratch copy of `packages/segno_engine`. The output is byte-identical to `packages/segno_engine/lib/src/generated/segno_engine_bindings.dart` on the branch. The bindings match `segno_engine_api.h`.

### PROGRESS.md
- Active threads row for SEG-200 exists (line 41): thread, stage `build`, gate `needs-merge`, branch `fix/multi-equal-length-sync-round-down`. Branch name matches.
- Section "December 2026 Multi tracks are one loop long; Sync rounds down" exists (lines 74-93). Its rules match commit `28eb7e705` and the engine header.
- Jira SEG-200 (checked read-only): labels `needs-merge`, `stage-build`, status In Progress. The row's gate matches Jira.

### Commit Hygiene
- Commits reviewed: 10 (`origin/master..HEAD`), no merge commits.
- Attribution: no `Co-Authored-By`, `Generated with`, or Claude/Anthropic lines in any commit message.
- Issues found: 4 (see findings below).
- Generated files, sensitive files, and binaries: none added beyond the regenerated bindings, which the repo already tracks.

### PR Body and Labels (PR #2076)
- The body has no `Refs SEG-200` or `Closes SEG-200` line. It says "There is no SEG issue yet, because the Jira connector was not available". That is false: SEG-200 exists and is In Progress.
- The body says Sync/Band snap to "¼, ½, 1, 2 or 4". Commit `28eb7e705` and PROGRESS say the ¼ division is gone.
- The follow-ups say "The Multi mode gate still accepts sessions saved with whole multiples, so old ×2 sessions still open." Commit `28eb7e705` and PROGRESS say the session commit and gate now refuse them, and such sessions no longer open.
- Labels: none. AGENTS.md / TRACKING.md require `ci:*` and `review:pending` on the PR.

### Auto-Fixable
1. Edit the PR body: replace the "Tracking" section with `Refs SEG-200` (part 1 of 5, plan `docs/plan/2026-12-12-fix-seg200-multi-length-sync-rounding-plan.md`), remove the ¼ from the Sync rule, and correct the mode-gate follow-up to match the commit.
2. Add labels `ci:red` or `ci:green` (from `gh pr checks`) and `review:pending` to PR #2076.
3. Reword commit `acdf3b463` (it says 1/4) at squash time, or let the squash commit message carry the corrected text.
4. Wrap `segno_engine_api.h:4721` (and regenerate the bindings doc line) to 80 columns.
5. Rename or update `looper_repository/test/models/track_test.dart:117` (see finding 4).

### Verdict
Needs work. The code, formatting, bindings, and PROGRESS are clean. The PR body and labels are stale and must be fixed before this leaves draft.

## Findings

### Important
- **pr-body-missing-refs**: PR body has no `Refs SEG-200`, and it wrongly says no SEG issue exists. Location: PR #2076 body, "Tracking" section. Fix: write `Refs SEG-200 (part 1 of 5)` and drop the "no SEG issue" sentence.
- **pr-body-stale-sync-rule**: body lists ¼ as a Sync/Band length; the ¼ division is removed. Location: PR #2076 body, "What changes" bullet 2. Fix: say ½, 1, 2, 4.
- **pr-body-stale-mode-gate**: body says old ×2 sessions still open; the commit makes them refuse. Location: PR #2076 body, "Follow-ups" last bullet. Fix: state that such sessions no longer open (no migration).
- **pr-missing-review-labels**: PR has no labels; TRACKING requires `ci:*` and `review:pending`. Location: PR #2076 labels. Fix: add `ci:green` or `ci:red` and `review:pending`.

### Suggestion
- **stale-commit-message**: commit `acdf3b463` subject body says Sync snaps to "1/4, 1/2, 1, 2 or 4", contradicting the final rule in `28eb7e705`. Location: commit acdf3b463. Fix: correct at squash or reword.
- **header-line-length**: doc line is 128 columns; the bindings copy is 126. Location: `packages/segno_engine/src/core/segno_engine_api.h:4721`. Fix: wrap, then regenerate bindings.
- **stale-quarter-test**: `packages/looper_repository/test/models/track_test.dart:117` still names "a quarter division in sync/band"; the division no longer exists. Not in this diff, so a follow-up. Fix: rename or remove in a later part.
- **jira-stage-not-in-review**: SEG-200 is `stage-build` while a draft PR is open; TRACKING says `stage-in-review` once the PR names SEG-200. The PROGRESS row says "in build" for part 1, so this may be intentional. Location: Jira SEG-200 labels. Fix: confirm and set the stage.
- **commit-scope-mixed**: commit `795cf8f8d` is `test(engine)` but also rewords a PROGRESS.md line; `dfe721eec` (revert) has no reason in its body. Location: commits 795cf8f8d, dfe721eec. Fix: mention in the squash message or leave as is.
