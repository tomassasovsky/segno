# Documentation

This folder holds a few documents that are kept current, a few file-format
specifications, and several hundred dated records of how the project was
designed and reviewed. The current state of the project is in the documents
under "Start here". Everything under "Design records" is history: it records
what was decided or checked at the time and is generally not revised later,
so it can disagree with the code.

## Start here

| Document | Contents |
| --- | --- |
| [`BUILDING.md`](BUILDING.md) | How to build and test, and the traps of the environment. |
| [`HISTORY.md`](HISTORY.md) | What was built before 2026-12-30, the architecture and the reasons. Not added to. |
| [`TRACKING.md`](TRACKING.md) | How work is tracked in the Jira project SEG: the board, the pipeline stages, the gate labels, the merge gate and who merges. |
| [`RUNNING_ON_RPI.md`](RUNNING_ON_RPI.md) | Running Segno on the console (Raspberry Pi 5): how the app starts, logs, profiling, storage, the power button, touchscreen calibration, the audio interface and the on-device checklist. |
| [`COMPANION.md`](COMPANION.md) | The companion app for tablets and phones: installing and building it, pairing it with a console, the code, the limits of this version and the checks still to do on the hardware. |
| [`COMPANION_STORES.md`](COMPANION_STORES.md) | What the owner does to put the companion app in the stores: the private key and its copies, Google Play, keeping the songs on the tablet, and what Apple needs. |
| [`HARDWARE_VALIDATION.md`](HARDWARE_VALIDATION.md) | Checks that need real hardware and cannot run in CI, with the results of the first bench pass. |
| [`APPLIANCE_INTEGRATION.md`](APPLIANCE_INTEGRATION.md) | A record of the September 2026 integration of the console link and the update delivery: which release it was built from, what it covers, and what the release pipeline checks. |

The build and layout of the rest of the repository are described in
[`../firmware`](../firmware/README.md) and [`../deploy`](../deploy/README.md).
The hardware design is in
[segno-hardware](https://github.com/tomassasovsky/segno-hardware), and the
snapshots of the earlier Penpot and Pencil design files and the design
studies are in [segno-design](https://github.com/tomassasovsky/segno-design).

## Formats

Specifications of the files the app writes and other tools read. The code is
authoritative where a specification and the code disagree.

| Document | Format |
| --- | --- |
| [`formats/session-bundle-format.md`](formats/session-bundle-format.md) | A saved session (`.segno`): a directory with a JSON manifest, one WAV per audio layer and a mixdown. |
| [`formats/performance-manifest-format.md`](formats/performance-manifest-format.md) | `performance.json`, the manifest written with each performance recording and read by the DAW export and the offline renderer. |
| [`formats/performance-event-log-format.md`](formats/performance-event-log-format.md) | `events.log`, the sample-accurate record of every change made during a performance recording. |
| [`formats/library-sounds-format.md`](formats/library-sounds-format.md) | `Segno/Sounds/*.json`, the saved sounds the Library copies to a USB drive and adds from one. |

## Design records

Most changes follow the same path: a brainstorm compares approaches, a plan
sets out the work and its acceptance criteria, and reviews record what was
checked before merging. Each record is dated, in its file name or its
contents, and usually names the issue it belongs to: a Jira key (`SEG-N`) from
2026-11-21 on, a GitHub number (`#N`) before then. Later records and the code
supersede earlier ones.

| Folder | Contents | Count |
| --- | --- | --- |
| [`brainstorm`](brainstorm/) | Problem explorations and approach comparisons, written before planning. Named `YYYY-MM-DD-<topic>-brainstorm-doc.md`. | about 60 |
| [`plan`](plan/) | Implementation plans. Most are named `YYYY-MM-DD-<type>-<topic>-plan.md`, where the type is `feat`, `fix`, `refactor`, `chore` and so on; a few are specifications, execution guides or ledgers. | about 280 |
| [`reviews`](reviews/) | Review and verification evidence, one folder per change. A folder usually has a `review.md`, a `verification.md` or both, plus the JSON data the checks produced. Many cover the circuit boards and the enclosure (folder names ending in `-1072` belong to the PCB work in #1072). | about 70 folders |
| [`code-review`](code-review/) | Bug-focused code review reports, one `review.md` per folder. Many share a folder name with the matching folder in `reviews/`. | about 55 folders |
| [`research`](research/) | Research notes: component selection, Raspberry Pi 5 boot, a DIN MIDI bench session and the enclosure stomp-load analysis. | 4 |
| [`handoff`](handoff/) | Handoff notes for the app redesign: the accepted behavior and a map of where it lands in the code. | 2 |
| [`reference`](reference/) | A description of the Looper X device's features and UX, used for comparison. | 1 |
| [`simulations`](simulations/README.md) | Browser previews of approved LED animations. | 1 |

[`2026-07-13-backlog-triage.md`](2026-07-13-backlog-triage.md), at the top of
this folder, is a dated record of the same kind: a sweep of the backlog as it
stood on that date.
