# AGENTS.md

Instructions for every agent session in this repo. Claude Code reads this file
through `CLAUDE.md`. The repo is the only source of truth: build and status live
in `docs/PROGRESS.md`, the tracking contract in `docs/TRACKING.md`, and work
items in the Jira project `SEG` (see `docs/TRACKING.md`).

## Session bootstrap (mandatory)

Do this at the start of every session, before brainstorming, planning, or
editing anything substantive.

1. Read `docs/PROGRESS.md`: **Active threads** and **How to build / test**,
   plus the status section for the area you are about to touch.
2. Read `docs/TRACKING.md`.
3. List what is already open, through the Atlassian connector
   (`searchJiraIssuesUsingJql`) and `gh`:
   ```
   JQL: project = SEG AND statusCategory != Done ORDER BY Rank
   gh pr list --state open --limit 200
   ```
   When the request names a specific feature, bug, or area, also search for it:
   ```
   JQL: project = SEG AND text ~ "<keywords>"
   gh pr list --state all --search "<keywords>"
   ```
   Also check `gh issue list --state open` for new public reports to triage
   into Jira (`docs/TRACKING.md`, "Where the work lives").
4. Find or open the issue:
   - An open issue already covers the scope: work under it. Update its
     `stage-*` label, move it to In Progress and comment with your branch. Do
     not open another issue.
   - An open issue covers part of the scope: comment there. Open a new issue
     only for the part it does not cover, and link the two.
   - A Done issue covers it and the work regressed or was never finished:
     reopen it, or open a follow-up that links it.
   - Nothing covers it: open one with exactly one `stage-*` and one gate
     label (definitions in `docs/TRACKING.md`).
   - A trivial one-line fix needs no issue. Go straight to a PR.
5. Check that the thread is free. If an open PR already references the issue
   (`gh pr list --state open --search "SEG-<N>"`),
   continue that PR or ask the user. Do not start a parallel one.

## Sibling repos

The design's history and studies, and the hardware, have their own
repositories:

