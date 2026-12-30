# Segno console board v3 — Pico 2 firmware

The console's pedal firmware: `console_board.ino` on the board's Pico 2 (RP2350,
[`hardware/kicad/console_board.py`](https://github.com/tomassasovsky/segno-hardware/blob/main/hardware/kicad/console_board.py)
in segno-hardware, #1072). A pure thin client, like the pedal it
replaces — it holds no looper state. It sends raw footswitch, encoder and CTRL
events to segno over the link, renders all ten eight-pixel indicator pills from
the state frames segno pushes back, and forwards what the LED ring needs to the
ring carrier's XIAO ([`firmware/ring_board`](../ring_board/README.md)), which
runs the encoder and the ring. segno runs the behavior machine.

| Signal | GPIO | Notes |
|---|---|---|
| Link TX / RX | GP16 / GP17 | UART0 → Pi uart3 (GPIO8/9, `/dev/ttyAMA3`), 115200 8N1 |
| Footswitches | GP2–GP11 | REC/PLAY (GP2), STOP (GP3), UNDO (GP4), MODE (GP5), TRACK1–4 (GP6–GP9), CLEAR (GP10), BANK (GP11). Internal pull-up, active low, 8 ms stable-edge debounce. Firmware 2.9 reads MODE on GP5 again, which is where the built v3 board wires SW_MODE. Firmware 2.4 had moved that read to GP12 after one Pico's GP5 died (#1388) |
| Ring link | GP13 / GP14 | J6 pins 3/4: PIO UART to the ring carrier's XIAO RP2350, 115200 — GP13 drives, GP14 listens. R11/R12 pull both lines up to the Pico's own 3V3, so the link idles high while the Pi is off. Private protocol: `firmware/libraries/SegnoRing/src/ring_link.h` |
| Indicator data | GP18 | via 74AHCT125 → J24 (`PILLS`) pin 2, **80** GRB WS2812 pixels, eight per pill, sent with PIO/DMA |
| CTRL1 / CTRL2 tip | GP27 / GP26 | ADC1 / ADC0. The console's rear jacks are wired to the opposite headers, CTRL 1 to J21 and CTRL 2 to J20, so firmware 2.13 swapped the two jacks' pins (SEG-301). Each tip is a footswitch at the rails, an expression pedal's wiper between them. The first press on a jack the board has not yet classified is held 200 ms (a plug sliding in drags the tip low the same way); once the jack is known to hold a footswitch, edges are debounced at 8 ms and sent at once |
| CTRL1 / CTRL2 ring | GP21 / GP20 | Each jack's ring through 4.7 kΩ (R20/R19). The B switch of a two-switch pedal (a BOSS FS-6's A&B jack) reports as `CTRL n · footswitch B`; its first press on a jack the board has not yet seen a switch on is held 200 ms, so a plug brushing the contact cannot fake it |
| CTRL1 / CTRL2 present | GP22 / GP19 | The Neutrik NJ6FD-V's ring-normal contact through 4.7 kΩ (R22/R21): high only while the jack is empty, **present = low** against the internal pull-down. Read through `console_presence.h`, which keeps the pad's input buffer off between samples (RP2350-E9). An empty jack reports CTRL kind `NONE` and is classified afresh on the next plug |
| SMPS mode | GP23 | Driven high: PWM mode, less ADC ripple |
| Light sensor | GP28 / GP15 | J22 pin 5 (SDA) and pin 4 (SCL), optional: a VEML7700 on an Adafruit 4162 breakout, powered from J22 pin 1 (+3V3) and pin 6 (GND) (SEG-134). See [Light sensor and LED level](#light-sensor-and-led-level) |
| PD trigger I2C | GP0 / GP1 | J23: I2C0, 100 kHz, to the STUSB4500 on the SparkFun PD board (its own pull-ups). Provisioned and renegotiated at boot, read once a second: see [PD trigger](#pd-trigger-firmware-23) |

## The ring carrier

The encoder and its 35-pixel LED ring are on the ring carrier, run by its own
XIAO. Over the ring link the Pico sends a five-byte ring state derived from each
app frame — the activity colour, the master level, and whether the app is live,
the transport active, a loop loaded and the LEDs dimmed — on every frame and every
100 ms otherwise, always right after one of the XIAO's snapshots, while the XIAO is
quiet (firmware 2.12, SEG-273). The XIAO sends cumulative encoder and button counters every
20 ms; the Pico turns them into one `ENCODER` frame per click and one
`ENCODER_BUTTON` frame per edge, exactly what the v2 board sent from its own
pins. A rebooted or silent XIAO replays no turns and releases a held button.
Because the ring never sees pedal-link frames, a pedal-link protocol change
does not need the XIAO reflashed.

### Ring-update bridge (firmware 2.1)

The XIAO has no SWD path, so the Pi updates it through this board (#1342).
`segno-ring-flash` runs after the console flash and before the app, and sends
`RING_BRIDGE` (pedal-link type `0x12`, payload `'R' 'B'`); the app never sends
it. The board then darkens the pills (the startup lights run on), stops its own HELLO and ring state, and
copies every byte between the Pi's UART and the ring's in both directions. It
leaves the bridge on the Pi's `BRIDGE_END` update frame, which it spots in the
Pi's stream (the ring ignores it), or after 5 s without a byte from the Pi,
and carries on as before. The update itself is the ring's; see
[its README](../ring_board/README.md#updates-over-the-console).

### Startup lights (firmware 2.11)

From power-up until the app's first `STATE`, a dim white wave crosses the
pedals from left to right every 2.4 s, and the ring runs a dim white comet
(ring firmware 1.3), so a console that is starting says so (SEG-270). The first
frame mixes into the app's colours over 400 ms. An app that never comes leaves
everything dark after 2 minutes. Clear and Bank light with Undo and Mode, which
they stand behind.

A board that stays powered through a restart has had the app's goodbye and is
dark, so the Pi tells it with `STARTING` (`0x15`): `segno-link-starting` sends
it as the Pi goes down for a restart (`system-shutdown/segno-starting`) and
again from `segno-console-flash` early in the boot. A shutdown sends nothing. An
app that merely goes quiet leaves the panel dark, as before.

### Dimming with the screens (firmware 2.2)

When the console idles and the app dims the screens, the app sets STATE flags
bit 4 (`dimmed`, pedal-link protocol 11, #1349) until the next touch, key,
footswitch or playback wakes them. The board then shows the pills at about
20 % (`ring_link::DIM_LEVEL`, 51/255) and sets the ring state's DIMMED flag,
so ring firmware 1.1 and later dim the ring by the same share.

### PD trigger (firmware 2.3)

The STUSB4500 negotiates the 20 V supply by itself, from the profile in its
NVM, each time it powers up (#1352). `pd_trigger.c` makes that profile the
console's and reports what was negotiated:

- **At boot**, before the link starts, the board reads the NVM. If any profile
  field differs, it erases and programs the NVM with what it read plus the
  profile, then reads it back and compares it. It writes nothing on a trigger that
  already matches, so the NVM is written once per trigger. The profile:
  PDO1 5 V / 0.5 A, PDO2 20 V / 3 A, PDO3 20 V / 5 A, three PDOs,
  `REQ_SRC_CURRENT` (once a PDO matches, request all the current the source
  offers at that voltage), power only above 5 V, no external power, no USB
  comms. Every other NVM field is left as the trigger had it.
- **After every HELLO** it sends `PD_STATUS` (protocol 12): the profile state
  (not read, matches, written, write failed) and the live contract from the
  chip's RDO and negotiated-voltage register.

- **Then, at 20 V, it takes the rest of the offer** (firmware 2.14, SEG-136).
  The chip reads its NVM only at power-up, so a contract from before the
  profile (the shipped 20 V / 1 A, or PDO2's 3 A) stays until the trigger
  loses power. `pd_trigger_renegotiate` does not wait for that: when the
  contract is at 20 V and takes less than the source offers, it loads the
  profile into the chip's live PDO registers (`DPM_PDO_NUMB` 0x70,
  `DPM_SNK_PDO1..3` 0x85-0x90) and sends a USB PD soft reset (0x0D to
  `TX_HEADER_LOW` 0x51, then 0x26 to `PD_COMMAND_CTRL` 0x1A; ST's UM2650,
  1.3-1.5). The chip negotiates again from those registers, at the same
  20 V. `REQ_SRC_CURRENT` has no live register, so PDO3 asks for the offer
  itself: 20 V at the RDO's maximum operating current, up to 5 A. The board
  waits up to a second for the new contract before the link starts.
  It does this only on the boot that wrote the NVM: the chip reloads its live
  PDOs from NVM at every power-up, so a soft reset on every boot could
  restart the console in a loop behind a source that answers with a hard
  reset. A mismatch contract is left alone. A board provisioned by firmware
  2.3 to 2.13 with a short contract still needs one power cycle.

A source that answers the soft reset with a hard reset drops VBUS, and the
console restarts once; the chip then powers up on the new NVM and takes the
offer. When the contract still takes less than the source offers, the app
asks for a power cycle: a banner on the stage, and a line on the Safe to
switch off face.

A trigger that does not answer is asked again every tenth `HELLO`, and is
provisioned when it does (J23 seated after boot). The write is ST's full-erase
sequence, the one SparkFun's library proved: all five sectors erased and
programmed back. A power cut in that second can leave a trigger that no longer
powers the console;
[`hardware/console/stusb4500_pdo`](https://github.com/tomassasovsky/segno-hardware/tree/main/hardware/console/stusb4500_pdo)
in segno-hardware reprograms it from an Arduino UNO.

`firmware/test/test_pd_trigger.cpp` runs the driver against a simulated
STUSB4500, NVM controller included (`firmware/test/stusb4500_sim.h`).

### Light sensor and LED level

An optional light sensor on J22 lets the app set the LED brightness from the
room (#1564, SEG-134): a Vishay VEML7700 on an Adafruit 4162 breakout. The
wiring is in segno-hardware's `hardware/segno_wiring.md`.

- **Bus.** SDA is GP28 (J22 pin 5) and SCL is GP15 (pin 4). They belong to
  different I2C controllers of the RP2350, so `veml7700.c` runs the bus in
  software, at 100 kHz at most. It drives a line low or releases it and never
  drives it high. A read takes about 1 ms, eight times a second.
- **Reading.** The sensor stays at gain 1 and 100 ms: 0.07 to 4400 lux in one
  range. 100 ms is a whole number of flicker cycles on 50 Hz and 60 Hz mains.
  `ambient_light.c` averages each second and keeps the median of the last five,
  so a hand, a shadow or a strobe hit shorter than about two seconds never
  reaches the level, then averages that with a time constant of about 3 s. The
  reported level moves only when the average has moved a quarter of a doubling
  (about 19 %) from it, so light that hovers does not make the LEDs step back
  and forth. A real change lands in about 5 to 10 s.
- **Units.** `AMBIENT` carries `2^(level / 16) / 16` lux: 0 for 1/16 lux or
  less, 64 for 1 lux, 255 for 3900 lux or more. The sensor is calibrated at
  the factory, so no console is calibrated on its own. It sits behind the
  plate's white diffuser and sees less light than the room has; the app's
  curve is set for that.
- **No sensor.** With nothing on J22 no address is acknowledged, and a line
  shorted to ground is never a free bus. After about a second without an
  answer the board sends `AMBIENT` with sensor 0, and the app offers no
  automatic brightness. A sensor plugged in, or one that lost its power, is
  set up again on the next read.
- **No blanking.** The pills stay lit while the board reads. The sensor looks
  straight up through the plate, and every pill, the ring and both screens are
  flush with or below the plate, at least 76 mm away, so the console's own
  light reaches it only by reflection. The median, the slow average and the
  hysteresis take that up. If a bench shows the console's light moving the
  reading by more than the hysteresis, a read can blank the pills.

`LED_LEVEL` (`0x14`) is the app's answer: how bright the pills and the ring
are, 1..255 of full. The board scales every pill pixel by it, together with
the idle dim as one factor (`ring_link::outputLevel`),
rounding each pixel once so its hue holds: a lit pixel keeps its strongest
channel at 1 at least, and weak channels drop out rather than rising to match
it. It fades to a new level at 3 steps per 20 ms render (the whole range in
about 1.7 s), except while no frame is showing, when it takes the level at
once: the app sends the level before the `STATE` that answers a hello, so a
reconnect never lights full and fades down. The board sends the level to the
ring carrier as the ring link's `LEVEL` just before every ring state. Without a
`LED_LEVEL`, and again when the app's frames stop, it is 255: exactly what
firmware 2.6 showed. Both messages are optional (still protocol 12):
firmware 2.6 drops `LED_LEVEL` and an older app drops `AMBIENT`, each at the
type byte, cleanly even when a payload byte is the sync byte.

## Physical rendering and source boundary

Firmware 2.0 is the v3 board on public UART protocol 10, unchanged from
firmware 1.14 (the v2 board, which rendered the ring itself on GP12 and read
the encoder on GP13–15). Update this firmware and its matching app together;
no downgrade or compatibility format is emitted.

The fitted chain order is Track4, Track3, Track2, Track1, Mode, Undo, Stop,
Record/Play, Clear, Bank. The first eight groups enter from the right;
Clear/Bank enter from the left. Button IDs on the wire keep their existing
Record/Play, Stop, Undo, Mode, Track1–4, Clear, Bank order.

The app supplies every pill's active bit and RGB hue. Inactive means dark;
local switch contact, legacy track colors and mode do not override that fact.
A white pill shows the diffused curve: center weights
38/92/201/255/255/201/92/38 and color gamma, with the two centre LEDs at full
brightness (`PILL_PEAK` 255 since firmware 2.15, SEG-115; the owner's call of
2026-08-28; it was 191 before). What it draws is every lit pill's budget
(`PILL_BUDGET`, firmware 2.16, SEG-115): a colour that uses fewer channels
lights its end LEDs brighter, and red, green or blue alone lights all eight
fully, about 1.7 times the light of the curve. Since firmware 2.18 it does so
only in bright light: at 8 lux or less at the light sensor every colour shows
the soft curve, at 32 lux or more it is as even as its budget allows, and in
between it is part way (`pillEvenShareAt`). A change fades like the LED level.
Without a sensor the pills stay even. The pills have no total-current limit
(firmware 2.8, #1957): an earlier budget of 6000 channel units dimmed every
pill when a pressed switch lit white, so each press flickered the rest. All
ten pills white on the curve is about 2.76 A on the 20 mA/channel model
(2.07 A at the old peak 191), inside the 20 AWG pill feed and the BUCK_AUX
budget in segno-hardware's `segno_wiring.md`. Never drive the pills flat at
255: ten white pills would draw about 4.8 A. The app's LED level (#1564) and
the idle dim (#1349) scale everything below this ceiling. NeoPixelBus
PIO/DMA preserves interrupts during the 80-pixel transfer. Forced refresh,
goodbye and stale-link darkening cover the whole chain. RGB black is a valid
deliberately dark hue.

**Song queue (#1077, #1323).** While a Song or Band section waits for the
sounding one's end, STATE byte 51 names the footswitch whose pill shows it and
byte 52 how much of the wait has played (0..254 of 255). The board fills that
pill left to right in the hue and activity the app gave it. Since firmware
2.5, every filled pixel has one level (`pillFillLevel`:
the mean of that colour's levels, 147 for white or in low light, 255 for red, green
or blue alone in bright light, so a fully filled queued pill has the same total brightness as the lit
one) with no centre curve, and the leading pixel fills partially so the edge moves
smoothly. Nothing local advances the fill, and a queue never lights the whole
pill. The engine ends the wait by starting the section, and the next frame
carries no queue. A pill that leaves the queue and stays lit blends from its
last fill to the diffused curve over 300 ms; one that goes dark does so at
once. The board keeps no Song or bank logic: it reacts only to the queued
button the app sends. The wire is unchanged
([plan](../../docs/plan/2026-10-13-fix-song-band-one-section-plan.md)).

**Clear-track hold (#1534, firmware 2.6).** While a hold that clears a
track is pending (the Track Hold set to Clear track, or a Custom pedal whose
Hold is Clear or Clear all), the app sends `CLEAR_HOLD` (`0x13`) every 20 ms
with the held footswitch and how much of the long-press threshold has run
(0..254). A Clear track hold sends nothing for its first 350 ms (#1652): the
fill starts after that pause and runs the whole threshold, so the clear fires
350 ms later than other holds, with no firmware change. The board draws red
from both ends of that pill toward the centre over whatever the pill shows,
at red's fill level (147 in low light, 255 in bright light), with the leading pixel on
each side partly filled so the edges move smoothly. While the fill runs, the app colours the held pill with its own
state (green playing, red recording) instead of the pressed colour. On a pill
the app shows red (a recording track, or any state it colours red), the pill's own red drops to about a third
(`PILL_CLEAR_UNDER_RED`, 85 of 255) and the fill is drawn at full
brightness (`PILL_PEAK`, 255) over it, so it stays three times the pill's own red. That
fill is one channel, so a fully covered red pill draws less than a white pill
on the curve. A hold released early or cancelled (or one that can no
longer fire) gets a message with no footswitch, and the pill shows its normal
state again at once. A fill that no message refreshes for 500 ms is dropped
and forgotten, so a lost message cannot leave a pill red; a pill the app does
not light never fills, and goodbye and a lost link end the fill.

When the hold fires and the clear is accepted, the app sends 255 once (a
refused clear sends none). The board confirms the clear on its own clock,
on a pill it lights at that moment, each pill independently: the full red pill flashes
`PILL_CLEAR_FLASHES` (3) times, `PILL_CLEAR_FLASH_MS` (120 ms) on and as long
dark, about 0.7 s, and then shows what `STATE` says (the empty-track state).
The app's no-footswitch message, later `STATE` frames and the 500 ms stale
time do not cut the flash short; a new hold on that pill takes it over, and
goodbye and a lost link end it.

`CLEAR_HOLD` does not change the protocol version (still 12). Firmware 2.5 and
older reject the unknown type at its type byte and keep rendering `STATE`, so
an older board shows no fill and nothing wrong; a protocol bump would instead
make the app refuse those boards altogether. The two-byte payload keeps the
rejection clean: a progress byte equal to the sync byte has only the checksum
behind it, so the next frame starts in the type or length slot and is parsed.

No physical deployment or electrical/optical validation is implied by the host
tests or a successful Arduino compile.

## Wire format: the pedal link

`pedal_link.h` / `pedal_link.c` is the whole protocol, plain C99, and it is
mirrored byte for byte by `PedalLinkCodec` in `packages/pedal_repository`. Every
message is one frame: `A5 <type> <len> <payload> <xor>`, where `xor` covers
type, length and payload. Plain 8-bit bytes — no MIDI, no 7-bit packing, no
version byte on the state frame; `HELLO` carries the protocol version so a
mismatched build shows up in segno's log and cannot exchange control/state.
STATE bytes 0–18 retain their current meanings; bytes 19–48 hold ten RGB
triples, bytes 49–50 hold the physical activity mask (bits 10–15 must be
zero), and bytes 51–52 the Song queue: the queued footswitch + 1 (0 none) and
its progress 0..254 (0 without one). The parser accepts exactly 53 bytes and preserves the last good frame
on malformed input. Logical track LEDs remain snapshot facts; they do not
compete with the ten-button mask for physical output.

| Type | Direction | Payload |
|---|---|---|
| `0x01 BUTTON` | board → segno | `button (0–9), pressed (0/1)` |
| `0x02 ENCODER` | board → segno | `int8 detents` (positive = clockwise) |
| `0x03 HELLO` | board → segno | `protocol, fw major, fw minor` — at boot and once a second; segno counts the board as connected while these keep coming |
| `0x04 CTRL` | board → segno | `jack, contact, kind, value` (unchanged four bytes) |
| `0x05 ENCODER_BUTTON` | board → segno | `pressed (0/1)` — the encoder's push switch, one message per debounced edge (protocol 9) |
| `0x06 PD_STATUS` | board → segno | `profile, mismatch, mV (LE16), mA (LE16), source max mA (LE16)` — after every `HELLO` (protocol 12) |
| `0x07 AMBIENT` | board → segno | `sensor (0 none, 1 reading), level` — the light, `2^(level / 16) / 16` lux; after every `HELLO`; optional, firmware 2.10 (SEG-134) |
| `0x10 STATE` | segno → board | 53 bytes: flags, mode, looper mode, global colour, bank, selected track, 8 track LEDs, loop length µs (LE32), master gain, ten RGB triples, active mask (LE16), queued switch, queue progress — see `pedal_link.h` |
| `0x13 CLEAR_HOLD` | segno → board | `button + 1 (0 none), progress 0..255` — every 20 ms while a clear-track hold runs (0..254), 255 once when it fires (the board flashes the pill); optional, firmware 2.6 (#1534) |
| `0x14 LED_LEVEL` | segno → board | `level 1..255` of full brightness, for the pills and the ring — when it changes and, once the app has set one, before the `STATE` that answers each `HELLO`; optional, firmware 2.7 (#1564) |
| `0x15 STARTING` | Pi → board | `'S' 'T'` — the Pi is starting: show the startup lights until the first `STATE`; optional, firmware 2.11 (SEG-270) |

segno answers every compatible `HELLO` with its current `STATE`, so a board that just
(re)connected is current within a second; the board goes dark if no `STATE`
arrives for `PEDAL_LINK_FRAME_TIMEOUT_MS` (5 s) and on the goodbye flag, and
segno reads the board as disconnected after three silent hello intervals. Both
cadences live in `pedal_link.h`; the package's header test pins them. Frames the parser drops (bad type,
length or checksum) are counted on both ends; segno logs the count.

**Contract test.** `packages/pedal_repository` generates golden frames
(`test/fixtures/*.bin`) from the Dart codec; `firmware/test/run_tests.sh` decodes
and re-encodes every one with this C unit. Run it after touching either side:

```sh
bash firmware/test/run_tests.sh
# after changing the golden frames:
(cd packages/pedal_repository && flutter test tool/generate_golden_fixtures.dart)
```

## Build

Needs `arduino-cli`, the arduino-pico core (`rp2040:rp2040`, RP2350 support) and
`Adafruit NeoPixel@1.15.5` and `NeoPixelBus by Makuna@2.8.4`.

```sh
arduino-cli core install rp2040:rp2040 --additional-urls https://github.com/earlephilhower/arduino-pico/releases/download/global/package_rp2040_index.json
arduino-cli lib install "Adafruit NeoPixel@1.15.5" "NeoPixelBus by Makuna@2.8.4"
arduino-cli compile --libraries firmware/libraries --fqbn rp2040:rp2040:rpipico2 firmware/console_board --output-dir firmware/console_board/build
```

`build/console_board.ino.elf` is what OpenOCD flashes; `.uf2` is for BOOTSEL drag-and-drop
if the module's USB is ever reachable (it is not, once the board is in the console).

## Flashing

The appliance does it. The image carries this firmware, an OpenOCD built for
the one adapter that reaches the board (`segno-openocd`), and a marker naming
the firmware version and link protocol the app expects; a oneshot before
`segno.service` listens for the board's `HELLO` and reprograms it over SWD only
when it is not already running what shipped (#989). So the two halves of a
build cannot ship out of step, and a board is repaired by a reboot rather than
by a laptop.

The board routes the Pi's GPIO24 (SWCLK, ribbon pin 18) and GPIO25 (SWDIO, pin
22) straight to the module's debug pads, so the Pi is the programmer. SWDIO
needs a pull-up the Pi firmware does not apply by default — `gpio=25=pu` in
`config.txt`, which the image sets.

To flash by hand during bring-up, on the unit:

```sh
segno-openocd -f /usr/lib/segno/console-board/pi5-swd.cfg \
  -c "program /usr/lib/segno/console-board/console_board.elf verify reset exit"
```

Point `program` at your own build to try a change; the next boot puts the
shipped firmware back, which is the intended behaviour — the image is the
source of truth for what the board runs.

## Firmware versions

The oneshot compares versions, not images: a board that reports the version
in the image's marker is left alone. So **every change to what the board runs
raises `FW_MAJOR` or `FW_MINOR` in `console_board.ino`**, with a line in the
history comment above them. A change without one ships in the image and never
reaches a board already on that version: #1967 changed the pills under 2.7,
build .289 logged "board runs firmware 2.7 on link protocol 12; nothing to
do", and the fix reached the board only with 2.8 (#1968). The ring carrier
works the same way ([its README](../ring_board/README.md#build)).

CI enforces it (#1969). `tool/check_firmware_version_bump.dart` runs in the
`analyze` job on every pull request, against the target branch, and on every
push to master, against where master was before the push:

| Changed | Raises |
|---|---|
| `firmware/console_board/**` | the console board |
| `firmware/ring_board/**` | the ring carrier (`FW_MAJOR`/`FW_MINOR` in `ring_board.ino`) |
| `firmware/libraries/**` (SegnoRing, compiled into both) | both |

The version must go up; a lower one fails as well. Not counted as a change:

- Markdown files;
- `firmware/console_board/pi5-swd.cfg`, since the image ships the Yocto
  recipe's copy;
- an edit to a `.c`, `.cpp`, `.h` or `.ino` file that changes only comments,
  indentation, spaces inside a line or blank lines. The check compares the
  code with comments removed and each line's whitespace collapsed, so moving
  code to another line still counts.

Everything else counts, a new, deleted or renamed file included, as do
`seal.py` and `partition_table.json` for the ring. The tests that build
against the firmware live in `firmware/test/`, outside the boards, so a
change to them alone needs no bump.

The check reads only `firmware/`. A change to the Arduino core or LED library
versions the images are compiled with (`appliance-release.yml`, and the
`console-firmware` job's cache key) rebuilds both images too, so raise both
boards' versions by hand in that PR. Run the check before pushing:

```sh
dart run tool/check_firmware_version_bump.dart "$(git merge-base origin/master HEAD)"
```

## Talk to it from the Pi

With `dtoverlay=uart3-pi5` in place the link is `/dev/ttyAMA3` and segno opens it
itself (`UartPedalLink` in `packages/pedal_repository`). For a bench check
without the app, watch the hellos arrive:

```sh
stty -F /dev/ttyAMA3 115200 raw -echo
od -An -tx1 -w7 -v /dev/ttyAMA3    # a5 03 03 0c 02 12 1c (HELLO, protocol 12, fw 2.18), once a second
```

## Bring-up record

**2026-09-03, first unit.** Flashed over SWD from the appliance image (kernel 6.18,
RP1 = `gpiochip0`); OpenOCD found both Cortex-M33 cores, programmed and verified
the ELF, and the board came up on `/dev/ttyAMA3` at the first try. Verified on the
bench: all ten footswitches (clean DOWN/UP, correct order), encoder button, encoder
rotation (one message per detent, sign fixed so clockwise counts up), Ring 24 lap
in three colours and solid fill via J6, CTRL1/CTRL2 reading full scale through their
pull-ups with nothing plugged in — all with the bring-up text console this
firmware started as. Not yet exercised: indicator chain on J7 (no pucks
fitted), MIDI in/out (Pi side), CTRL jacks with a pedal, and the pedal-link
firmware itself against the app.
