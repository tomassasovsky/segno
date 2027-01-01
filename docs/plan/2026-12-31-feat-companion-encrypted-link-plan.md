---
title: "feat: encrypt the link between the companion app and the console"
type: feat
date: 2026-12-31
issue: SEG-324
status: approved by the owner 2026-12-31
---

<!-- cspell:words SPAKE HomeKit Syncthing dsrp keepalive libbssl HMAC APPREPO Scarlett código afuera teléfonos otros envía cifrado -->

# Encrypt the link between the app and the console

Code was read at master `55ec9c378`. Paths are relative to the repo root. Shorthand:

- `PROTO` = `packages/companion_protocol`
- `SERVER` = `packages/companion_server_client`
- `REPO` = `packages/companion_repository`
- `LINK` = `apps/companion/packages/console_link_client`
- `APPREPO` = `apps/companion/packages/console_repository`

## Overview

The app talks to the console over plain HTTP and WebSocket on port 7346. Anyone on the same network
can read everything, including the token that lets a paired device in. After this work the link is
encrypted with TLS 1.3, and the app refuses to talk to any machine other than the console it was
paired with. The player still types six digits, on the same screens.

## Problem Statement

- The token goes over the network in clear with every request. Whoever copies it can control the
  console and download takes.
- Google Play's data safety form asks whether data is encrypted in transit. The app goes public on
  9 February 2027; its closed test starts on 18 January.
- The console has no public name, so no public authority can give it a certificate. Encryption
  alone would not tell the app which machine it is talking to.

## What the owner notices

- Pairing looks the same: six digits on the console, typed into the app.
- The tablet has to be paired **once more** after the update, and "Let phones and tablets connect"
  is off until it is turned on again. This work deletes nothing in the app: songs, words, downloaded
  takes and edits stay.
- Playing, faders and meters feel the same.
- Copying a recording to the tablet may take longer. The measurement in phase 1 decides how much: a
  74 MB recording takes about 5 seconds at today's limit and about 9 seconds at half of it.
- The console's page "Phones and tablets" says it. The last two sentences of its text become:
  - "The code keeps other people’s phones out, and everything sent is encrypted."
  - "El código deja afuera los teléfonos de otros, y todo lo que se envía va cifrado."
- Copied recordings, the token and every message are unreadable to other people on the network.

## How it works

### 1. The console makes its own certificate

At the first turn-on of the switch, the console makes one key (P-256) and one self-signed
certificate. They are saved in the same record as the paired devices (`CompanionSettings`, on
`/data`). The key and the devices therefore always exist together or not at all.

The app ignores the dates and the name in the certificate. It compares the certificate itself, so a
console with a wrong clock still works.

### 2. The console's id is the fingerprint of its certificate

The id is the SHA-256 of the certificate, as in Syncthing. The random `consoleId` leaves the
messages (`HelloReply`, `PairAccepted`, `Welcome`). The app computes the id from the connection
instead of believing what the other side says.

The app opens a new connection for each request, so the check belongs to each call:
`ConsoleAccess` carries the expected id, and each call has its own `HttpClient` that knows it.

- The app stores one token per id, as it does today.
- It sends a token only over a connection whose certificate gives that id. The app compares
  `SecureSocket.peerCertificate` after the handshake and before its first byte. It does not compare
  in `onBadCertificate`: the other side can send several certificates, and that callback hears of
  one that is not trusted, which need not be the one whose key it has.
- A different certificate is a different console. No "the certificate changed" warning exists,
  because there is nothing for the player to decide.

### 3. The six digits protect the pairing

At pairing the app does not know the certificate yet, so a machine in between could show its own.
Sending the six digits over that connection would hand them to it. Sending a hash of them does not
help: a computer tries all one million codes in milliseconds.

A password-authenticated key exchange solves this. Both sides turn the six digits into a shared key
without sending anything from which the digits can be worked out. Android's wireless debugging uses
exactly this arrangement: a self-signed certificate, TLS, six digits, and SPAKE2 tied to the TLS
connection. Matter uses SPAKE2+ and HomeKit uses SRP for the same purpose.

`POST /pair` becomes two requests:

1. **`/pair/start`**: the app sends its SPAKE2 message; the console answers with its own and an
   exchange id. Each side mixes in the fingerprint of the certificate it sees.
