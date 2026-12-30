---
title: "feat: a recording is as loud as other songs"
type: feat
date: 2026-12-30
issue: SEG-350
status: approved by the owner 2026-12-30
---

<!-- cspell:words LUFS dBFS dBTP ebur alimiter dual Portacapture Sheeran Tascam H6essential H6studio -->

## A recording is as loud as other songs

## Overview

A recorded performance is much quieter than other music. The console records its
main output with headroom, as it should: two of the owner's takes measure -17.7
and -19.5 LUFS, with peaks up to 3.9 dB over full scale for about four seconds.

From now on the console writes a second file beside the recording, the
**listening copy**: the same music at -12 LUFS, with its peaks held. Playing,
sending and exporting use the copy. The recording is never changed, and
everything one works on (stems, inputs, loops, the Live set) keeps using it.

There is no setting, no new screen and no new text.

## The owner's examples

1. I listen to a recording on the console, the phone or the Mac: it is about as
   loud as other songs.
2. I send or export a recording as a song: the file has that loudness too.
3. I play two recordings one after the other: they are about equally loud.
4. A loud hit in a recording does not crackle.
5. I open the Ableton Live project, the stems, the inputs or the loops: they are
   as I played them. So is the original main recording.
6. While I play, the console sounds as it did before.

**Measured as:** integrated loudness -12 LUFS, within 0.5 LU (ITU-R BS.1770-4,
gated), and no true peak over -1 dBTP.

## How others do it

| Product | What it does | Source |
|---|---|---|
| Zoom H6essential, H6studio | Records 32-bit float. **Normalize** is a choice at export: the highest peak goes to the maximum. The export is a new file; the recording stays. The H6studio can also even out the volume while it plays recordings | Zoom's manuals, "Changing the format and exporting files" and "Automatic volume adjustment during playback" |
| Tascam Portacapture X8 | **Normalize** raises the loudest peak of the mix to the maximum. It overwrites the file and leaves the separate tracks alone | Tascam's reference manual, "Normalizing recordings" |
| Ableton Live | **Normalize** at export: the highest peak goes to the maximum. Dither for files under 32 bits | Live's manual, "Rendering options" |
| Logic Pro | **Normalize** at bounce and as an audio file command: by the highest peak | Apple's Logic Pro guide |
| Sheeran Looper X | Nothing on loudness or normalizing in its guide | User guide 1.0.0 |
| Boss RC-600 | Roland's support page speaks of WAV export and says nothing on level. Its parameter guide could not be opened from here, so this is not settled | Roland support |

They agree on two things: the recording stays or is at least a file of its own,
and the separate tracks are left alone. All of them go by the highest peak. That
would not help here: the takes already peak over full scale and are still quiet.
So the level is set by loudness, as streaming services do, and a limiter holds
the peaks.

## The copy

- `<take>/listening/<name of the main part>`, one file for each part, 24-bit WAV,
  with exactly the frames of its part.
- They are written into `listening.part/`. When all are complete and on the disk,
  that folder is renamed to `listening/`. The rename is the only thing that makes
  a copy, so a power cut can never leave a half one.
- Two passes over the files, on a worker thread of its own at low priority. It
  reads and writes files, takes no lock, and touches nothing of the audio thread.
  Its memory is fixed, whatever the length.
- **First pass, the gain.** Limiting takes loudness away, so the gain cannot be
  read off the recording's own loudness. The meter works out the loudness *after
  limiting* for every whole gain from -40 to +20 dB at once, a millisecond at a
  time, and takes the gain between the two that lie around -12. One pass, no
  search.
- **Second pass.** That gain, then the limiter the owner picked by ear: ceiling
  -1.5 dBFS on peaks read at four times the rate, 3 ms lookahead, 80 ms release.
  The gain moves in straight lines, never in a step, and no tip is cut. It runs
  on across the parts.

## Decisions

| Case | What happens |
|---|---|
| Silent, or nearly | The gain is at most **20 dB**, so noise stays noise. A recording under -32 LUFS ends quieter than -12. Pure silence keeps its level |
| Shorter than 0.4 s | There is no loudness to measure: the level stays, peaks are held |
| Louder than -12 | It is brought down to -12, so that two recordings are equal |
| Mono | Counts for both speakers, which is where it plays |
| One-sided | Measured as the standard says; the silent side stays silent |
| NaN, infinite, or more than 60 dB over full scale | Counts as silence, in the measurement and in the copy |
| Dither | None. The rounding of 24 bits is 144 dB down, under the noise of any input, and without dither the same recording always gives the same file |
| Disk nearly full | The copy is only started when, with it written, the disk still has what a new recording needs and the low-disk warning stays away. Otherwise the original is heard, and it is tried again later |
| Power lost half way | The unfinished folder is removed and the copy made again |
| Take renamed or deleted meanwhile | That comes first: the work stops, then the take is renamed or deleted |
| A new recording starts, or stems are rendered | The work stops at once and starts again afterwards. Recording never waits for it, and is never refused for it |
| Playing without recording | The work goes on |
| Very long takes | One copy for each part. A 24-bit part is always smaller than the original, so no limit is met |
| A take that cannot be read or written | Skipped until the console starts again; the original is heard |
| Which take first | One mechanism for new, interrupted and old takes: whichever has no copy, newest first |

**Size.** A copy is three quarters of the main recording, about 12 % of a whole
take: 17 MB a minute. The free-space rules only look at what a new recording
needs, not at the size of a take, so they do not change.

## Who uses which file

| | File |
|---|---|
| Library: listen, the picture of the wave, export as audio | copy |
| Library: recording as a backing track | copy. The backing level is one for all files and most of them are released songs; the original would come in 6 to 8 dB under them, with peaks over full scale |
| Phone: listen, picture, download, share as played | copy |
| Segno Transfer: listen and save the main recording | copy |
| Package for a DAW, Live set, stems, inputs, loops | original |
| Edit in the phone app | its own inputs, as today |

Length and frames are the same in both. The picture is made from the file that is
heard. Without a copy, every one of these uses the original, as today.

The console gives the phone the copy under the name the phone already knows, so
the phone's list does not change. The phone app must learn to read 24-bit files
before it can share one as it was played (part 4), so the app and the console are
updated together. A take the phone already holds stays as it is until it is
downloaded again.

**Not covered:** a take recorded straight to a USB stick. The console does not
list those, so nothing makes a copy for them.

## Edit's mixdown in the phone app

It leaves the app as a song too, so it should reach the same level. Today it is
only turned down when it peaks over full scale. It takes the same two steps on
the phone: measure the finished mix, then gain and limiter. `loudness.c` needs no
engine and can be built into the app; the mix is already written to a file, which
gives the second pass its input. It also decides how loud a take sounds when it
is played with a changed balance. Not in the parts below: it gets its own issue.

## Parts

Each leaves `master` working. What reads a copy comes before what writes one, so
nothing the owner hears changes until the last part.

1. **The loudness itself:** the meter and the limiter, and this plan.
2. **The worker:** reads a take, writes `listening/`, reports, stops when asked;
   its call from Dart.
3. **Segno Transfer** uses the copy as the main recording.
4. **The phone app** reads 24-bit recordings.
5. **The console** uses the copy: the Library, the files it gives the phone, the
   format's document.
6. **The console makes the copies,** newest first, when nothing records.

## Proof

- Tests with signals of known loudness, judged by a meter written for the test
  and by ffmpeg's `ebur128`; the owner's two takes, which are not in the
  repository.
- A deliberate break of each line that matters, which a test must catch.
- Address and thread checkers; the worker beside a running audio callback.
- Time and memory for 5 minutes and 1 hour.
