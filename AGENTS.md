# AGENTS.md

Instructions for every agent session in this repo. Claude Code reads this file
through `CLAUDE.md`. Each rule is written in one place; this file says where.

| Question | Place |
|----------|-------|
| What is open, who has it, what is next | Jira project `SEG`. Nothing else holds status |
| Issue, label, column and merge rules | `docs/TRACKING.md` |
| How to build and test, and the traps | `docs/BUILDING.md` |
| Starting a task | `.claude/skills/start-task/SKILL.md` |
| Finishing a task | `.claude/skills/finish-task/SKILL.md` |
| Dart and Flutter code | `.claude/rules/very-good-standards.md`, `layered-dependencies.md`, `cubit-ownership.md` |
| Firmware and the pedal link | `.claude/rules/firmware.md` |
| What was built before 2026-12-30, and why | `docs/HISTORY.md`. Search it; do not read it whole or add to it |

Claude Code loads the files in `.claude/rules/` when a matching file is
touched. Any other agent reads them before it edits such a file.

## The workflow

The owner says what they want, approves screens, and tries finished work on
the console.

1. **Start with a task card.** Run the `start-task` skill before planning or
   editing. It finds or opens the issue, writes the examples the owner
   approves, and decides every situation the change can meet.
2. **Ask the owner only what they would notice while playing**, one question at
   a time, in plain words. Decide technical matters yourself and write the
   decision on the issue.
3. **Keep a change small.** One behaviour or one screen per PR. Split a change
   that passes about 1,000 changed lines, not counting generated files,
   recorded data and images.
4. **Finish with proof.** Run the `finish-task` skill: tests, screenshots,
   deliberate breaks for risky code, review, merge, and one closing message.
5. **An approved example is a promise.** Never loosen it, or the test for it,
   without telling the owner.

A trivial one-line fix needs no issue and no card. It still goes through a PR.

A question, or a look at something, needs none of this.

## Sessions

- One issue is one thread, in its own branch and its own git worktree. Never
  run two threads in one checkout, or two sessions on one thread. Two sessions
  never edit the same files at once.
- At most 4 sessions build at the same time. At most 3 things wait for the
  owner; all console checks together count as one. Above that, finish or
  review what is open before starting work that will need them.
- With no Atlassian connector in the session, stop and tell the owner. Do not
  plan, edit or open a PR until it is connected.
- Name a branch `<type>/<description>`, Conventional Commits, lowercase words
  and hyphens: `fix/console-restart-spinner-notice-band`. The types are `feat`,
  `fix`, `chore`, `docs`, `refactor`, `test`, `build`, `ci` and `perf`. No agent
  name (`claude/`, `cursor/` and `codex/` are wrong) and no issue key. A stacked
  part adds `-p<K>`.
- A PR title ends with `(SEG-N)`. The PR that completes the issue says
  `Closes SEG-N` in its body; a part that leaves work behind says `Refs SEG-N`.
- Pull requests, commits, issues and comments are public and go out under the
  owner's account. Write them as their own notes, neutral or in the first
  person, and never as "the owner": "Approved on 30 December", "Open
  questions", "I tried it on the console". Use "I" only for what they did
  themselves.
- Push with `git -c credential.helper='!gh auth git-credential' push`. A hook
  refuses a bare `git push`, which hangs on the macOS keychain.
- Ending with work unfinished: push the branch, and comment on the issue what
  is done, what is next, and what the next session must know.

## Sibling repos

- [`tomassasovsky/segno-design`](https://github.com/tomassasovsky/segno-design)
  holds the design's history and studies. For UI work, clone it next to the
  main checkout, at `../segno-design` (worktrees find it there too), and run
  its `tool/setup.sh` once. CI's `design` job uses the commit in
  `.github/segno-design.sha`; a change that needs a newer study updates it.
- [`tomassasovsky/segno-hardware`](https://github.com/tomassasovsky/segno-hardware)
  holds the boards, the enclosure and the printed parts. The firmware and the
  pedal link contract stay here under `firmware/`. A change to a board's pin
  map or to the link needs a PR in each repository, linked to each other.

## Design source

The app is the reference for what is built, and the PNGs its screenshot suites
render show it.

- **A new or changed screen is drawn in an artifact first**, and the owner
  approves it there before it is built. The built screen matches the approved
  drawing. Where something is not drawn, ask.
- **A UI PR carries screenshots of the app**, and links the artifact.
- **The reasons behind a design** go in `docs/brainstorm/` or `docs/plan/`.
- **Penpot and Pencil are retired** (SEG-282). Do not use their tools.
  Comments and plans that cite pen frames (`segno-ui.pen`, `AREA / name`) or
  Penpot pages mean the design up to 2026-11-30, kept in segno-design. Where
  they and the app disagree, the app is right.

## Verify loop

While iterating, run only the tests for the code you touched. Run the full
suites that apply once, before pushing; CI runs everything on every push.

- **Dart and Flutter tests:** the Very Good CLI MCP `test` tool, with the
  package's absolute path in `directory` and the files in `paths`. A plugin
  hook refuses any shell command that contains `flutter test` or `dart test`.
- **Engine tests:** `bash packages/segno_engine/src/test/run_native_tests.sh`
- **Always clean:** `dart analyze`, and
  `dart run tool/check_no_widget_methods.dart`. `bloc lint .` finds no files
  under `.claude/worktrees/`; CI runs it there.
- **Screens:** delete `test/screenshots/goldens/`, render with the same `test`
  tool (`paths: ["test/screenshots"]`, `tags: "screenshots"`,
  `update_goldens: true`), and look at the new PNGs against the approved
  artifact.
- **Formatting:** a hook formats each edited Dart file. Do not format by hand
  or commit format-only churn.

## Engineering principles

- Do not preserve backward compatibility. Remove obsolete paths instead of
  adding compatibility layers, fallbacks, or migrations.
- Choose the simplest implementation that fully meets the current
  requirements. Avoid speculative abstractions, configuration, and
  indirection.
- Grow the system in layers. Start from the smallest version that works end
  to end, and add each new capability on top of a product that already
  works.
- Keep components modular and concerns clearly separated.
- Study how established products solve the problem before designing a
  solution, and adopt their proven patterns.
- Use the dependencies already in the project, then an established library,
  before writing your own. Check a library's documentation and types before
  deciding that it lacks something.
- Make architectural decisions for the long term. Do not accept a stopgap
  meant to be replaced later.
- Dart and Flutter code follows Very Good Ventures' architecture and style
  (`.claude/rules/very-good-standards.md`).
- No method, function or getter returns a widget. Each piece of UI is a
  widget class that takes its data through its constructor. Map a list inline
  in `build`, or make it its own widget. Builder callbacks passed as arguments
  and the framework's `build` overrides are fine.