2. **`/pair/finish`**: the app sends a proof that it has the shared key, with its name and install
   id. The console checks the proof. Only then does it answer with its own proof, the device id and
   the token. The app checks the console's proof before it stores the id and the token.

**`finish` is a new connection.** Before it sends a byte, the app checks that the certificate is the
one it saw at `start`, also when it repeats `finish`. Without this check, a machine in between could
pass `start` through unchanged, answer `finish` itself, and collect the token.

With a machine in between at `start`, the two sides see two certificates, so their keys differ and
the pairing fails. It gets one guess per attempt: one chance in a million each time. A wrong code and
a machine in between look the same to both sides. The app says what it says today for a wrong code.

The rules of an exchange:

- The limits of today stay: a code lasts two minutes, one try a second per address, five a second in
  all. They count at `start`, so starting and giving up is not free.
- An exchange lives 30 seconds from its `start`. A wrong proof ends it.
- The first good `finish` renews the code and ends the exchanges that have not finished. The same
  exchange may repeat it until its time is over, for an answer lost on the way, and gets the same
  answer. This replaces the reuse of the code in `pairing_codes.dart`. The app sends it up to three
  times.
- Closing the page or turning the switch off ends all exchanges. Forgetting a device ends its own.

### 4. Nothing cryptographic is written here

| Need | What does it |
|---|---|
| TLS 1.3 | `dart:io` (`SecureSocket`, `SecurityContext`), which is BoringSSL |
| Key, certificate, SPAKE2, HMAC | `package:boring`, BoringSSL from the Dart team |
| Order of the proofs | RFC 9382, section 4 (the app proves first) |

`package:boring` is version 0.6.0 and marked experimental. It is pinned to the exact version and
used in one small package, `packages/pairing_crypto`. If `boring` changes, one package changes.

| Package | Holds |
|---|---|
| `pairing_crypto` (new, support) | Makes a certificate, runs one side of SPAKE2, makes and checks a proof. No I/O, timers, ids or storage |
| `PROTO` | The bodies of `/pair/start` and `/pair/finish`, and the one function from certificate to console id |
| `SERVER` | TLS. `bind` takes the certificate and the key. It hands `start` and `finish` to `CompanionRequests` and does not use `pairing_crypto` |
| `REPO` | Makes and saves the certificate. Holds the code, the open exchanges and the limits, checks the proof and gives the token |
| `LINK` | Reads the certificate, returns the id with `hello` and `pair`, checks the expected id. `ConsoleLinkClient.pair` stays one call and does both requests inside; a bad proof is a wrong code |
| `APPREPO` | Stores the id and the token that `pair` returns, and decides which console to use |

### 5. Accepting connections

A handshake costs the console far more than a plain connection, and it starts before the server
knows who is calling. A client that begins one and then goes silent must not hold a place for ever.
`SecureSocket.secureServer` offers no way to end such a handshake. `RawSecureSocket.secureServer`
does: closing the `RawSocket` under it ends it. A prototype cut clients that sent nothing, one byte
and a whole first message, each after the set second, and served HTTP, WebSocket and a 100 MB
download at the speed of `SecureSocket`.

- `GuardedServerSocket` accepts from a `RawServerSocket`. A small class, `RawSocketAdapter`, gives
  `HttpServer` the `Socket` it needs. It works over a plain and a TLS socket alike.
- A handshake has 2.5 seconds in all.
- The app ends its own handshake the same way when the console goes silent, so `RawSocketAdapter` is
  a package of its own, `packages/raw_socket_adapter`, that both sides use.
- The limits of 24, 48 and 144 connections count handshakes and open TLS connections.
- Strangers may begin 10 handshakes a second per address and 20 in all. Addresses that a paired
  device has used since the server opened are exempt; right after a restart nobody is.
- The limit on strangers' requests (`stranger_requests.dart`) stays as it is.
- A connection that ends goes on until the device has its last encrypted bytes, or for 10 seconds.
- There is no TCP keepalive. The limits on silence that the server has end a device that left the
  network sooner than keepalive would.

### 6. An older console or an older app

There is one protocol, version 2, and no plain fallback. A console from before this work and a
connection that breaks give the app the same error, so it treats both the same: "Nothing answers
there", and it keeps trying. No message about versions is built for this one step. From version 2 on,
the version in `hello` tells the two apart, and the messages that exist today work. The store page
names the Segno version the app needs (SEG-368).