- [`tomassasovsky/segno-design`](https://github.com/tomassasovsky/segno-design)
  holds the design's history and studies. For UI work, clone it next to the
  main checkout, at `../segno-design` (worktrees find it there too), and run
  its `tool/setup.sh` once. CI's `design` job checks the app against the
  segno-design commit in `.github/segno-design.sha`; a change that needs a
  newer study updates that file. Locally the same checks read whatever your
  clone has checked out, so check out that commit to reproduce CI.
- [`tomassasovsky/segno-hardware`](https://github.com/tomassasovsky/segno-hardware)
  holds the boards, the enclosure and the printed parts. The firmware and the
  pedal link contract stay here under `firmware/`. A change to a board's pin
  map or to the link needs a PR in each repository, linked to each other.

## Design source

The UI design is the Penpot file **segno-ui** in project **Segno** on the
self-hosted Penpot at http://192.168.50.122:9001 (VM 100, home network only,
inside the VM's nightly backup; down for a few minutes from 22:00 ART while
the backup runs). Each page is one design area, and the `c/`
notes on a screen card record the reasoning behind that screen.
`segno-ui.pen` in segno-design is the frozen last pen.dev version, kept for
history: do not edit it, and do not use Pencil or the pencil MCP tools. Code
comments, plans and reviews that cite pen frames (`segno-ui.pen`, "the
pen's", `AREA / name`) mean the same frames in the Penpot file.

- **A UI change updates the design.** Edit the Penpot file, then open a PR in
  segno-design that refreshes the snapshot (`tool/penpot-snapshot`, then
  commit `penpot/`), and link the two PRs to each other. A shipped departure
  from the design is a design change: write it into the Penpot file
  (geometry and a `c/` note) in the same pair of PRs, never only in the app.
- **Agents edit through Penpot's MCP server**, configured in Claude Code as
  `penpot` (user scope). It works only while a browser tab logged in to the
  server has the file open with the MCP plugin connected (the toolbar's MCP
  button). Writes apply only to the active page, so call
  `penpot.openPage(page)` before editing a page. With no such tab, ask the
  owner to open one; do not fall back to another tool.
- **Keep each MCP call small.** The plugin runs inside the editor tab, so a
  call that walks the whole file (`findShapes` or recursive searches across
  every page) blocks the tab until it finishes, and the call times out. A
  call that times out may have half-applied. Look shapes up by id or within
  one page, change one board per call, and export or read back the result
  before the next edit. After a timeout, inspect what landed before retrying.
- **API access** (snapshots, imports) uses the owner's access token in
  `~/development/penpot-server/.penpot-token`. Never print or commit it.

## Parallel work

- One issue is one thread. Each thread gets its own branch in its own git
  worktree. Never run two threads in one checkout, and never run two sessions
  on one thread.
- Name a branch `<type>/<description>`, Conventional Commits:
  `fix/console-restart-spinner-notice-band`,
  `chore/pin-ivi-homescreen-v310`. The type matches the change (`feat`,
  `fix`, `chore`, `docs`, `refactor`, `test`, `build`, `ci`, `perf`).
  Lowercase words, hyphens. No agent name in the branch. `cursor/`,
  `claude/`, and `codex/` are wrong. The issue key stays in the PR title
  `(SEG-N)` and the body, not in the branch name. A stacked part adds
  `-p<K>` (`fix/library-rows-p6a`).
- PRs name the issue: the title ends with `(SEG-N)`. The PR that completes it
  says `Closes SEG-N` in its body; stacked part PRs that leave work behind say
  `Refs SEG-N`. Do not write `Closes SEG-N` when another open PR already
  closes it. Jira does not close the issue on merge: whoever merges moves it
  to Done.
- Keep the **Active threads** table in `docs/PROGRESS.md` current in your
  branch: add a row when a thread starts, update it when its stage changes,
  and remove it in the PR that closes the issue (or when the work is parked).
  The Jira issue remains authoritative where the two disagree.
- Ending a session with work unfinished: push the branch and leave a comment
  on the issue saying what is done, what is next, and anything the next
  session must know.

## Verify loop

Run the full suites once, before pushing. While iterating, run only the tests
for the code you touched (`flutter test <paths>`), and leave the rest to CI,
which runs everything on every push. Do not rerun the full Flutter suite after
each small fix.

Run these before calling a change done:

- Dart/Flutter tests: run `flutter test` through the absolute path in
  `docs/PROGRESS.md` "How to build / test". Bare `flutter test` and
  `dart test` are hook-blocked, and the very_good MCP test tool is broken
  here.
- Native engine tests: `bash packages/segno_engine/src/test/run_native_tests.sh`
- Pedal link contract test, required when anything under `firmware/` or
  `packages/pedal_repository` changes: `bash firmware/test/run_tests.sh`.
  A firmware README example that shows a HELLO uses the sketch's `FW_MAJOR`
  and `FW_MINOR`. The version bump check ignores Markdown, and it only diffs
  `firmware/`. A change to the Arduino core or the LED library pin in
  `.github/workflows/appliance-release.yml` rebuilds both images, so that PR
  raises both boards' versions by hand. `firmware/ring_board/seal.py` is not
  part of `firmware/test/run_tests.sh`.
- `dart analyze` must be clean.
- UI changes: delete `test/screenshots/goldens/` (ignored, so no stale PNG
  survives), render the screenshot suites with
  `flutter test --tags screenshots --update-goldens test/screenshots` (same
  absolute `flutter` path), and compare the new PNGs against the Penpot
  file. CI renders them too and uploads the `screenshots` artifact.
- `bloc lint lib test packages` must be clean. CI runs it as the analyze
  job's `Bloc lint` step, and it enforces rules `dart analyze` does not (a
  cubit method returning anything but void fails here and passes there).
- `dart run tool/check_no_widget_methods.dart` must pass: no method,
  function or getter returns a widget (Engineering principles).
- Formatting is automatic: a PostToolUse hook runs `dart format` on every
  edited `.dart` file that has a `.dart_tool/package_config.json` in its
  directory or an ancestor (it skips unresolved checkouts). Do not
  hand-format or commit format-only churn.
- Push with `git -c credential.helper='!gh auth git-credential' push`. A
  PreToolUse hook denies a bare `git push`, which hangs on the macOS keychain
  credential helper in the agent sandbox.

## Tracking

The Jira board, pipeline stages, gate labels, the merge gate (CI green and no
correctness findings from `/code-review`, run once at the end and at most
twice), and auto-merge rules are defined in `docs/TRACKING.md`. Follow it as
written. If an `agent-merges` item turns out to need a design call, relabel
it `needs-plan-approval`, move it to Needs me and stop.

Stale-issue triage is a separate procedure:
`.claude/skills/stale-hygiene/SKILL.md`. It drafts and never closes on its own.

## Engineering principles

- Do not preserve backward compatibility. Remove obsolete paths instead of
  adding compatibility layers, fallbacks, or migrations.
- Choose the simplest implementation that fully meets the current
  requirements. Avoid speculative abstractions, configuration, and
  indirection.
- Grow the system in layers. Start from the smallest version that works end
  to end, and add each new capability on top of a product that already
  works. Never trade a working product for unfinished complexity.
- Keep components modular and concerns clearly separated.
- Study how established products solve the problem before designing a
  solution. Adopt their proven patterns and conventions rather than
  inventing an approach from scratch.
- Prefer established, well-maintained libraries when they reduce overall
  complexity or improve reliability. Do not reimplement common
  functionality without a clear reason.
- Lean on the dependencies already in the project before writing your own
  implementation or adding packages. Do not assume a library lacks a
  capability without checking its documentation and types.
- Make architectural decisions for the long term. Do not accept a stopgap
  that only works for now and is meant to be replaced later.
- No method, function or getter returns a widget: no `Widget _buildRow()`,
  no `Widget get _header`, no `List<Widget> _items()`. Each piece of UI is a
  `StatelessWidget` or `StatefulWidget` class that takes its data through its
  constructor, so it rebuilds on its own and can be `const`. Map a list of
  items inline in `build`, or make the list its own widget. Builder callbacks
  passed as arguments and the framework's own `build` overrides are fine.
  `tool/check_no_widget_methods.dart` enforces this in CI.
- A cubit is created in `BlocProvider(create:)`, or in `AppRuntime` or
  `_AppState` when it lives for the process (`BlocProvider.value`, and
  `close()` in that state's `dispose`). Split a cubit only when it has two
  reasons to change. Length is not a reason. A rule a view or a pure
  function already owns stays there. A widget test of it is not a reason to
  move it into a cubit. A widget field does not call a cubit
  constructor. `_AppState` already field-initializes `NoticesCubit`; assign a
  new process-lifetime cubit in `initState`. A `State` may cache
  `context.read` in a `late final` so `dispose` can stop work; that field
  does not `close()` the cubit.
- Dependencies flow view → cubit → repository → data client. Flavor mains and
  `lib/app/run_segno.dart` construct data clients. A new file copies the
  rules below, not the debt list. Copying a listed skip into code a diff
  adds is a correctness finding for `/code-review` and blocks the merge. A
  skip the diff does not touch is a follow-up. A cubit or view depends on
  a repository. A repository takes its clients through its constructor: it
  does not construct a client, open a device file, or import another
  repository, the app, or `package:flutter/`. A data client wraps one external
  source: it does not depend on a repository or on another data package, and
  domain models and policies stay in the repository. A cubit does not import
  `package:flutter/` or another cubit. A view calls a repository only inside
  `BlocProvider(create:)`. Do not copy the existing skips
  (`lib/` importing `brightness_client`, `console_facts_client`,
  `touch_calibration_client`, `usb_storage_client`, and `spawn_process`; the
  root `pubspec.yaml` depending on those packages; `App`'s constructor
  defaults constructing repositories and `Unsupported*` clients;
  `midi_client` depending on `controller_repository`;
  `midi_device_repository` depending on `controller_repository` and
  `settings_repository`; `lib/theme/looper_theme.dart` importing
  `looper_repository`; `lib/common/pedal_color_display.dart` importing
  `pedal_repository`; `storage_repository` constructing `NativeStorageIo`, `uart_pedal_link.dart`
  constructing `NativeUartPedalIo`, `native_midi_source.dart` defaulting to a
  `MidiClient`, and `CpuLoadRepository.system` opening `/proc`;
  `brightness_client`, `touch_calibration_client`, and `wifi_client` depending
  on `spawn_process`; `console_facts_client` holding `StorageUsage`,
  `ConsoleFacts`, and `deleteCapturesOlderThan`; `fitTouchMatrix` living in
  `touch_calibration_client`; `midi_client` implementing `ControllerSource`;
  views under `lib/looper/`, `lib/control/`, and `lib/library/` calling
  repositories outside `BlocProvider.create`; `ControlCubit` reading
  `PerformanceRecorderCubit`; `LibraryAudioCubit` importing `LibraryCubit`;
  `NewLoopCubit` importing `session/session.dart`; `SessionPreviewCubit`
  importing `flutter_bloc`). A repository's public model is its own: it does
  not re-export `segno_engine` types. A package that is not UI does not import
  `package:flutter/`, and a barrel does not re-export `material_ui`. A cubit
  file lives in the `cubit/` directory of the feature it belongs to
  (`lib/<feature>/cubit/`, or `lib/<feature>/<name>/cubit/` when that
  folder already exists). The audio repositories re-export
  `segno_engine` types; `segno_engine` and `fx_catalogue` import Flutter;
  `routing_graph` re-exports `material_ui`; views
  under `lib/appliance/`, `lib/settings/`, and `lib/update/` call repositories
  outside `BlocProvider.create`. `daw_export` and `operation_guards` are the
  clean support packages. `lib/audio_setup/`, `lib/storage/`, and `lib/pedal/`
  are clean features. `readBootId` opens `/proc/sys/kernel/random/boot_id`
  unless the performance repository is given another reader.
  `FakeWifiClient.changePassword` throws for a network that was never saved;
  `SystemWifiClient` sends that change to the helper. A fake matches the
  system client. A settings checkpoint test that expects a throw for a stored
  string or bool is seeing the test store's cast.
  `lib/theme/` and `lib/common/` do not import a
  repository or a feature cubit.
