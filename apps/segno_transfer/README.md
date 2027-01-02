# Segno Transfer

<!-- cspell:words hashlib -->

A native Mac app for downloading performance recordings from a Segno appliance.
Requires macOS 14 or later. The app is separate from the Segno instrument runtime.

## Install

Download the Apple Silicon disk image from
[GitHub Releases](https://github.com/tomassasovsky/segno/releases/tag/transfer-v0.2.0)
and drag **Segno Transfer** into **Applications**. The image includes first-launch
instructions and the project license.

Releases use free local signing, without paid Apple signing or notarization.
If macOS blocks the first launch, dismiss the warning, then open **System
Settings → Privacy & Security → Open Anyway** for Segno Transfer and confirm.
[Apple's instructions](https://support.apple.com/en-us/102445).

## Use

1. Open **Segno Transfer** and enter the appliance's address. Both devices need
   to be on a network where the Mac can reach the appliance.
2. Click **Connect**. The newest performance's main recording is selected.
3. Select performances in the left column. Click a performance to choose its
   main recording, individual inputs, loops, dry tracks, or tracks with effects.
   The main recording is the console's copy of it at the loudness of released
   music, once the console has made one; the original is what the Live set uses.
4. Edit **Save as** for each selected file and choose a destination using **Change**.
5. Click **Download**. **Show in Finder** reveals the verified copies.

## Open in Ableton Live

The console writes a Live set (`project.als`) for each take when the take
finishes. **Open in Live** downloads that set and every file it uses (the main
recording, inputs, loops and stems) into a folder named after the performance in
the download folder, keeping the layout the set expects. The folder gets an
empty `Ableton Project Info` folder, which makes it a Live Project, so saving in
Live writes the set in place. Each file is verified with SHA-256 like any
download. Then the set opens in Ableton Live. Progress and **Cancel** work as
they do for **Download**. A cancelled or failed download opens nothing and
leaves no folder behind.

Clicking **Open in Live** again reopens that copy, with any edits saved in
Live: the set is yours once downloaded. Before it opens, every console file the
set uses is checked against the SHA-256 recorded when it was downloaded. A file
that is missing or does not match is downloaded again while the console still
has it; one the console no longer has is left for Live to report as missing.
`project.als` itself is never replaced, since Live rewrites it on save. Files
you added to the set are left alone. With several copies of a take, the one
saved last reopens. A fresh copy is downloaded only when the download folder
holds none for that take.

The button is disabled, with the reason beside it, when Ableton Live is not
installed or the take has no Live set. A take whose set is missing (for example
one recorded before the console wrote sets, or one whose set failed to write)
gets one from **Library > Audio > Performances > DAW project** on the console.

## Segno plugins

The app carries the Segno plugins (`Segno.vst3`, the console's effects with
their pedal faces) and installs them for you. When a set uses Segno effects
and the Mac has no `Segno.vst3`, or has an older one in
`~/Library/Audio/Plug-Ins/VST3`, **Open in Live** asks first:

- **Install** (or **Replace** for an older copy) copies the plugins into
  `~/Library/Audio/Plug-Ins/VST3`, then opens the set.
- **Open Without Plugins** (or **Open Without Updating**) opens the set
  without changing anything. Missing plugins make the effects open as
  missing devices.
- **Cancel** opens nothing.

**Plug-ins > Install Segno Plugins** makes the same offer at any time, or says
the copy on this Mac is up to date. "Older" compares the bundles' versions
(`CFBundleShortVersionString`, then the `CFBundleVersion` build number).
Transfer never writes outside `~/Library/Audio/Plug-Ins/VST3`. If an older
copy is installed for every user in `/Library/Audio/Plug-Ins/VST3`, the app
says so and leaves it to you to remove. After installing, rescan plug-ins in
Live (**Settings > Plug-Ins > Rescan**) or restart it.

The installed copy keeps the app's ad hoc signature and, like everything in a
downloaded app, macOS's quarantine mark; Transfer does not remove either. If
macOS says it cannot verify `Segno.vst3` when Live scans it, approve it in
**System Settings > Privacy & Security** with **Open Anyway**, as for the app.

Click the **Play** button beside any audio file to hear it before downloading.
Playback streams small sections over the existing connection and starts before
the whole file transfers. Use Play/Pause and the timeline to seek anywhere; the
app fetches the requested section. A buffering message appears when more audio
is needed. Closing the preview stops its reads. Quitting waits for connection
and temporary-file cleanup, including recently closed previews. Listening does
not change the download selection or add a copy to the chosen folder.

Streaming uses SSH transport integrity and checks that each section belongs to
the listed source version. **Download** still retrieves and verifies a complete
copy with SHA-256 before saving it.

The app remembers the connection and download folder on this Mac. Source files
are never renamed or deleted. Existing download names receive a numbered suffix.
Cancelled/failed files stay selected for retry; completed files are deselected.
Only complete WAV containers in finalized captures are offered. Raw capture PCM,
DAW project files and metadata are not standalone audio downloads; the Live set
downloads through **Open in Live**.

## Connection

Segno Transfer uses the Mac's `/usr/bin/ssh`, SSH configuration, keys and key
agent. **Connection settings** exposes the username, recording folder and an
optional key path. The default recording root is `/data/Documents/exports`.
The helper uses Python 3, jq and sha256sum, all present on the current appliance.
It does not require Python's json or hashlib packages, which the minimal image
does not ship.
The read-only helper runs through SSH without installing a service or changing
the appliance. It serves complete WAVs and the take's own `project.als`, and
only from inside the take's folder. The Mac reads the set itself (gzipped XML)
to decide which files to fetch.

The appliance lets in only approved computers and takes no password. Approve
this Mac once, as `deploy/yocto/README.md` says under "Who gets in over SSH";
until then the app says the appliance rejected the connection.

The host must already be trusted by SSH. For a new Mac/appliance pairing, first
connect using SSH to verify its identity and unlock the key if necessary.
Password entry and first-time pairing are not provided by this version.

## Build and check

Building the app builds `Segno.vst3` first
(`packages/segno_engine/vst3/build.sh`): it renders the pedal faces with
Flutter 3.50 (`FLUTTER=/path/to/flutter-3.50/bin/flutter`), then runs the
CMake Release build. The plugin adds about 71 MB to the disk image. The app
icon, `AppIcon.icon`, is an Icon Composer file, so the build needs Xcode 26 or
newer: `actool` compiles it into the icon macOS 26 draws and an `.icns` for
macOS 14 and 15. Its design is the "Segno Transfer / AppIcon" board on the
Penpot page "03 DESIGN SYSTEM / 03 App icons".

```sh
python3 -m unittest discover -s apps/segno_transfer/Tests/RemoteTests -v
swift test --package-path apps/segno_transfer
swift format lint --strict --recursive apps/segno_transfer/Sources apps/segno_transfer/Tests/TransferCoreTests apps/segno_transfer/Package.swift
FLUTTER=/path/to/flutter-3.50/bin/flutter bash apps/segno_transfer/build-app.sh
bash packages/segno_engine/vst3/test/run_bundle_tests.sh packages/segno_engine/build/vst3 \
  "apps/segno_transfer/dist/Segno Transfer.app/Contents/PlugIns/Segno.vst3"
bash apps/segno_transfer/package-app.sh
```

The build produces `apps/segno_transfer/dist/Segno Transfer.app` for the build
Mac's architecture. Copy the whole app bundle to Applications or another folder.
It is signed locally, without Apple notarization or an App Store distribution.
Build on the intended architecture when preparing another Mac's copy.

The release package currently targets Apple Silicon. The packaging script puts
the app, an Applications shortcut, installation instructions and license into a
compressed disk image and generates `SHA256SUMS`.

## Publish

Update the app version in `build-app.sh` and the release notes, then push a
matching `transfer-vVERSION` tag. The Segno Transfer workflow runs its tests,
builds and packages the app, and publishes the disk image and checksum on GitHub.
It rejects a tag that differs from the app's version. Companion releases use
their own tags and do not replace the repository's latest-release designation.

## Design and boundaries

SwiftUI views → `AppModel` → `RecordingRepository` → OpenSSH client. Tests run the
real read-only helper against temporary recording fixtures through a local
process substitute, with additional state tests and transfer-failure cases.
Audio transfer and hashing use bounded memory and run outside the UI thread.
Files are published with an exclusive rename only after length and SHA-256
verification. The app never interprets a failed transfer as a completed file.

The Mac companion uses native window controls and spacing. Its layout and the
reason for differing from appliance geometry are recorded in the design file
(the Penpot file segno-ui, converted from `segno-ui.pen`).
Its terminology follows the instrument's main performance/input/loop concepts.
Offline-rendered tracks can be musically incomplete even when their WAV
container is complete; this utility preserves their bytes rather than rendering
or certifying the mix. Transfers and source hashing use appliance disk/network
resources; audio-under-transfer stress testing is a separate validation.

Tracked in #1056; see the September 15 brainstorm and implementation plan.
