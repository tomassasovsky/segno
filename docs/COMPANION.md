# The companion app

An app for tablets and phones that controls a Segno console over Wi-Fi. It
mixes, plays pads, changes the effects and their order, shows the words of a
song, plans a set, and copies recordings to listen to and edit. It runs on
Android and on iOS.

The console keeps playing on its own. If the app closes or the Wi-Fi drops,
the loops go on.

- [What you need](#what-you-need)
- [Install it on an Android device](#install-it-on-an-android-device)
- [Build it for Android](#build-it-for-android)
- [Build it for iOS](#build-it-for-ios)
- [Pair it with a console](#pair-it-with-a-console)
- [Try it without a console](#try-it-without-a-console)
- [When it does not connect](#when-it-does-not-connect)
- [How the code is laid out](#how-the-code-is-laid-out)
- [Tests and screenshots](#tests-and-screenshots)
- [Limits of this version](#limits-of-this-version)
- [Checks still to do on the hardware](#checks-still-to-do-on-the-hardware)

The plan, with the reasons for each choice, is
`docs/plan/2026-12-26-feat-companion-app-plan.md`.

## What you need

- A console whose software includes **Phones and tablets**. Look for it in
  Setup, Network. If it is not there, update the console first.
- An Android or iOS device on the same network as the console.
- To build the app yourself: Flutter 3.50. For Android also the Android SDK with
  its NDK, and Java 17. For iOS a Mac with Xcode, and a device on iOS 15 or later.

There is no store version. You install the Android app from a file, and you
build the iOS app yourself.
[COMPANION_STORES.md](COMPANION_STORES.md) says how to make one.

## Install it on an Android device

CI builds the app when a change touches it. Take the file from there:

1. Open the repository's **Actions** page on GitHub and choose a green run of
   the `segno` workflow that has a `companion-apk` artifact. A run that did not
   touch the app has none.
2. Download the artifact and unpack it. With the GitHub command line:

   ```sh
   gh run download <run id> -n companion-apk
   ```

3. Put it on the device in one of two ways.
   - **By cable.** Turn on USB debugging on the device, connect it, and run:

     ```sh
     adb install -r app-production-release.apk
     ```

   - **Without a cable.** Copy the file to the device and open it there.
     Android asks to allow installs from the app you opened it with. Allow it.

A newer file installs over an older one and keeps its songs and its pairing.
All of them are signed with the same
[public test key](../apps/companion/android/public-test-key/README.md). Anyone
can sign with that key, so only install files you took from this repository.

## Build it for Android

From the repository root:

```sh
cd apps/companion
flutter pub get
flutter build apk --release --flavor production -t lib/main_production.dart
adb install -r build/app/outputs/flutter-apk/app-production-release.apk
```

To work on it, run the development flavor on a connected device. It is called
"[DEV] Segno" and installs beside the other one:

```sh
flutter run --flavor development -t lib/main_development.dart
```

## Build it for iOS

You need a Mac with Xcode, and the iOS platform in it: Xcode, **Settings**,
**Components**. Without it Xcode offers no device and no simulator, and
`flutter build ios` says "No Xcode build settings have been found".

The app has run in the simulator, but not on a device yet.

1. Get the packages:

   ```sh
   cd apps/companion
   flutter pub get
   ```

2. Open `ios/Runner.xcworkspace` in Xcode. Select the **Runner** target, then
   **Signing & Capabilities**, and choose your own team. If Xcode says that the
   bundle identifier is taken, change it to one of yours.
3. Connect the device, trust the Mac on it, and turn on Developer Mode when iOS
   asks.
4. Run it:

   ```sh
   flutter run --release --flavor production -t lib/main_production.dart
   ```

5. The first time, iOS asks whether Segno may find devices on the local
   network. Allow it. Without it the app finds no console. You can change it
   later in Settings, Privacy & Security, Local Network.

An app signed with a free Apple account stops opening after seven days. Run
step 4 again to renew it.

## Pair it with a console

Both have to be on the same network.

1. On the console, open **Setup**, **Network**, **Phones and tablets**.
2. Turn on **Let phones and tablets connect**. It is off until you do.
3. The page shows a QR code, and below it an address and six digits. Leave it
   open: there is a code only while the page is open, and it changes every two
   minutes.
4. In the app, tap **Find my Segno**, then **Scan the code**. The first time,
   allow the camera.
5. Point the camera at the QR code. The app connects by itself, and the console
   shows that the device connected.

Without a camera, tap your console in the list and type the six digits. If it is
not in the list, type the address the console shows, or `segno.local`, and tap
**Connect**. The app uses port 7346. You do not type it.

The device stays paired. Next time it connects by itself. Up to four devices
can be connected at once.

To remove one, tap **Forget** beside it on the same page of the console. It
disconnects at once and needs a new code to come back.

The code keeps strangers out, and everything sent between the console and the
device is encrypted. Others on the network can still see that a console is there,
and when it sends something.

## Try it without a console

In the app, tap **Find my Segno**, then **Try it without a console**. The app
plays the part of the console itself, with a song, eight tracks and three
takes. You can try every page. You hear no mix, and no real Segno changes. The
app says "Not a real Segno" while this is on. **Leave the try-out** ends it.

## When it does not connect

| What you see | What to do |
|---|---|
| The console is not in the list | Type its address. The console only announces itself once it runs a full image that includes the announcement. Some networks hide devices from each other. |
| "Nothing answers there" | Check that the console is on and that both are on the same network. A guest network often keeps devices apart. |
| "That Segno lets no phone in" | Turn on the switch from step 2 above. |
| "That code is over" | Scan the code the console shows now. It changes every two minutes. |
| "Another Segno answers there" | The address in the code belongs to another console now. Close and open Phones and tablets on yours, and scan again. |
| "Segno may not use the camera" | Allow the camera in the device's settings, or type the six digits. |
| "Segno shows no code now" | Open Phones and tablets on the console and leave it open. |
| "Segno needs an update" or "This app needs an update" | The two are too far apart. Update the one it names. |
| "Four devices are connected" | Close the app on one of them. |

## How the code is laid out

Both sides share one contract. Everything else is on one side only.

| Where | What it holds |
|---|---|
| `packages/companion_protocol/` | The contract: messages, state keys, limits and the port. Pure Dart. |
| `packages/companion_server_client/` | The console's server: the socket, pairing and downloads. |
| `packages/companion_repository/` | The console's side of it: the paired devices, the codes and the settings. |
| `packages/pedal_art/` | The pedals drawn in code. The console and the app both use it. |
| `lib/companion/` | What the console's app does with a message, and the Phones and tablets page. |
| `apps/companion/` | The app. |

In `apps/companion/`, `lib/` has one folder for each page, and `packages/` has:

| Package | What it does |
|---|---|
| `companion_ui` | Colours, type, buttons, faders and icons |
| `console_link_client` | The socket to the console, and the pretend console |
| `discovery_client` | Finds consoles on the network |
| `token_store_client` | Keeps the pairing in the device's keychain |
| `document_store_client` | Keeps songs, stars and edits as files |
| `screen_client`, `screen_repository` | Keep the screen on |
| `share_client` | Opens the device's share sheet |
| `take_player_client` | Plays a take on the device |
| `console_repository` | The console as the app knows it |
| `songs_repository` | Songs, parts, words and the set |
| `takes_repository` | The takes, their stars and their downloads |
| `edit_repository` | Reads the loops of a take, edits it and writes the result |

Pages read cubits, cubits call repositories, and repositories call clients.
`lib/app/run_companion.dart` is the only file that builds the clients.

Nothing under `apps/companion/` may depend on `segno_engine`. It does not build
for phones, and CI checks this.

## Tests and screenshots

The tests need clang: they build the audio player. From the repository root,
this runs the tests of the app's packages:

```sh
bash tool/run_companion_tests.sh
```

The app's own tests run in `apps/companion`:

```sh
flutter test --exclude-tags screenshots
```

This renders every page as a PNG in `test/screenshots/goldens/`, which is not
committed. The same command in `packages/companion_ui` renders its gallery.

```sh
flutter test --tags screenshots --update-goldens test/screenshots
```

CI uploads both sets as the `companion-screenshots` artifact.

## Limits of this version

**Connection**

- It works over the network only, not over a USB cable.
- There is no web version.

**Playing**

- Pads sound when the hit arrives. They do not snap to the beat, and there are
  no drum patterns, fills or rolls.
- You cannot start a recording from the app, solo a track or set the output
  levels.

**Sounds**

- To put a pedal in another place, hold it until it lifts, then drag it. One
  moves at a time, also out of a rack, as on the console.

**Takes and Edit**

- A take downloads whole, and an hour-long one is several GB. The app shows the
  size first.
- The app cannot rename or delete a take on the console, and it cannot delete a
  downloaded take from the device. To free the space on Android, clear
  the app's data. That also deletes its songs and its pairing.
- In Edit, touch a track and then Pedals to change the pedals it was recorded
  with. Segno makes the new sound, so the device has to be connected to the one
  that made the take. It waits while Segno records. The old sound plays until
  the new one is there.
- The pedals of a track that was played live cannot be changed.
- The parts of a take are read from its log. They can be wrong on a take it was
  not tried with. Check the beat first: a card in Edit offers it.
- A take without a shared loop gets a time ruler, trim and balance instead.
- The tracks of a take hold its loops as they were recorded. Quantize is heard
  in the mix, but not in Edit or the balance.
- On a phone, Send is on the Takes page and not in Edit.

**On the device**

- Songs, words and stars stay on the device that made them. Two devices do not
  share them, and the console does not have them.
- On iOS a downloaded take is part of the device's backup.
- No Spanish speaker has checked the Spanish.

## Checks still to do on the hardware

These are the checks to do on a real device and a real console, in this order.
The tests use a scripted one. Done so far, on 31 December 2026 with an Android
tablet: pairing, and copies of about 1 GB while four loops played at 32 frames.
There were no dropouts (`xruns`) and 5 and 0 late callbacks, so
`kDownloadBytesPerSecond` stays at 16 MB/s; the tablet took 8 to 11. The numbers
are on SEG-324.

1. **Install and pair.** Follow this page from the top on an Android tablet.
2. **Delay.** Tap the connection in the corner: it shows the usual delay there
   and back and the slowest of the last half minute. Note both on 5 GHz, near
   the console and at stage distance. Under 15 ms is expected. Then play
   the pads. Do they feel right?
3. **Sound.** Use eight loops, effects on six chains and a buffer of 32 frames.
   Read the callback counters (`le_cb_timing`) for five minutes in each of
   these states: switched off; two devices on Mix; a finger moving a fader; a
   download of 400 MB; opening Takes. The count of late callbacks must not
   grow. If the download adds any, lower `kDownloadBytesPerSecond` in
   `packages/companion_server_client/lib/src/take_downloads.dart` until it does
   not, and write the number down.
   `packages/companion_server_client/tool/link_load.dart` makes such traffic
   without the app, plain and encrypted. Compile it for the console with
   `dart compile exe --target-os=linux --target-arch=arm64`, run `serve` there
   and `get` or `connect` on a computer.
4. **A take during a download.** Start a download, then arm a take. The
   download stops, and the take has no gaps (`overrun_count` is 0).
5. **Wi-Fi off in the middle of a set.** The loops go on. The pages dim within
   3 seconds. "Segno is off" comes after about 11 seconds. The words stay. All
   of it comes back by itself with the right values.
6. **Two hands on one thing.** Move one fader from two devices. Sweep a track
   with an expression pedal while a finger moves another. Let the tablet sleep
   for ten minutes, then hit a pad.
7. **Songs.** Go to the next song with a take armed: the app asks, and names
   the recording. Mute a track by hand, press Stop, then Play: it stays muted.
8. **Coming and going.** Restart the console while a device is connected. Turn
   the switch off while it is connected. Forget it.
9. **A real take.** Are the loops found and the bars right? Does the edit sound
   like the mix? How long does the console need to prepare the tracks? Then an
   hour-long one: how long and how much space does the download take?
10. **Other pedals on a recorded track.** Switch a pedal off in Edit while the
    song plays. How long until it is heard? Does the console play on without
    late callbacks while it makes the sound?
11. **Speed on the tablet.** In Edit, sound starts within 100 ms of the tap on
    Play. The Harmonizer's knobs scroll at 60 frames a second.
