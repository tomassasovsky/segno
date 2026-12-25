# Running Segno on the console (Raspberry Pi 5)

The floor console is a Raspberry Pi 5 booting the Yocto image in
[`deploy/yocto`](../deploy/yocto/README.md) from NVMe. It runs one program:
[ivi-homescreen](https://github.com/toyota-connected/ivi-homescreen), installed
as `/usr/bin/segno`, which draws both panels straight over DRM/KMS with one
Flutter engine per screen. There is no compositor, no GTK and no Linux desktop
build; macOS is the development host. The app bundle is built in a container
([`deploy/rpi/README.md`](../deploy/rpi/README.md)), and the image installs it
at `/opt/segno`.

Why ivi-homescreen: after the #1318 bench it replaced the GTK runner under
Weston, with lower idle CPU and memory and no per-frame CPU copy (owner's
call, #1330). The numbers and the scope are in
[`docs/plan/2026-10-14-ivi-only-appliance-plan.md`](plan/2026-10-14-ivi-only-appliance-plan.md).

## How the app starts

`segno.service` runs `segno-kiosk-launch`, which sets `HOME=/data`, the ALSA
settings and the RT environment, and starts `/usr/bin/segno` with
`/etc/segno/homescreen.toml`. That file has one `[[view]]` per panel:

| Screen | Panel | Connector | Notes |
|---|---|---|---|
| `main` | 15.6″ 1080p touch | `HDMI-A-1` | the stage and every page |
| `readout` | 7″ 1024×600 touch | `HDMI-A-2` | `pixel_ratio = 1.6` (640×375 logical); the selected-track readout |

- **Roles.** Each engine learns its role from `--segno-screen=`. The two talk
  through the Dart VM they share (`lib/visualizer/screen_link.dart`), and the
  readout stays blank until the main screen shows it.
- **Renderer.** Both views pass `--enable-impeller=true` and draw with
  Impeller over OpenGL ES. The empty-box icons that kept the console on Skia
  were seen on the old GTK runner, not on this stack (#1555).
- **Touch.** The readout's view names its touch controller with
  `touch_device`; touch that matches no view goes to the main screen.
- **Modes.** Both connectors can read an empty EDID, so the
  kernel command line forces each one on at its panel's native mode
  (`deploy/yocto/kas-segno-common.yml`): `video=HDMI-A-1:1920x1080@60D` for
  the main screen and `video=HDMI-A-2:1024x600@60D` for the readout. The
  main view takes the first mode its connector lists, 1920x1080. The readout
  pins `mode = '1024x600@60'`, because its connector lists the kernel's
  1024x768 fallback first (#1591). Change the pin and the command line
  together: a pinned mode the connector does not list stops the app at start.
- **No seat.** Both views set `no_seat = true` and open the DRM master and the
  input devices themselves. ivi-homescreen is built without libseat, and the
  image has no `seatd`.
- **A unit wired the other way round.** Swap the two `drm_connector` values in
  `/etc/segno/homescreen.toml` and restart `segno.service`. The Displays page
  reads the connectors from the same file, so brightness follows.

`segno.service` restarts the app 3 s after it exits, and gives a stop 15 s
before it aborts the process for a core dump.

## Logs

The app writes a rotating logfile under the persistent data partition
(`HOME=/data` → **`/data/log/segno.log`**). Stderr goes to the journal:

```bash
tail -f /data/log/segno.log
journalctl -u segno.service -b --no-pager
journalctl -u segno.service -f
```

## Profiling

For DevTools on the console, see
[`deploy/rpi/README.md`](../deploy/rpi/README.md#profiling-the-ui-on-real-hardware).

Every image also ships `segno-prof`, which samples a thread's stack from
outside without stopping the app:

```bash
# Folded stacks, busiest first: 1000 samples, 10 ms apart. Pass the tid of
# the thread to sample; the default is the main thread, which is idle under
# ivi-homescreen. Each engine runs its Dart UI isolate on an io.flutter.ui
# thread, the main screen's first.
segno-prof stack $(pidof segno) <tid>
```

Only that thread is paused, for microseconds per sample, and it is attached
only while a sample is taken.

The engine names its own threads (`segno-audio`, `segno-fx-0`,
`segno-cache` and so on), so `io.flutter.ui` in `top -H` or `/proc/<pid>/task`
is only the Dart UI isolates (#1563).

Experimental images also run `segno-profile.service`, which writes a CSV row
of CPU per thread role (main, UI, raster, real-time), memory and load every
minute to `/data/perf/metrics-<date>.csv`, and a stack profile of the main
screen's UI thread every 15 minutes to `/data/perf/stacks-<time>.folded`. The
CSV columns are explained at the top of `/usr/bin/segno-profile-recorder`.
Experimental builds keep the Dart symbol table in `libapp.so`, so stack frames
inside Dart code carry their function names; production builds are stripped.

## Screen capture

`segno-capture` saves a PNG of what each screen draws, without touching the
console:

```bash
ssh root@<console> segno-capture
# /data/capture/main-20261103T142233.123Z.png
# /data/capture/readout-20261103T142233.125Z.png
scp 'root@<console>:/data/capture/*.png' .
```

It sends SIGUSR1 to the app; each of the two Flutter engines renders its root
widget at the screen's pixel ratio and writes `<screen>-<UTC time>.png`. The
helper waits up to 5 s for one new PNG per screen, prints their paths and exits
1 if a screen wrote none (the app's `capture:` lines in
`journalctl -u segno.service` say why). It exits 2 without sending anything
when the app is not running or does not catch SIGUSR1 yet, because the signal's
default action would end the app. The app keeps the newest five captures of
each screen.

The PNG is the frame Flutter rendered through the active renderer (Impeller or
Skia), so renderer faults such as tofu glyphs show up. It is not the HDMI
scanout: the compositor, the panel's own scaling and anything drawn outside
Flutter are not in it.

## Persistent `/data` size

The flashable WIC image seeds the `data` partition at **2 GiB** so the image
stays small. On first boot (and after an OTA that includes it) the
`segno-data-grow` oneshot expands that partition — and its MBR extended
container — to fill the rest of the drive, then runs `resize2fs`. No reflash
is required to claim a larger drive: install the update, reboot, and check:

```bash
df -h /data
journalctl -u segno-data-grow.service -b --no-pager
```

Sessions and exports live under `/data/Documents/{sessions,exports}/` and survive
both OTA and the grow (the grow never wipes the filesystem).

## Power button

The rear button is the Pi 5's own J2 PWR pads (console J8 → J9). It is not a
GPIO and not `dtoverlay=gpio-shutdown`. The kernel exposes it as `gpio-keys`
`KEY_POWER` on the input device named `pwr_button`.

- **Short press.** The app grabs that node (`EVIOCGRAB`), so the embedder's
  own input handling does not also receive the key. Every press opens Power
  options (the same card as Settings' Power row): "Playback will stop and your
  session will be saved", the session name, and Cancel / Restart / Shut down.
  Both actions run one path: stop the transport, flush settings, save the
  session (under the next automatic name if it has none), wait for storage leases, then
  `segno-update-ctl reboot` or `poweroff` (`systemctl start poweroff.target` —
  this image has no logind), showing "Restarting" or "Safe to switch off" and
  darkening the pedal. A failed save keeps Segno on ("Segno is staying on":
  Stay on / Retry), and so does a restart or switch-off that the helper fails:
  Retry runs only that again, and Stay on lights the pedal again. While
  something is unsaved, Power options also offer Shut down without saving: it
  asks once more, then skips only the session save. After a failed save, Retry
  asks it again. A restart always saves. With an update
  staged, the card says it installs during the restart, and Updates' Install
  and restart goes through the same path. A take or transfer in flight
  (record, overdub, count-in, punch-tail, a performance still being saved, USB
  copy or eject): Keep playing only — stop the take, then press again. The
  refusal during an update shows how far an online install is, and turns into
  Power options when the install ends. While a performance is recording, one
  question comes first: Keep recording, or Save and shut down (Save and restart
  from Install and restart). Saving finishes the recording and checks it is
  whole on its drive, then runs the path above, and waits for the stems before
  the goodbye. A recording that had stopped by itself before the answer is told
  of first, with its length and one button, Shut down or Restart. If the
  recording cannot be saved, Segno stays on. A second press while that UI is
  up is
  ignored.
- **Long press (~5 s).** The PMIC's uninterceptable force-off. Use it if the
  UI is wedged. It does not flush, save, or show goodbye.

A missing `pwr_button` node (dev image without the DT overlay): the app runs
and the listener stays idle; long-press still force-offs.

## Control Center (WiFi / brightness)

Swipe down the settings tray on the main touchscreen. On the appliance these
tiles talk to host helpers (same pattern as OTA's `segno-update-ctl`):

| Helper | Role |
|--------|------|
| `/usr/bin/segno-wifi-ctl` | scan / join / disconnect / forget (`nmcli` / NetworkManager) |
| `/usr/bin/segno-brightness-ctl` | DDC/CI brightness via `ddcutil` VCP 0x10 |
| `/usr/bin/segno-touch-ctl` | per-screen touchscreen calibration matrix (`get` / `try` / `set` / `reset` / `restore` / `apply`) |

WiFi is owned by **NetworkManager** (eth0 + wlan*), which drives the radio
through **wpa_supplicant**, configured as on Raspberry Pi OS (#1843;
[`NETWORK_PARITY.md`](NETWORK_PARITY.md) lists every piece and each
difference). `systemd-networkd` is masked on the appliance image so the two
managers do not fight. Saved networks live in
`/data/NetworkManager/system-connections` and NetworkManager's state in
`/data/NetworkManager/state` (bound at `/var/lib/NetworkManager`), so both
survive an OS update. The unit
announces itself as **`segno`** on the router/AP client list and the SSH
prompt (the image hostname, set in `deploy/yocto/kas-segno-common.yml`; older
images announced the board name, `raspberrypi5`).

**On-device checklist** (after flashing an image that includes the helpers):

```bash
# WiFi
segno-wifi-ctl status
segno-wifi-ctl scan
printf '%s\n' 'your-psk' | segno-wifi-ctl connect 'YourSSID'   # key on stdin, never argv
ip -4 addr show wlan0
segno-wifi-ctl disconnect
segno-wifi-ctl monitor        # one line per NetworkManager change; Ctrl-C ends it

# Brightness (needs a DDC/CI-capable HDMI panel)
segno-brightness-ctl supported
segno-brightness-ctl get
segno-brightness-ctl set 40
segno-brightness-ctl set 80
```

A failed `connect` exits non-zero and prints why on stdout:
`{"error":"wrong-password"}` only when wpa_supplicant logged "WPA: 4-Way
Handshake failed - pre-shared key may be incorrect" during the attempt, after
the access point disconnected it with reason 15, 14 or 23 (wpa_supplicant
writes the same line for any drop during the handshake),
otherwise `not-found`, `no-address` or `no-connection`; stderr names
wpa_supplicant's evidence (`CTRL-EVENT-ASSOC-REJECT ... status_code=16` is
the access point timing out the 802.11 authentication, #1816;
`Authentication with ... timed out.` is an access point that never started
the handshake, #470). NetworkManager's `no-secrets` is not evidence about the
key. A failed join never deletes a saved network.

After installing an image, `deploy/rpi/verify-network-on-device.sh
root@<console>` checks the whole stack from a workstation: the
configuration, joining each saved network, a wrong password, a reboot,
Wi-Fi without the Ethernet cable, and an access point that goes away. It
prints what each step should show.

In the app: Settings → Network (join a network) → Displays (drag brightness
and confirm the panel dims). Bluetooth is retired (#1199): the image ships no
BlueZ. If `supported` is false for brightness, the slider still persists but
does not change the panel — note that for a gamma follow-up.

### WiFi troubleshooting: the router rejects every join

Symptom: the console cannot join a saved network it joined before, and every
attempt fails the same way. `iw event` shows `failed to connect ..., status:
16: Authentication rejected due to timeout waiting for next frame in
sequence`, wpa_supplicant logs `CTRL-EVENT-ASSOC-REJECT ... status_code=16`,
and NetworkManager ends the attempt as `no-secrets`. The app treats that as a backend failure and retries;
it does not ask for the password. The same console still joins another access
point, such as a phone hotspot, on the same channel. Do not forget the network
and re-enter the password: the saved password is not the problem.

On 2026-11-17 the console failed this way for an hour against an ASUS
RT-AX89X, on both its 2.4 GHz and 5 GHz networks (#1816). Turning off
**802.11ax / WiFi 6 mode** on the router's 2.4 GHz band fixed it at once; the
console's saved network is the 2.4 GHz one, and the 5 GHz band was not
changed. Later the same morning, WiFi 6 was turned back on and the console
joined normally, through repeated reconnects and a reboot. Applying a wireless
setting on that router restarts its radio, so the likeliest cause is a state
in the router that the restart cleared, not the 802.11ax setting itself. The
console's chip (CYW43455) has no 802.11ax, so it joins such a router as
802.11n on 2.4 GHz or 802.11ac on 5 GHz.

What to do, in order:

1. Apply any setting on the router's wireless page, or reboot the router, so
   its radio restarts. Then reconnect from Settings → Network.
2. If it still fails, turn off 802.11ax / WiFi 6 mode on the band the console
   uses.

To check what the console sees, over Ethernet (WiFi changes do not cut that
session):

```bash
iw event -t -f &                     # join attempts and their status codes
nmcli con up '<saved network name>'  # retries with the saved password
journalctl -b -t wpa_supplicant | grep -E 'ASSOC-REJECT|timed out|4-Way|CTRL-EVENT-CONNECTED'
wpa_cli -i wlan0 status              # wpa_state, the access point, the key management in use
kill %1                              # stop iw event
```

Newer firmware is not a fix to try. The console's WiFi firmware is the same as
current Raspberry Pi OS (Bookworm and Trixie): `cyfmac43455-sdio-standard.bin`
7.45.265, with the same clm_blob and nvram. The image also sets Pi OS's
`brcmfmac` options, `roamoff=1 feature_disable=0x282000`
(`/etc/modprobe.d/brcmfmac.conf`).

## Screen calibration

The app measures it: Setup → Displays → Calibrate the readout or the stage.
The first step finds how much of the panel the enclosure's metal covers: move
each side of the white line until all of it is in view. The app then draws that
screen scaled down into the visible part. The insets are kept in the app's
settings (`ui.visible_area.main` and `ui.visible_area.track`, as
`left,top,right,bottom` in panel pixels, 60 at most), only once the whole
calibration is kept.

The second step calibrates the touch. Tap each target; the app then applies the new calibration without storing it
(`segno-touch-ctl try`) and starts a test with a countdown. Keep stores it
(`set`); anything else puts the stored one back (`restore`). A calibration that
was never kept is also gone after a power cycle, since only stored matrices
are applied at boot.

`segno-touch-ctl` stores one libinput matrix per screen at
**`/data/touch/main`** and **`/data/touch/readout`**, on the persistent
partition, because a RAUC A/B update replaces the whole rootfs and a matrix
written into `/etc` is lost on the next OTA. From those files it writes
`/etc/udev/rules.d/98-segno-touch-calibration.rules`, which matches each
touchscreen by name: the readout's is the one whose name contains its
`touch_device` in `homescreen.toml`, and every other touchscreen belongs to the
main screen.

libinput reads the matrix only when a device is added, so `try`, `set`,
`reset` and `restore` remove and re-add that screen's touchscreen, and the app's libinput picks the
new matrix up. At boot, `segno-touch-persist.service` runs `segno-touch-ctl
apply` before `segno.service`, so the app opens its input devices already
calibrated.

```bash
segno-touch-ctl get main
segno-touch-ctl get readout
segno-touch-ctl reset readout    # undo a bad calibration
```

## Audio interface

The image has no PipeWire, JACK or PulseAudio. The launcher sets
`SEGNO_ALSA_ONLY=1`, so the engine opens the interface directly through ALSA
and owns it while the app runs; its audio thread runs at real-time priority
80.

- **Select the interface as both input and output** in Settings → Audio.
- **Latency calibration is per (device, sample rate, buffer).** When a
  profile has no saved offset, the console measures it through the
  interface's own loopback at start and after an apply in Settings → Audio,
  silently, and saves it. That loopback is digital, so it leaves the
  converters out (about 0.6 ms on a Scarlett 4i4). Measure with a physical
  out→in cable to include them (Measure with a cable); a cable result
  replaces the loopback one, and the automatic measurement never replaces a
  saved offset. Pressing Measure measures through the loopback again and
  replaces what was saved, a cable result included. An interface with no
  loopback has only the cable.
- **Channel count can depend on the sample rate.** USB interfaces switch
  their USB alternate setting by rate: a Clarett+ 8Pre has 18 in / 20 out at 44.1/48 kHz, 14/16 at
  88.2/96 kHz and 10/10 at 176.4/192 kHz.

### Focusrite (Scarlett/Clarett) and the `scarlett2` driver

There is no Focusrite Control on Linux. The `snd-usb-audio` **`scarlett2`**
mixer controls routing instead, and the interface keeps that routing in its
own flash, so a reset or another unit brings different defaults with it.

Segno owns this routing (#1046). Every time it opens the interface (start,
the warm-up switch, an apply in Settings, a replug) it sets the routing to
plain pass-through before the audio starts, writing only the controls that
differ: the outputs of the interface it plays to, the capture of the one it
records from. The rules are the `scarlett2` adapter's routing table (Scarlett Gen 2 and 3,
Gen 4 Solo, 2i2 and 4i4, Clarett, Vocaster), chosen like the input switches'
adapter below: a Focusrite card with these controls. The big Gen 4 units use
another driver and are left alone; Scarlett 1st Gen's routing is only read.

- **Outputs:** `Analogue Output NN`, then `S/PDIF Output N`, then
  `ADAT Output N` play `PCM 1`, `PCM 2`, … in that order (`Off` past the last
  playback stream). On the 4i4: outputs 01-04 ← `PCM 1`-`PCM 4`.
- **Capture:** `PCM NN` records the hardware inputs in order (`Analogue n`,
  then `S/PDIF n`, then `ADAT n`). The capture channels past them are the
  loopback and return Segno's outputs, `PCM 1` first: on the 4i4,
  `PCM 05` ← `PCM 1` and `PCM 06` ← `PCM 2`. Segno times its latency
  measurement there and never records, monitors or routes them. On an
  interface Segno only records from (it plays to another), they are `Off`. An input
  recorded through the unit's DSP (`DSP n` fed by that input) is kept.
- **Direct monitoring** (`Direct Monitor Playback Switch` on the Solo,
  `Direct Monitor Playback Enum` on the 2i2) is switched off.
- The internal mixer (`Mixer Input NN`, `Mix X Input NN`) is left as it is:
  once nothing selects a `Mix`, it reaches no output and no capture channel.

The app logs `segno/audio: hw:<card> routing set to pass-through (N of M
controls changed)` when it changed something, and `routing not pass-through`
with the first control it could not set. To read the routing:

```bash
amixer -c USB controls | grep -E 'Analogue Output|Mixer Input|PCM .* Capture'
amixer -c USB get 'Analogue Output 01'
```

- **Not controllable:** on the 4i4 (3rd gen) the headphone jack plays line
  outputs 3-4, and no routing separates them.
- **Monitor level and input gain** are hardware knobs on most models. The
  input meter on Sound → Input setup reads the input
  before Segno's trim and marks a band from -18 to -6 dBFS: turn the gain knob
  until the loudest playing peaks there.

### The interface's input switches (#1646)

Sound → Input setup has an **Interface** row for the
selected input: Inst or Line, Pad, Air and 48 V, as far as the interface lets
software set them. Segno stores none of them. It reads what the interface
holds twice a second while the tab is open (so a front-panel press shows),
and writes a change straight to it; the interface keeps it across power
cycles. 48 V asks first and names every input the switch powers. The row is
read-only while a track fed by the input, or by an input its 48 V switch
powers, is armed or recording. A change the interface refuses (a Gen 4 unit
while its Autogain runs) is said in the top bar.

Which switches an interface has comes from an adapter in the engine
(`engine_interface.c`, which holds each family's routing table too):

- **`scarlett2`** (Scarlett Gen 2, 3 and 4 Solo/2i2/4i4, Clarett, Vocaster):
  `Line In N Level`, `Pad`, `Air` and `Phantom Power` controls. They describe
  Segno's input N only while the capture routing is pass-through, which
  Segno sets at every open (above).
- **`scarlett`** (Scarlett 1st Gen): `Input N Impedance` and `Pad`, while
  `Input Source NN Capture Route` records `Analog N`.
- **generic** (any other card): mixer controls whose name says `phantom`,
  `48v`, `pad`, `hi-z`, `inst` or `air` and names exactly one input.

Most class-compliant interfaces (Behringer UMC, MOTU M2/M4, Audient iD) have
hardware-only switches; the row says to use them. A Focusrite unit in its
setup (MSD) mode shows neither its controls nor its routing: the row offers
**Turn off setup mode**, after which the unit needs a power cycle. To read
the switches by hand:

```bash
amixer -c USB contents | grep -A2 -E "Line In|Phantom|MSD"
```

Adding an interface is a table entry and a fixture: see "Adding an
interface" in `docs/plan/2026-11-04-feat-interface-input-controls-plan.md`.

To check the input level without Segno, stop the app first, since it holds the
device:

```bash
systemctl stop segno
arecord -D hw:USB -c <channels> -r 48000 -f S32_LE -d 4 /data/in.wav
systemctl start segno
```

## Hardware (enclosure, protection, power, BOM)

The console's hardware design lives in
[segno-hardware](https://github.com/tomassasovsky/segno-hardware/tree/main/hardware):

- **BOM / shopping list:** [`hardware/segno_console_shopping_list.md`](https://github.com/tomassasovsky/segno-hardware/blob/main/hardware/segno_console_shopping_list.md)
  (Amazon-sourced, decision 2026-08-17) — Pi 5 + active cooler, main
  touchscreen, **7″ HDMI** display, USB interface, footswitches, EC11 encoder,
  WS2812 ring + indicator pills, the 20 V PD power chain, and the console board
  v2's generated BOM (`hardware/kicad/fab/segno_console_board_bom.csv`).
- **Power/thermal budget + enclosure intent:**
  [`hardware/console/README.md`](https://github.com/tomassasovsky/segno-hardware/blob/main/hardware/console/README.md) — the per-rail
  power budget and the active-cooling requirement.

**Power supply: a USB-C PD port of its own, 20 V / 5 A (100 W).** Use a charger
that offers 20 V / 5 A on the port the console is plugged into, a USB-C cable
rated for 5 A, and nothing else on that charger. When a charger offers less
than 90 W, the console says so on screen (`lib/pedal/power_supply_text.dart`).

A multi-port charger shared with other devices is not supported, even one rated
for 100 W or more. Its ports share one power budget. When a laptop or phone on
another port is plugged in, unplugged or changes its load, the charger can
negotiate every port again, and the console's 20 V drops or is cut while it
does. The console has no battery, so it switches off at once, without a
shutdown, and stays off until the charger supplies 20 V again. This is the
likely cause of the power loss on 2026-11-04 (SEG-38): the console was on a
charger that also powered a laptop, its journal stopped mid-stream, and it came
back an hour later as a cold power-on. How the console negotiates the supply is
in [`firmware/console_board/README.md`](../firmware/console_board/README.md#pd-trigger-firmware-23).

**7″ display decision: HDMI (not DSI).** Both screens are HDMI, so they
enumerate as `HDMI-A-1` / `HDMI-A-2` and `homescreen.toml` names each view's
connector. DSI's only gain, freeing an HDMI port, is moot here.

## On-device checklist

These cannot be verified in CI (no display, no audio). Tick them on a
console:

- [ ] Cold boot lands on the app with **15.6″ = main UI, 7″ = readout**, with no
      keyboard or mouse.
- [ ] Material icons render correctly (not empty boxes) on both screens.
- [ ] Touch on each panel lands on its own screen; both panels calibrate from
      Settings → Displays, and the calibration survives a reboot.
- [ ] The screen mapping is stable across **≥5 reboots**.
- [ ] With the 7″ unplugged, the Displays page shows it as "Not connected".
- [ ] Killing the app: `segno.service` restarts it and both screens come back.
- [ ] **Hard power-cut ×20 mid-session:** the console boots back to the app
      each time and `/data` mounts clean; record results here.
- [ ] **≤10 ms round-trip audio latency** measured on the chosen USB interface
      with a loopback cable; record the figure, rate and buffer here.
- [ ] **≥2 h thermal soak** (audio + both screens + GPU, closed enclosure):
      `vcgencmd get_throttled` stays `0x0`, no xrun-rate regression; record
      results here.
- [ ] **Re-run the ≥2 h audio soak on an image with the persistent journal**
      (#438 / PR #810): journald now writes to the same ext4 + jbd2 journal on
      `/data` as the recorder's takes, so the soak must show no new xruns or
      write-latency spikes with logging active. Until this passes on hardware,
      the persistent-journal change is wired but **not verified**
      (`autonomy:blocked-verify`).
- [ ] Stompable footswitch panel survives stage-abuse testing.