## Every situation

| Situation | What happens |
|---|---|
| The console restarts, or a connection breaks during the handshake | Same certificate. The app keeps trying and reconnects by itself, as today |
| The console is updated | `/data` stays, so the certificate and the pairings stay |
| An update is rolled back to a version from before this work | The switch is off, because that version cannot read the record. After updating again the certificate and the pairings are back, unless something was changed on that page meanwhile |
| `/data` is erased, or the record is damaged | It is a new console: new certificate, no devices. The app shows the old entry and finds nothing for it; tapping it asks for the code. The old entry stays until the player forgets it |
| The record cannot be read at the moment | As today: the server does not start and nothing is overwritten. Turning the switch on tries again |
| The console's address changes | The app finds it by its announcement and recognises it by its certificate |
| The app reaches the console by name (`segno.local`) instead of an address, as on iOS (SEG-367) | No difference. Nothing is stored per address; the certificate alone says which console it is |
| Another machine takes the console's old address | Its certificate gives another id. The token is never sent |
| A second console | It has its own certificate. Both stay paired, each with its own token |
| Somebody copies the announcement | They can claim the name. They cannot show the certificate, so the app does not connect |
| A device is forgotten on the console | Its token stops working, as today |
| The app is reinstalled | Pair again, as today |
| The code runs out between `start` and `finish` | The exchange keeps its 30 seconds |
| The page is closed, or the device is forgotten, during those 30 seconds | The exchange ends; `finish` is refused |
| Two devices pair at the same moment | Each has its own exchange. The first `finish` uses the code; the second gets "wrong code" |
| The console restarts during pairing | The exchange is gone; the app asks for the new code |
| The console's clock is wrong | No effect. Dates are not checked |
| The switch is turned off and on | Same certificate, same devices |

**Not hidden:** addresses, sizes and times of traffic, the console's announced name, and whether it
is showing a code. Anyone who can read the console's `/data` can read its key.

## Devices already paired

They must pair again. The old record has no key, and the repository keeps no migrations, so the old
record is not read. An app that is updated without a reinstall keeps its old entry until it pairs
again, as for an erased console.

SEG-367 changes the app's signing key. The songs, takes and edits in the test app stay: an
in-between app signed with both keys goes over it first, and the store app over that. The steps are
in `docs/COMPANION_STORES.md` (PR 2494), tried there on an Android emulator, not on the tablet.
Install both changes at the same time, before the owner's trial, and one new pairing covers both.

## Cost

Measured on an Apple M4 Pro over loopback with compiled Dart. These numbers compare plain with TLS.
They are not numbers for the console.

| | Plain | TLS |
|---|---|---|
| New connection and one request, median | 0.38 ms | 2.0 ms |
| Processor time on the server per new connection | 0.18 ms | 1.3 ms |
| A 400-byte message there and back, median | 0.06 ms | 0.19 ms |
| Sending a download at 16 MB/s | 3.7 % of a core | 17 % of a core |

If a core of the Raspberry Pi 5 is about four times slower (an assumption), then:

- a message takes less than 1 ms longer, against the 5 to 15 ms Wi-Fi already takes;
- a download at 16 MB/s takes about 70 % of one core, against about 15 % today.

Downloads are therefore the risk. In SEG-347 plain downloads already made some audio callbacks start
late (4 in three minutes at 16 MB/s through the app; none without traffic; no dropouts).

### How it is measured

Phase 1 commits a small load tool, `SERVER/tool/link_load.dart`, a program of its own that serves and
downloads with and without TLS. The run on the console needs the owner's OK and follows SEG-347:
session `rig-4-3`, four loops, the heaviest effects, Scarlett 4i4, 48 kHz, 32 frames.

Before anything is built (phase 1), with the load tool:

1. No traffic, then plain and TLS at 16, 12, 8 and 4 MB/s. Two minutes each, three times, in mixed
   order.
2. Twenty handshakes a second, the limit for strangers.

With the finished build (phase 7), through the real app:

1. The chosen download rate, and twice as many handshakes as the limit allows.
2. Two devices on Mix with moving meters.
3. Twenty reconnects and one pairing while the loops play.

Recorded each time: late callbacks, dropouts and processor time per thread. Phase 7 adds the frame
times of the console's screen, because the real server shares a thread with it.

