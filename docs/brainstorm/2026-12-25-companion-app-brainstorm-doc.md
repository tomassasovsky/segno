---
issue: SEG-295
date: 2026-12-25
topic: companion-app
status: direction and design approved 2026-12-26, see docs/plan/2026-12-26-feat-companion-app-plan.md
---

<!-- cspell:words unquantised AWDL NODELAY setlist Bandmate Infineon Sweetwater NIME -->

# A companion app for phones and tablets

## What We're Building

A [working demo](https://claude.ai/artifact/SHHXF1pWNG2NYztVTMMMbj) shows the app
on a tablet and a phone against a pretend console. The owner approved it as the
drawing on 2026-12-26: the look of the console's Sound page (dark ground, drawn
pedals and cables, words as buttons), with one colour per track. What the
console cannot do yet stays out of the first version; the plan lists it.

The owner rejected four earlier mock-ups: the first had gimmicks, the second did
not match the console's design, the third copied the console's stage onto the
tablet, where the console's own screen already shows it, and the fourth put every
live control on one page of small grey buttons. The direction since then:

- **Mix, Sounds and Beat** hold what a player wants to change in the middle of
  a song without bending down. Mix has levels, pans and mutes. Sounds has the
  effects of each input and track, and which tracks an input records to. Beat
  has drum pads, kits, patterns and a fill. Each page does one job, so its
  controls can be hit without aiming.
- **One colour per track**, the same on every page.
- **Words** follow the loops that are playing, with the next part and which
  tracks to add or stop.
- **Songs** works with the console off: which tracks play in each part, the
  words, and the order of the set.
- **Takes**: keep, trim, fix the balance and send.
- **Edit** opens a downloaded take and changes it. See "Editing a performance".
- **Left out:** the stage view, the pedal modes, the console's menu and Setup.

