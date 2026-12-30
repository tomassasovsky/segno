# Tracking system — how work is tracked in this repo

One place to answer "what's done / in-flight / blocked / next" without reading
prose or reverse-engineering git. **Jira is the only status; `docs/` stay the
deep intent.** Each Jira issue is a thin skin over work that already lives in
the repo and links to its brainstorm/plan doc.

This file is the contract. **Any session — human or agent — keeps it current.**

## Where the work lives

- **Jira project `SEG` ("Segno.")** on <https://aquiles-team.atlassian.net>
  (cloudId `8bd5ad29-9876-4571-adbf-07b7eeba3260`). Every piece of the owner's
  work is a `SEG-N` issue: a Task or a Bug, or an Epic with those under it.
- Agents read and write it through the Atlassian MCP connector:
  `searchJiraIssuesUsingJql` to find issues, `createJiraIssue`,
  `editJiraIssue`, `transitionJiraIssue` and
  `addOrEditJiraIssueComment`. With no Atlassian connector in the session,
  stop and tell the owner; do not track work anywhere else.
- **GitHub Issues are the public intake only.** Outside contributors file bugs
  and requests there, because the Jira project is private. Triage moves each
  one into Jira: create the `SEG` issue with a link to the GitHub issue,
  comment the key on GitHub, and close the GitHub issue.
- Issue numbers written `#N` in `docs/`, commit messages and PRs before
  2026-11-21 are GitHub issues. The open ones moved to Jira that day;
  `docs/tracking/github-to-jira.md` maps each number to its key.

## The board

The board's columns say where the work stands for the owner. Sprints are two
weeks; the owner plans each one from the backlog.

| Column      | Means                                                        |
|-------------|--------------------------------------------------------------|
| To Do       | In the backlog or the sprint, not started                    |
| In Progress | An agent session is working on it                            |
| Needs me    | Waiting on the owner; the issue's `needs-*` label says why   |
| Done        | Merged, or closed with a reason in a comment                 |

Move an issue by the column it goes to: `listJiraIssueTransitions` names the
transition that leads there. Transition ids are not written down here because
they change when the board's columns change.

Agents pick work from the active sprint first. An issue goes to **Needs me**
the moment its gate is reached: the plan is committed (`needs-plan-approval`),
the screen is ready for the owner to look at (`needs-merge`), or the build is
merged and waits for a check on the console (`needs-hardware`).

## The pipeline (agent stages)

The agent's own progress is a `stage-*` label on the issue. It is for agents;
the owner reads the column.

```
brainstorm → plan → plan-review → build → in-review (PR: CI + code-review) → merged (Done)
```

| Stage label        | Advanced by                    | Proof artifact                     |
|--------------------|--------------------------------|------------------------------------|
| `stage-brainstorm` | `brainstorm` skill             | `docs/brainstorm/*.md` committed   |
| `stage-plan`       | brainstorm lands               | `docs/plan/*.md` committed         |
| `stage-plan-review`| `plan-technical-review` skill  | review notes / approval            |
| `stage-build`      | branch pushed / first commit   | branch + commits                   |
| `stage-in-review`  | PR opened naming `SEG-N`       | PR + `gh pr checks`                |
| (Done)             | PR merges                      | the agent moves the issue to Done (`needs-hardware`: to Needs me) |

Branch names, PR titles and `Closes` or `Refs` are in `AGENTS.md`, "Sessions".
One issue never has two open PRs that both close it. Jira does not close issues
from a PR, so the agent that merges (or sees the merge) moves the issue.

## The gate labels — which call needs the owner

Each issue carries exactly one gate label. It's a *ceiling*, not a mandate.
Decide it with three questions, in order:

1. **Can it be verified end-to-end here?** (native C tests + Dart tests + `analyze`
   + the `/code-review` skill can prove it). If **no** → `needs-hardware`
   (device-gated: "green in CI" ≠ "works"). The code merges; the issue waits
   for the check on the console.
2. **Does it need a judgment the owner owns?** Direction/product/architecture/
   licensing → `needs-plan-approval` (stop after the plan; the owner approves
   direction).