**Rule:** no dropouts, and no more late callbacks than plain traffic at the same rate gives in the
same run. The highest rate that passes becomes `kDownloadBytesPerSecond` (`take_downloads.dart`),
which is a guess today. If the screen drops frames at every useful rate, the server moves to its
own isolate; that is a new issue, not part of this plan.

## Room for QR pairing (SEG-329)

A QR code can carry the address, the fingerprint and the six digits. The app would then check the
certificate from the first byte and run the same two requests. Nothing is built for it now: the
fingerprint being the id is all it needs.

## Alternatives rejected

| Alternative | Why not |
|---|---|
| Send the code over unverified TLS | A machine in between reads it and pairs itself |
| Send a hash of the code and the certificate | All one million codes are tried in milliseconds |
| Show a fingerprint on both screens to compare | Changes an approved screen, and people press yes without looking |
| Trust the certificate seen first | Nothing protects the first connection, which is when the token is given |
| A certificate from a public authority | Needs a public name and the internet; the console has neither on stage |
| `dsrp`, `spake2plus`, other Dart packages | One maintainer or almost no users; `boring` is BoringSSL from the Dart team |
| A proxy such as nginx in the image | One more service to configure and update, and it does not solve pairing |

## Success Criteria

```success-criteria
GOAL: Everything between the app and the console is encrypted, and the app only ever gives its token to the console it was paired with.

SUCCESS CRITERIA:
- When I type the six digits the console shows, the tablet is paired, as today | verify: test tool, directory apps/companion/packages/console_repository, paths test/end_to_end
- When I type a wrong code, the app says so and the console gives no token | verify: test tool, directory packages/companion_repository
- When a machine sits between the app and the console at the first, the second or both pairing requests, it gets no token | verify: test tool, directory apps/companion/packages/console_repository, paths test/end_to_end
- When somebody has a recording of a pairing request and tries all one million codes on it, none of them shows itself as right | verify: test tool, directory packages/pairing_crypto
- When another machine answers at the console's address, the app never sends it the token | verify: test tool, directory apps/companion/packages/console_link_client
- When the console restarts, with its settings written to JSON and read back, or its address changes, the tablet reconnects by itself | verify: test tool, directory apps/companion/packages/console_repository, paths test/end_to_end
- When a stranger begins connections and goes silent, my tablet still gets in | verify: test tool, directory packages/companion_server_client
- When I copy a recording while four loops play, nothing drops out | verify: manual 1. load rig-4-3 on the console 2. play four loops 3. copy a take to the tablet 4. read the dropout counter, expect 0
- When somebody records the network traffic, the token is not readable in it | verify: manual 1. record port 7346 on the old build while a take is copied and search it for the token, expect to find it 2. do the same on the new build, expect not to find it

NON-GOALS:
- QR pairing (SEG-329) and the USB cable
- A server isolate of its own
- Reading the records of devices paired before this work

VERIFICATION COMMAND: dart analyze && dart run tool/check_no_widget_methods.dart
```

"Test tool" is the Very Good CLI MCP `test` tool; `AGENTS.md` refuses the shell form.

## Implementation Phases

Each phase is one PR and leaves `master` working. No build goes to the owner's console from the merge
of phase 3 until phase 6 is in: phase 3 already drops the paired devices, and until phase 6 the code
itself still crosses the network.

From phase 3 on, the validation includes the root app's `test/companion`, whose fake server
implements `bind`. "The link packages" are `PROTO`, `SERVER`, `REPO`, `LINK`, `APPREPO`, and
`apps/companion` with its `takes_repository`.

### Phase 1: measure on the console

- **Status:** Done, PRs 2487 and 2510. No dropouts at 16 MB/s, plain or encrypted, once the system
  sends evenly. SEG-324 has the numbers of the three runs
- **Scope:** The load tool, its run on the console, and the numbers on SEG-324. First, because the
  result can change the download rate or stop the plan. It covers the sound, not yet the screen.
- **Files touched:** `SERVER/tool/link_load.dart`, `docs/COMPANION.md`
- **Acceptance criteria:** The table of the run is on the issue, and a download rate passes the rule.
- **Validation:** manual 1. ask the owner for the console 2. run both measurements 3. compare with
  the rule

### Phase 2: the package for certificates and the code