The owner's example is
[Touch OSC + the Boss RC600](https://youtu.be/DHOD1wRqrK8), a home-made tablet
surface for a floor looper. Only its title and still pictures could be read from
this session. They show effect buttons, a microphone mute, drum kits, drum hits,
level strips and a key selector. Segno's Vocal Tuner and Harmonizer have a
scale setting, so one key button that sets both belongs on Sounds. The demo does
not have it yet.

An app for phones and tablets that talks to the console over the local
network. The console stays the instrument. It never needs the app, and losing
the connection never changes what is playing.

The reason to have one is where the console sits. The feet already record, stop
and switch, and its screen can be read from standing height. What the feet
cannot do is turn a knob, move a fader or send a microphone to another track.
That takes a finger, and a finger means bending down in the middle of a song. A
tablet on a mic stand puts those few controls at the hands.

This document is a proposal to react to. Nothing in it is decided.

### What the console has today

- **Commands already have stable names.** `ControlAction.key`
  (`lib/control/binding/control_action.dart`) and `ControlValueTarget` name
  what a pedal, a jack or a MIDI control can do. A remote can send the same
  keys to the same dispatcher, so "Track 3 · Mute" means one thing everywhere.
- **State already crosses a link.** The 7" readout is a second Flutter engine
  fed with plain maps (`packages/readout_repository`), sent only when they
  change, with the waveform sent once and the playhead apart from it. That is
  the right shape for a network client. Its transport is not reusable: it is
  isolate ports inside one process.
- **The network basics are there.** NetworkManager, Avahi (the console answers
  as `segno.local`) and dnsmasq as a program. There is no server in the app.
- **Bluetooth is gone.** SEG-59 retired it and took BlueZ out of the image.
- **The engine does not build for phones.** `segno_engine`'s build hook
  refuses anything but Linux and macOS, and `looper_repository` depends on it.
  The companion therefore needs its own small models, not the console's
  repositories.
- **Segno Transfer** already downloads takes, on a Mac, over SSH. A phone
  should not hold SSH credentials to the console, so its transport does not
  carry over.

## Why This Approach

### Latency: what has to be fast

"Low latency" is four different problems. Only the first is hard.

| Kind | Examples | What it needs |
|---|---|---|
| Played in time, unquantised | pads, notes, record with Immediate timing | about 10 ms and steady: Wi-Fi cannot promise it |
| Launched on a boundary | record, mute or section change on the next bar | only to arrive before the boundary |
| Continuous | faders, FX knobs, expression | about 50 ms, and no gaps |
| Display | playhead, state, meters | smooth, not fast |

So the design rule is: **the feet keep the first kind**. For the rest:

- **Boundary actions** send early and let the engine fire them on the bar. The
  delay disappears.
- **Faders** draw at once on the tablet and send the latest value at a capped
  rate. A late value is replaced, never queued.
- **The playhead is not streamed.** The console sends position, length, speed
  and time once per change. The app syncs its clock to the console's, as NTP
  does, and draws the movement itself at the full frame rate.
- **Every command carries the time of the touch** on that shared clock. This
  makes delay measurable in the field. It could later let the engine place a
  late record press where the finger landed, which needs engine work.

Rough budget for a tap over good Wi-Fi. These are estimates, not measurements:

| Step | Time |
|---|---|
| Touch sampling and the app's frame | 8 to 25 ms |
| Network, one way | 1 to 5 ms, with spikes |
| Console app to the engine's ring | 1 to 16 ms |
| Audio callback at 32 frames, 48 kHz | under 1 ms |
| **Total, typical** | **about 10 to 45 ms** |

The average is fine. The spikes are the problem, and changing protocol does
not remove them. Apple devices leave the Wi-Fi channel periodically to look
for AirDrop peers (AWDL). One macOS report has pings going from 2-10 ms to
nearly 200 ms [1]. The reported mitigation is to put the network on the
channels AWDL itself uses: 44 or 149 on 5 GHz, 6 on 2.4 GHz [2].

### Drum hits by hand

A hit cannot be heard before it arrives, so the first time it sounds it is as
late as the link. What it does afterwards is ours to fix:

- **The touch carries its time.** The two clocks are kept in step, so the
  console knows when the pad was touched, not only when the message arrived.
- **On the beat** (the default): the hit goes to the nearest sixteenth. An
  early hit waits for it. A late one sounds on arrival and loops in its place.
- **As played**: only the delay is taken out, and the player's feel stays.
- **Holding a pad** repeats it in sixteenths. The console times these, so the
  link does not matter.
- **The pads fill the screen**, six or nine, and a touch between two pads plays
  the nearest one, so nobody has to aim.

A live solo on the pads still wants the wired link. Building a loop does not.
The demo does all of this, with a pretend Wi-Fi delay to feel the difference.

### How to connect

| Link | Latency | What stands in the way |
|---|---|---|
| **Ethernet**: a USB-C adapter on the tablet, or a small travel router | best and steady | no Ethernet on the rear wall; SEG-82 already recommends adding it |
| **Wi-Fi through a router** (home, rehearsal, own stage router) | good, some spikes | the closed aluminium box may block the Pi's antenna, never measured (SEG-82) |
| **Wi-Fi made by the console** | good at close range | same antenna; one radio, so see below |
| **USB-C cable to the Pi** | best and steady | the port is the Pi's power input, so it needs new wiring |
| **Bluetooth LE** | 15 ms or slower per exchange | retired in SEG-59; too little data for state and takes |

- **Ethernet solves three things with one hole.** It is the wired link, the
  link to a router that reaches the stage, and the answer to SEG-82.
- **The console's own Wi-Fi** should replace the joined network while it is
  on, not run beside it. The Pi's radio reportedly does both only on one
  channel [3], and its firmware is reported to crash doing both on
  Raspberry Pi OS Trixie [4]. Owners of digital mixers report the built-in
  hotspot as the weak point too, and are told to bring a router [5].
- **USB-C** works between a Pi 5 and an iPad in several write-ups [6]: the Pi
  appears as an Ethernet adapter. Here `BUCK_PI` feeds the Pi through that port,
  and SEG-99 recorded what unplugging something on that path does: the console
  loses power. It would need the Pi fed another way and a data-only socket.
- **Bluetooth LE MIDI** asks for an interval of 15 ms or less, and one study
  measured 19.1 ms end to end with a 2.7 ms deviation on its own hardware [7].
  It is no faster than good Wi-Fi and does less.

**Protocol.** One WebSocket for commands and state, with `TCP_NODELAY`, and
HTTP on the same port for audio files. `dart:io` has both, so the console needs
no new library. Avahi announces the service. UDP for meters and faders stays
out unless the measurements ask for it.

### Three ways to build it

**A. One Flutter app, served by the console as a web page first** (recommended)

The tablet scans a QR code on the readout and the app opens in its browser.
The same code is packaged for iOS and Android when a feature needs it.

- Pros: nothing to install, always the version the console speaks, works on
  any tablet, no app store to start.
- Cons: the page is plain HTTP, so the browser will not give it the microphone
  or camera, or keep the screen awake. The tablet's auto-lock has to be off.
- Best when: the first goal is live control in the hands.

**B. Native iOS and Android apps from the start**

- Pros: camera, files, share sheet, screen kept awake, finds the console by
  itself.
- Cons: two stores, an Apple developer account, and versions that drift from
  the console's. iOS asks for local network permission. Segno is GPL-3.0, and
  the FSF has held that App Store terms conflict with the GPL. The owner can
  license his own code separately, but any outside contribution or GPL library
  in the app has to allow it. This needs a proper check before any store.
- Best when: video or take sharing is the first goal.

**C. No app: MIDI over the network, with an existing controller app**

- Pros: small, and the console's MIDI Learn already does the mapping.
- Cons: no names, no waveforms, no sounds, no library; the player builds the
  layout. It is a controller, not a companion.
- Best when: only some extra faders are wanted.

### Editing a performance

The owner asked for this on 2026-12-26: download a full performance recording
and edit it, "sort of like a DAW but way more specific for a looped recording".

What makes it specific to loops:

- **Rows are tracks and columns are times round the loop.** There are no clips
  to line up, because everything already sits on the bar.
- **One fix reaches every repeat.** An edit applies just here, in every chorus,
  or every time. A wrong hit in a loop is fixed once.
- **A bar can borrow another bar** of the same loop.
- **An empty square brings the loop in**, so a loop that was started too late or
  stopped too early can be fixed afterwards.
- **A late loop moves back onto the beat** for the whole song.
- **Parts can be cut, repeated, moved and made longer.**
- **What was played live is not a loop.** It is edited where it happened, or
  replaced by the same bars of another chorus, which line up because the loops
  underneath are the same.
- **Pedals can be changed afterwards**, because the clean sound is recorded.
- The take itself is never changed. The result is sent as a song or as separate
  tracks, or goes back to the console as a song to play live.

Follow-up questions from the owner, and what the demo does:

- **No song, so no named parts.** This is the normal case: the console has no
  verses or choruses. A new part starts each time a loop comes in or goes out.
  The same loops get the same letter, and a letter can be named once for every
  place it appears.
- **Effects and mix.** Edit has three views: Loops, Mix and Sounds. A square can
  also have its own volume and its own pedals on or off.
- **Tracks nothing was played on** are hidden. They hold no sound to bring in.
- **Tempo or time signature read wrong.** The loops stay in time, because their
  length is what was played. Only the bar lines are wrong. One panel sets how
  many bars a loop is and how many beats a bar has, with half, double, tap, and
  a click to check by ear. No sound is stretched. The console can already read
  a loop as half or twice its bars.
- **Volume or effects that change during the take.** Each move is kept, drawn on
  the square it happened in, and travels with that square. In Mix and Sounds the
  controls move as they did in the take. A move can be recorded again over the
  old one while the song plays, removed from a square, or switched off for a
  track. Dragging a control without recording shifts the whole ride and keeps
  its shape.

What the console already keeps in a take: each input clean and as heard, the
loops, the overdub layers, and a timed log of mutes, track volume and pan, and
of switches and settings on a lane's own effects. The log format says changes to
a track's effect chain are not replayed: only the chain the take started with is
in its manifest.
What is still needed:

- logging changes to a track's effect chain, so those moves come back too;
- a view for Free mode, where each track loops at its own length and the
  columns do not line up, and for a take with no loops in it;
- a way to fetch a take over the network. The demo's 1.7 MB per second of music
  is an estimate, not a measurement;
- the bar each loop started on, checked against real takes, and what a take
  keeps of undo, clear and replace. SEG-50 works on that for the stems;
- Segno's effects running on the tablet, or the console rendering the result;
- a rule for finding a late loop or a stray hit. The demo plants both.

On 2026-11-12 the owner turned down "our own editor" as months of work next to
Ableton Live, which can already open a take. This editor is smaller: it changes
loops and parts, and leaves detailed mixing to Live. The cost still needs a
decision before it is planned.

### What it could do

Ordered by what I would build first. "Needs" says what is missing beyond the
connection itself.

| # | Function | Why it helps | Needs |
|---|---|---|---|
| 1 | **Live control**: effects, levels, pans, mutes, and which tracks an input records to | change it mid-song without bending down | |
| 2 | **Beat**: bring in a kit and pattern on the bar, fills, hits by hand | start a rhythm from the hands | see "Drum hits by hand" |
| 3 | **Takes**: listen, name, download, share | from the gig to a phone without a USB stick | file access over HTTP |
| 4 | **Sounds**: knobs and presets | tune a sound with the guitar on | |
| 5 | **The phone's keyboard** for any name on the console | typing on a floor screen is slow | |
| 6 | **Setlist and lyrics**: sessions in order, words and notes per song | the tablet is on the mic stand anyway | a setlist model |
| 7 | **Send audio in**: backing tracks and loops from the phone | today it takes a USB drive | SEG-225 for loops |
| 8 | **Film with the console's sound**: the phone films, the clip gets the recorded mix, already in sync | loop performances live on video; the shared clock makes it cheap | native app |
| 9 | **Sound engineer's view**: levels and mix from the room, no transport | someone out front can help | roles |
| 10 | **Setup and care**: pedal assignments, updates, storage, logs to send | long forms are easier in the hand | |
| 11 | **Expression pad**: XY or tilt on any FX parameter | a second expression pedal for free | |
| 12 | **Bandmate's monitor mix** | each player sets their own ears | per-output levels in the engine |
| 13 | **Tempo shared with other apps** (Ableton Link) | play along with an iPad synth | licence check |
| 14 | **Pads and keys** for the instruments | play without a MIDI keyboard | wired link only |
| 15 | **Edit a take**: fix loops, cut and move parts | finish a recording without a computer | see "Editing a performance" |

Number 1 alone is a useful product, and it exercises every part of the link.
The owner called filming (8) a gimmick, so it is not in the demo.

## Key Decisions

Proposed, all open to change:

- **The console never depends on the app.** A dropped link leaves the audio
  and the pedals as they are. A control held on the app is released, as an
  unplugged MIDI device's is.
- **The app names its track.** It never moves the console's selected track, so
  the foot and the hand do not fight. Where both change one value, the last
  change wins and both screens show it.
- **Pairing by code.** The console shows a code or QR once per device. Clear
  all, delete and restart ask first on the app.
- **Audio comes first on the console.** State goes out only on change, and
  meters at 30 Hz at most. SEG-90 found the audio callback sensitive to memory
  traffic, so the server's load is measured, not assumed.
- **Shared code is a pure Dart protocol package**: messages and models, no
  engine and no Flutter. The server is a data client behind a repository, per
  the layer rules.

## Before any of it

1. **Measure Wi-Fi with the console closed** (SEG-82, option 1). If the box
   blocks the radio, the plan becomes Ethernet first.
2. **Measure the link.** A small echo service and a test page: 10 minutes each
   over router Wi-Fi, the console's own Wi-Fi and Ethernet, on an iPad and an
   Android device, while the console plays a full rig. Record median, 99th
   percentile and worst delay, and the late audio callbacks. Proposed pass: 99%
   of commands under 30 ms one way, and no added late callbacks.
3. **Close the open SSH login.** The image enables root login over SSH with an
   empty password (`segno-kiosk-image.bb`, marked as a bring-up convenience to
   drop before production). Anyone on the same network can take the console.
   A companion app puts more people on that network, and pairing means nothing
   while this is open.

## Open Questions

1. **Which controls belong on the playing pages?** The demo has three inputs, eight tracks
   and the beat. Anything not reached for mid-song should come off it.
2. **Phone or tablet first?** Live control wants a tablet. Takes want a phone.
3. **Does the rear wall get Ethernet** before the metal is cut again?
4. **One person or a band?** Roles, monitor mixes and the engineer's view only
   matter for the second.
5. **Is a store release wanted?** If so, the licence question comes early.

## Sources

The outside pages could not be opened from this session, only read as search
summaries. Check these before relying on a figure.

1. [Apple forums: macOS Wi-Fi ping spikes](https://developer.apple.com/forums/thread/97805?page=2)
2. [The Register: AWDL latency research](https://www.theregister.com/2025/10/23/apple_airdrop_awdl_latency_research/)
3. [Infineon forum: CYW43455 station and access point together](https://community.infineon.com/t5/Wi-Fi-Combo/Looking-for-details-regarding-CYW43455-concurrent-Station-and-AP/m-p/122653)
4. [raspberrypi/linux issue 7092](https://github.com/raspberrypi/linux/issues/7092)
5. [Sweetwater: X AIR troubleshooting](https://www.sweetwater.com/sweetcare/articles/x-air-troubleshooting-guide/)
6. [Pi 5 to iPad over USB-C](https://dl1gkk.com/raspberry-pi-5-ipad-usb-c-gadget-ham-radio/)
7. [NIME 2019: MIDI over Bluetooth Low Energy](https://nime.org/proceedings/2019/nime2019_paper006.pdf)