3. **Does it show the owner a screen they have not approved?** A new or changed
   screen that the owner has neither approved as an artifact nor seen built →
   `needs-merge`. Anything else → `agent-merges`.

| Label                  | Agent does                              | Owner touches it        |
|------------------------|-----------------------------------------|-------------------------|
| `agent-merges`         | brainstorm → build → green → **merge**   | never (audit after)     |
| `needs-merge`          | build → green → show it → **merge** on the owner's yes | looks at the screen |
| `needs-plan-approval`  | brainstorm → plan → stop; once approved, build → green → **merge** | approves direction |
| `needs-hardware`       | build → green → **merge**; the issue stays open | validates on hardware |

An issue labelled `needs-merge` that has no screen for the owner to look at is
relabelled `agent-merges`.

Areas are labels too: `area-console`, `area-engine`, `area-fx`, `area-pedal`,
`area-appliance`, `area-enclosure`, `area-design`, `area-session`,
`area-updates`, `area-infra`. Priority is Jira's own field.

**Escalation is always allowed:** if an `agent-merges` item turns out to need an
architecture/direction call, stop, relabel it `needs-plan-approval` and move it
to Needs me rather than pushing through.

## The merge gate — "clean = CI AND nothing that blocks"

A PR is only mergeable when **both** are green. Two PR labels on GitHub track it:

- `ci:red` → `ci:green` — from `gh pr checks`. The Mac check (`mac-app`) runs on
  a pull request only when it changes Segno Transfer or Segno.vst3, and on
  master after a merge. Whoever merges looks at that run and fixes a failure.
- `review:pending` → `review:clean` — after the reviews below leave **nothing
  that blocks**.

Only when both are green does the PR get `ready-to-merge`. CI green alone is not
enough.

How the review runs:

- **Once, when the work is complete**, not after every fix. Fix what it finds,
  then run it a second time at most. Two rounds is the cap.
- **Correctness findings block the merge.** A correctness finding is wrong
  behaviour: a bug, a crash, data loss, a broken contract, or something wrong
  on screen. A layer-direction violation that this diff adds is one too.
  The rules and the existing debt are in `.claude/rules/layered-dependencies.md`.
  Copying a listed skip into code this diff adds blocks the merge. A skip this
  diff does not touch is a follow-up.
- **When Dart changed, the Very Good review runs beside it**
  (`vgv-wingspan:codebase-review:vgv-review-agent`). Its Critical and Important
  findings on lines this diff adds block the merge. Its suggestions, and
  findings on code the diff does not touch, are follow-ups.
- **Cleanup findings do not block.** Reuse, simplification, efficiency,
  altitude and style findings go into the PR body under "Follow-ups", or into
  a follow-up Jira issue when they are worth doing. The review mode reports
  several findings every time, so "comes back empty" is not the bar.
- If blocking findings remain after the second round, the PR stays at
  `review:pending` and the agent reports them instead of starting a third
  round.

## Keeping it current

The `start-task` and `finish-task` skills say when each update happens. In
short:

- **Starting:** one `stage-*` and one gate label, the task card in the
  description, In Progress, and the branch name in a comment.
- **Stage changed or parked:** the labels and the column.
- **PR opened:** `stage-in-review` on the issue; `ci:*` and `review:pending` on
  the PR.
- **Reviewed:** `review:clean` when nothing that blocks remains, or leave
  `review:pending` and report it. With `ci:green` too, add `ready-to-merge`.
- **Waiting for the owner:** Needs me, with a comment that says in one plain
  sentence what they need to do.
- **Merged:** comment the merge commit. Done, or Needs me for
  `needs-hardware`, with what to try on the console.
- **Part of an Epic finished:** that Task to Done.

## Who merges

The agent merges, with `gh pr merge --squash`, once the PR is
`ready-to-merge` (CI green on its head commit and nothing left that blocks)
and its final diff undoes nothing (`finish-task` skill, "Merge"). It then says so
in one line. The owner does not merge.

One kind of PR waits first, whatever its issue's gate label: one with a new or
changed screen that the owner has not approved. Show it to them, and merge on
their yes. `needs-merge` marks an issue where that is the only thing left.

To hold any other PR, the owner says so.