- **Status:** Done, PR 2490
- **Scope:** `packages/pairing_crypto` around `boring`, used by nobody yet.
- **Files touched:** `packages/pairing_crypto/**`, `tool/run_package_tests.sh`,
  `.github/workflows/main.yaml`
- **Acceptance criteria:** Same code and certificate give the same key; a wrong code or a second
  certificate does not; a proof cannot be sent back as the other side's; the messages match a run of
  BoringSSL's own; `dart:io` accepts the certificate. The package builds for Linux arm64, Android and iOS.
- **Validation:** test tool on `packages/pairing_crypto`

### Phase 3: the console's certificate, and the image

- **Status:** Done, PR 2504
- **Scope:** The console makes and saves its certificate, and its `consoleId` becomes the
  certificate's fingerprint. The id is still sent in the messages. The appliance build carries the
  new library and its licence.
- **Files touched:** `REPO/lib/src/{companion_device_store,companion_repository}.dart`,
  `PROTO/lib/src/protocol.dart`, `deploy/rpi/build/segno-build.sh`,
  `deploy/rpi/build/build-arm64-bundle.sh`,
  `deploy/yocto/meta-segno/recipes-segno/segno-bundle/segno-bundle.bb`,
  `lib/app/vendored_licenses.dart`, `test/companion/**`, the pubspecs of `REPO` and `PROTO`, the root
  `pubspec.lock`
- **Acceptance criteria:** The certificate survives being written to JSON and read back; an
  appliance build contains `libbssl_dart.so`.
- **Validation:** test tool on `REPO`, `PROTO` and `test/companion`, and an appliance build

### Phase 4: accept connections from raw sockets

- **Status:** Done, PR 2506
- **Scope:** `GuardedServerSocket` over `RawServerSocket`, with `RawSocketAdapter`.
  Still plain HTTP; nothing changes for the app.
- **Files touched:** `SERVER/lib/src/{guarded_server_socket,http_companion_server,companion_server_client}.dart`,
  `SERVER/lib/src/raw_socket_adapter.dart`
- **Acceptance criteria:** All existing server and end-to-end tests pass unchanged; a slow reader
  does not make the console hold a whole take in memory; a download is as fast as before.
- **Validation:** test tool on `SERVER` and `APPREPO`

### Phase 5: TLS on both sides

- **Status:** Done, PR 2515
- **Scope:** The server speaks only TLS, with the handshake's time and rate limits. The app computes
  the id from the certificate and checks it on each call. `consoleId` leaves the messages; protocol
  2. Both sides change in one PR because neither works without the other.
- **Files touched:** `PROTO/lib/src/{protocol,route_bodies,message}.dart` and fixtures,
  `SERVER/lib/src/{http_companion_server,guarded_server_socket,companion_server_client}.dart`,
  `REPO/lib/src/companion_repository.dart`, `LINK/lib/src/{socket_console_link_client,console_address}.dart`
  with the fake, pretend and routing clients, `APPREPO/lib/src/{console_repository,known_consoles}.dart`,
  `APPREPO/test/end_to_end/helpers/both_ends.dart`, `apps/companion/lib/connect/cubit/connect_cubit.dart`,
  the tests that build a `ConsoleAccess`
- **Acceptance criteria:** The end-to-end suite passes over TLS; a wrong certificate gets no request;
  a client that stalls after one byte or after its whole first message is cut; the limits hold for
  open TLS connections; a connection broken during the handshake is tried again.
- **Validation:** test tool on the link packages and `test/companion`

### Phase 6: the code exchange, and the words

- **Status:** Done, PR 2516
- **Scope:** `/pair/start` and `/pair/finish` replace `/pair`. The texts say that the link is
  encrypted.
- **Files touched:** `PROTO/lib/src/route_bodies.dart` and fixtures,
  `SERVER/lib/src/{companion_requests,http_companion_server}.dart`,
  `REPO/lib/src/{pairing_codes,companion_repository}.dart`,
  `LINK/lib/src/socket_console_link_client.dart`, `APPREPO/test/end_to_end/**`, the pubspec of `LINK`
  and `apps/companion/pubspec.lock`, `lib/l10n/arb/app_{en,es}.arb` (`companionExplain`),
  `docs/COMPANION.md`, the READMEs of `REPO` and `SERVER`
