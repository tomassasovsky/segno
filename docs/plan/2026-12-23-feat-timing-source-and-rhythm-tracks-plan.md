---
title: "feat: choose the timing source, and mark Band's rhythm tracks"
type: feat
date: 2026-12-23
issues: [SEG-94, SEG-203]
---

## Timing source and rhythm tracks

## Overview

Two settings of Sync and Band live in Loop settings:

- **Timing source** (SEG-94): which recorded track is the shared loop that the
  others are measured against. Sync and Band.
- **Rhythm tracks** (SEG-203): which tracks always play together. In Band,
  every other track is a section, and one section plays at a time. Band only.

Today one designation, the primary track, does both jobs: it is the shared loop
and it is Band's only track that is not a section. SEG-203 separates them.

## What the code did before

- `le_engine_crown_primary` and `LooperRepository.crownPrimary` existed, and no
  widget called them. The engine only stored the designation. When the chosen
  take was not exactly one shared loop long (½, 2 or 4 of it), the shared loop
  stayed on the old take, `le_sync_quantize_active` became false, later takes
  stopped snapping, and `le_band_section` became false for every track, so Band
  played all its sections at once.
- `le_band_section` is "Band, a primary is established, and this is not it".

## Decisions

### 1. How the two settings share Loop settings

- a. **Two blocks, one under the other (chosen).** Each is a full row of one
  option per track, below the rows the SetupLoop board draws. Rhythm tracks can
  have several ticks and can be set before recording. Timing source has one tick
  and needs a recording.
- b. One block where each track is Rhythm, Section or Timing. It mixes a choice
  made before recording with one that needs a take, and one track can be both.
- c. Timing source on each track's own page. It hides which track is used now.

### 2. What choosing a timing source does

- a. **The chosen take becomes the shared loop at once (chosen).** Playing tracks
  stop first and stay stopped, as a looper mode switch does. Each take keeps its
  audio and length and is counted again as ½, 1, 2 or 4 of the new loop. The
  beats are scaled with the loop, so the tempo stays.
- b. Only store the choice, and use it when the rig is next emptied. That is
  today's behavior and is what breaks snapping.

A track cannot be chosen when another take would not be ½, 1, 2 or 4 times its
length, when another take starts part-way through it (they would no longer line
up as they were played), or when the new loop would hold a fraction of a bar
(loops follow a tempo by their bars). No case trims or repeats a take. The gate (`le_engine_timing_track_gate`) answers with
the same codes as the looper mode gate, and the audio thread checks again.

### 3. Who times a Band rig

- a. **The first completed take, section or rhythm (chosen, as SEG-203 asks).** It
  is today's rule for the primary. A rhythm take recorded after a section is
  fitted to it (½, 1, 2 or 4) by the rounding that sections already use.
- b. Always a rhythm track. A band that starts with a section would wait.

### 4. How the rhythm marks reach the engine and a session

- a. **A mask the control thread writes and the audio thread reads (chosen).** It
  touches no take and starts or stops nothing, so it needs no command and no
  `events.log` entry. The default is track 1.
- b. A queued command. It would need a new command number, which the log format
  also uses.

A session keeps the marks from format 27 (24 to 26 belong to open PRs). An older
session opens with the marks that make it play as it did: its primary track is
the rhythm track.

## Steps

1. SEG-94: engine, repository, Loop settings block and question, screenshots.
2. SEG-203 part 1: engine mask, bindings, repository, session format 27.
3. SEG-203 part 2: Rhythm tracks block, and the app's own section rule.

## Acceptance

- In Sync and Band, a ½, 2 or 4 loop take can become the timing source; the next
  take snaps to it; no take changes length or audio; playback stays stopped.
- Cancel, a take in progress, a queued action and a length that does not fit
  change nothing.
- With two rhythm tracks, both play under every section, and starting a section
  stops only the other section.
- A rhythm take recorded after a section is ½, 1, 2 or 4 times its length.
- A session saved before format 27 opens and plays as before.
- A performance recorded across these changes exports what was heard.
