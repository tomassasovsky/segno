---
description: Branch names are Conventional Commits, never an agent prefix
---

# Branch names

Name a branch `<type>/<description>`.

`fix/console-restart-spinner-notice-band`
`chore/pin-ivi-homescreen-v310`

The type matches the change: `feat`, `fix`, `chore`, `docs`, `refactor`, `test`, `build`, `ci`, `perf`. Lowercase words, hyphens.

`cursor/`, `claude/`, and `codex/` are wrong. An agent name is not a branch prefix.

The issue key stays in the PR title `(SEG-N)` and the body. It is not part of the branch name. A stacked part adds `-p<K>`: `fix/library-rows-p6a`.