- **Acceptance criteria:** The end-to-end suite has a machine in between that takes over `start`,
  only `finish`, or both, and it never gets a token. A screenshot of the console's page with the new
  text is on the PR.
- **Validation:** test tool on the link packages and `test/companion`; screenshots of the page

### Phase 7: the download rate, and the check on the console

- **Status:** Done on 31 December 2026, except the frame times of the console's screen and two
  devices at once. Two copies of about 1 GB through the real app, four loops playing: no dropouts.
  The rate stays at 16 MB/s; the tablet took 8 to 11. Nothing readable in the recorded traffic
- **Scope:** Set `kDownloadBytesPerSecond` from phase 1, install the build on the console, measure
  through the real app, and record the traffic. The owner pairs the tablet once.
- **Files touched:** `SERVER/lib/src/take_downloads.dart`, `docs/COMPANION.md`
- **Acceptance criteria:** Both manual success criteria pass, with the numbers on SEG-324.
- **Validation:** manual, the two manual success criteria

## Order with the other open work

| Work | Files shared with this plan | Order |
|---|---|---|
| PR 2481, pedal board (SEG-349) | None: `apps/companion/lib/{pedals,sounds,common}` | Any time |
| The link for a take's pedals (SEG-349: `feat/take-chains`, `feat/take-pedals-link`) | `PROTO` exports and fixtures; `SERVER` `companion_requests`, `http_companion_server`, `take_downloads`; `REPO` `companion_repository`; every client in `LINK`; `both_ends.dart`; `companion_bridge.dart`; `pubspec.lock` | Before phase 3 |
| Pedals on the Edit page (SEG-349: `feat/edit-track-pedals`, `feat/edit-pedals`) | The parts that touch `LINK` and `both_ends.dart` | Before phase 4, or after phase 6 |
| First iPhone build (SEG-367) | `ios/Runner.xcodeproj`, `android/app/build.gradle.kts`, `docs/COMPANION.md`, `main.yaml`, `apps/companion/packages/discovery_client`; none of the link code | Before phase 5, so that the new library is tried in a real iPhone build |

1. Phases 1 and 2 can start at once, next to all of the above.
2. SEG-349's link parts and SEG-367's first build merge.
3. Phases 3 to 6, one after the other, in one session.
4. Phase 7 on the console by 15 January.

Only one session at a time edits `http_companion_server.dart`, `companion_requests.dart`,
`companion_repository.dart`, `socket_console_link_client.dart` and `both_ends.dart`. If SEG-349's
link parts are not merged by 5 January, phases 3 to 6 go first and SEG-349 rebases: the store date
depends on this work, not on that.

## Dependencies & Risks

- **`boring` is experimental.** Exact version, one package around it. The prototype ran the exchange
  on macOS. Phase 2 proves the certificate and the other systems before anything depends on it.
- **Google Play needs 16 KB alignment** of native libraries. Phase 2 checks `libbssl_dart.so`.
- **Apple asks about encryption** at upload (`ITSAppUsesNonExemptEncryption`). SEG-367 and SEG-368
  answer it with the owner.
- **Google's data safety answer** (SEG-368) may say "encrypted in transit" only after phase 6 is in
  the uploaded build.
- **The console may not keep up.** Phase 1 finds out for the sound before anything is built on it.
  Phase 7 finds out for the screen.

## References

- Android wireless debugging:
  [pairing_auth.cpp](https://android.googlesource.com/platform/packages/modules/adb/+/refs/heads/main/pairing_auth/pairing_auth.cpp),
  [pairing_connection.cpp](https://android.googlesource.com/platform/packages/modules/adb/+/refs/heads/main/pairing_connection/pairing_connection.cpp)
- [RFC 9382, SPAKE2](https://www.rfc-editor.org/rfc/rfc9382), [RFC 9383, SPAKE2+](https://www.rfc-editor.org/rfc/rfc9383)
- [HomeKit communication security](https://support.apple.com/guide/security/sec3a881ccb1/web)
- [Matter commissioning](https://docs.silabs.com/matter/2.7.0/matter-overview-guides/matter-commissioning)
- [Syncthing device ids](https://docs.syncthing.net/dev/device-ids.html)
- [`package:boring`](https://pub.dev/packages/boring)
- First plan: `docs/plan/2026-12-26-feat-companion-app-plan.md`
