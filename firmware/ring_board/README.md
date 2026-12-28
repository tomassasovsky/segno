<!-- cspell:words Seeed CCITT BOOTSEL TBYB picotool bootrom -->
# Segno ring carrier — XIAO RP2350 firmware

`ring_board.ino` runs the ring carrier's XIAO RP2350
([`hardware/kicad/ring_board.py`](https://github.com/tomassasovsky/segno-hardware/blob/main/hardware/kicad/ring_board.py)
in segno-hardware, #987): the Same Sky ACZ11 encoder and the 35-pixel console strip ring (#1090).
It renders a five-byte ring state the console board's Pico sends over the
private ring link and reports cumulative encoder and button counters back. It
never sees the app's pedal-link frames, so a pedal-link protocol change does
not need it reflashed.

| Function | XIAO pad | RP2350 GPIO |
| --- | --- | --- |
| Ring data, through the 74AHCT125 to J2 pin 3 | D0 | GP26 |
| Encoder A | D1 | GP27 |
| Encoder B | D2 | GP28 |
| Encoder switch | D3 | GP5 |
| Receive from console GP13 (J1 pin 3) | D9 | GP4 |
| Transmit to console GP14 (J1 pin 4) | D10 | GP3 |

## Ring link

`firmware/libraries/SegnoRing/src/ring_link.h`, shared with the console: SLIP
framing, CRC-16/CCITT-FALSE, version 3, PIO UART at 115200 8N1.

- **STATE**, console to ring, on every app frame and every 100 ms: the activity
  colour (RGB, black when none), the master level, and five flags — LIVE (the
  app is connected), ACTIVE (the transport is doing something), LOADED (a
  loop exists) and DIMMED (the console idled and the screens dimmed, #1349), and STARTING, without LIVE, before the app's first frame (SEG-270). The ring goes dark if no valid STATE arrives for 500 ms.
- **LEVEL**, console to ring, just before every STATE (#1564): the console's
  LED brightness, one byte, 1..255 of full. It is its own type so the version
  stays 3: firmware 1.1 and older drop it as an unknown type and stay at full
  brightness. Because it comes first, a ring coming back to life renders its
  first live state at the right level; the ring goes back to full when its
  state goes stale.
- **INPUT_STATE**, ring to console, every 20 ms: a boot nonce, the cumulative
  detent count and the cumulative button edge count (odd means pressed).
  Snapshots recover dropped short presses as well as missing clicks; the
  console turns them into the pedal link's `ENCODER` and `ENCODER_BUTTON`
  frames. None is sent while an update arrives (firmware 1.4).

**The two data wires must not run together** (SEG-273). Twisted or tied side by
side, each picks up the other's signal: on the owner's console no 1 KB update
chunk reached the ring, and the ring went dark now and then. With the same wires
kept apart every message arrived. So route them a few centimetres apart, or
twist each one with a ground wire of its own, never with the other. As a second
measure the console (firmware 2.12) sends in the 18 ms after a snapshot, while
the ring is quiet, and the ring sends no snapshots during an update.

## Rendering

The approved console ring behaviour, now on this board:

- **Comet** in the activity colour while the transport is active, one turn every
  900 ms (1100 before firmware 1.6; the owner's choice on the console,
  2026-12-28). The owner-approved 40-pixel sustained-fade duty profile is resampled
  to the same angles on 35 pixels and scaled so its two-pixel lead is at
  `RING_CEILING` (it was approved with its lead at 192), with the last quarter
  dark. Only the hue gets gamma.
- **Frozen comet** in its last colour when stopped with a loop loaded.
- **Breathe** green up to `RING_CEILING` when live and idle; it never reaches
  black.
- **Gain arc** in the activity colour (or green), at `RING_CEILING`, for 900 ms
  whenever the master level changes between two live states.
- **`RING_CEILING`** (firmware 1.5, SEG-115) is the brightest duty of all three:
  the breathe's and the arc's peak, 96 before, and the comet's lead, 192 before.
  255 is the owner's choice on the console (2026-12-28).
- **No total current limit** (firmware 1.5, SEG-115). The earlier channel
  budget, 35 × 3 × 96 = 10,080, is gone. A full-white ring draws about 2.3 A,
  through the ring trunk in segno-hardware's `hardware/segno_wiring.md`.
  Install this firmware only on a console with that trunk: on the old J6 feed a
  full-white ring measured 4.80 V at ring J1, 0.3 V above the 74AHCT125's floor.
- **LED level** (firmware 1.2, #1564): every push is scaled by LEVEL, at once
  on a still frame. At 255 nothing changes.
- **Starting** (firmware 1.3, SEG-270): a white comet with its lead at 96, one
  turn every 2.4 s, while the console sends STARTING without LIVE. The Pi may be
  reflashing the console meanwhile, so it lasts 20 s without a state. It mixes
  into what follows over 400 ms and ignores the LED level.
- **Dimmed**: while DIMMED is set, every push drops to about 20 % (51/255),
  whatever the view, and at once on a still frame. The level and
  the dim are one factor (`ring_link::outputLevel`), and each pixel is rounded
  once (`scalePixel`) so its hue holds; a lit pixel keeps its strongest channel
  at 1 at least, so the dimmed breathe never reaches black. LED output is PIO/DMA (NeoPixelBus), so the link and
  encoder interrupts keep running during a push.

## Encoder

ACZ11BR1E-20FD1-20C, 20 detents: clockwise is `11 → 01 → 00 → 10 → 11` with A as
the high bit, viewed from the shaft. Each complete cycle counts one click; reverse
transitions from contact bounce cancel their forward steps and an invalid two-bit
jump resets the cycle. The push switch is debounced for 8 ms.

## Build

```sh
arduino-cli compile --libraries firmware/libraries --fqbn rp2040:rp2040:seeed_xiao_rp2350 firmware/ring_board --output-dir firmware/ring_board/build
python3 -I firmware/ring_board/seal.py firmware/ring_board/build/ring_board.ino.bin firmware/ring_board/build/sealed
```

`seal.py` uses the picotool that ships with the arduino-pico core and writes:

| File | For |
| --- | --- |
| `partition_table.uf2` | the one USB install: `partition_table.json`, partitions A and B of 512 KB each, linked as an A/B pair |
| `ring_board.uf2` | the one USB install: this build, hashed and versioned |
| `ring_board.bin` | updates over the console: the same build, hashed, versioned and flagged try-before-you-buy |
| `version` | `firmware=M.m size=N sha256=HEX`, the marker the appliance's flasher reads |

The version is `FW_MAJOR`/`FW_MINOR` in `ring_board.ino`. **Bump it with every
change**: the appliance updates a ring whose version differs from the image's,
in either direction. A downgrade sticks: the version is sealed into the image,
and when the bootrom tries a lower version than the other partition holds, the
confirmation erases the higher one, so an appliance rolled back to an older
image puts the ring back on that image's firmware.

CI fails a change to `firmware/ring_board` or `firmware/libraries` that does
not raise it (#1969); the rule and its exemptions are in
[the console board's README](../console_board/README.md#firmware-versions).

## First install, over USB, once per carrier

The console cannot program a XIAO that has no updater or no partition table,
so each carrier is installed over USB once:

1. Turn AUX off, unplug J1 and keep the strip unpowered.
2. Hold the XIAO's BOOT button while plugging its USB-C into a computer.
3. Copy `partition_table.uf2` onto the `RP2350` drive. With no image to boot
   yet, the drive comes back; if it does not, hold BOOT and reconnect.
4. Copy `ring_board.uf2` onto the drive. The bootrom writes it into partition A
   and boots it.
5. Unplug USB before reconnecting J1 and restoring AUX: D1 stops USB from
   feeding the AUX harness, but nothing stops live AUX from reaching the
   computer.

The USB image is sealed **without** try-before-you-buy on purpose: a TBYB image
boots only from a flash-update boot and then needs the Pi's confirmation, so a
drag-and-drop TBYB install would run once and never boot again.

## Updates over the console

After that, the appliance keeps the ring current (#1342). The image ships
`ring_board.bin` and `version` under `/usr/lib/segno/ring-board/`;
`segno-ring-flash` runs at boot, after `segno-console-flash` and before the
app, and talks to this board through the console's bridge
([console README](../console_board/README.md#ring-update-bridge-firmware-21)).
The protocol is `firmware/libraries/SegnoRing/src/ring_update.h`, on the same
UART as the ring link with its own channel byte, so neither interferes with
the other and the update protocol never moves with the ring-link version.

1. QUERY → HELLO: firmware version, update protocol, and whether this boot is
   on trial or flash has no partition table. A current ring ends the session
   here, in well under a second.
2. BEGIN (size, SHA-256): the board picks the partition it is not running from
   and erases that partition's first sector at once. The bootrom finds an
   image through the block loop in that sector, so an abandoned transfer can
   never boot.
3. DATA, 1 KB at a time, each acknowledged after it is written (stop and wait:
   the XIAO runs from the flash it writes, so nothing may arrive mid-erase).
   The first 4 KB are kept in RAM. A repeated chunk (a lost ACK) is
   acknowledged again without being written twice.
4. COMMIT: if the SHA-256 of everything received matches BEGIN's, the board
   writes the first sector, acknowledges, and reboots with the bootrom's
   flash-update boot into the new partition.
5. The bootrom checks the image hash and runs it **on trial** under a 16.7 s
   watchdog. The Pi hears its HELLO (proving the new image can talk through
   the console) and sends CONFIRM; the board calls `explicit_buy()`, and only
   then does the new image become the one that boots.

Anything short of that leaves the previous firmware booting: power cut or
unplugged J1 mid-transfer, a wrong digest, a hash the bootrom rejects, or a
new image that never answers. `segno-ring-flash` exits 0 whatever happens,
retries on the next boot, and stops after three failed attempts at one
version, so an image the ring rejects does not slow every boot. A transfer cut
by the line counts too; to retry a held version, remove
`/data/segno/ring-board/attempts` (the journal says so). A ring that does not
answer at all (its USB install not done yet, a console without the bridge, or
no ring) is recorded in `/data/segno/ring-board/silent` for that image's ring
version, and later boots of the same image skip the 1.5 s wait. A new image
asks again; after the USB install on an unchanged image, remove that file. An update
takes about ten seconds at 115200 baud.

`firmware/test/test_ring_board.cpp` runs this sketch on the host: the comet
profile and output, breathe, arc, freeze, no total limit, dimming, link timeout and the input
snapshots. `firmware/test/test_ring_update.cpp` runs updates end to end, the
Pi's engine against this sketch on simulated flash and bootrom. Encoder feel,
UART noise immunity and LED timing still need the assembled board.

The bootrom's own behaviour was checked on the assembled console on
2026-11-21 (#1342). A transfer cut by unplugging J1 left the ring booting its
previous firmware. An image that was never confirmed was reverted by the
bootrom within 20 s. A boot with a current ring spends about 40 ms in
`segno-ring-flash`.
