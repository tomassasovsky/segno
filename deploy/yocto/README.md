# Segno appliance — Yocto image

The image the floor console boots: a lean Yocto build running the **prebuilt**
aarch64 app bundle on [ivi-homescreen](https://github.com/toyota-connected/ivi-homescreen),
which drives both HDMI outputs straight over DRM/KMS with no compositor, one
Flutter engine per screen. RAUC A/B updates go over the Raspberry Pi firmware's
`tryboot`. There is no GTK, no Weston and no Wayland (#1318, #1330).

The board is the **Raspberry Pi 5**, booting from NVMe. The Pi 4 image is gone.

| kas project | MACHINE | Boots from | `SEGNO_BOOT_DISK` |
|---|---|---|---|
| `kas-segno-rpi5.yml` | `raspberrypi5` | NVMe in the M.2 slot | `nvme0n1` |

What is not specific to the board lives in **`kas-segno-common.yml`**. The boot
device is a single variable threaded through the WIC layout, the RAUC slot
table and the per-slot
`cmdline.txt`, so those three cannot drift apart.

Origin: the Tier 3a spike ([#284](https://github.com/tomassasovsky/segno/issues/284),
child of #271). Pi 5 + NVMe: [#799](https://github.com/tomassasovsky/segno/issues/799).
Plans: [`docs/plan/2026-07-23-spike-tier3a-yocto-gtk-plan.md`](../../docs/plan/2026-07-23-spike-tier3a-yocto-gtk-plan.md)
(the original GTK/Weston image),
[`docs/plan/2026-10-13-spike-ivi-homescreen-plan.md`](../../docs/plan/2026-10-13-spike-ivi-homescreen-plan.md)
and [`docs/plan/2026-10-14-ivi-only-appliance-plan.md`](../../docs/plan/2026-10-14-ivi-only-appliance-plan.md)
(ivi-homescreen, now the only image).

## What's here

```
kas-segno-common.yml        shared: poky + meta-openembedded + meta-raspberrypi + meta-rauc (walnascar, commit-pinned)
kas-segno-rpi5.yml          raspberrypi5, NVMe (+ dtparam=pciex1)
meta-segno/
  conf/layer.conf
  classes/tryboot-cmdline.bbclass                    rewrites root= per boot slot inside the .wic
  wic/segno-tryboot.wks.in                           A/B layout template (${SEGNO_BOOT_DISK})
  recipes-core/images/segno-kiosk-image.bb           core-image + our bundle + Mesa/ALSA, no compositor
  recipes-core/images/segno-update-bundle.bb         the signed .raucb
  recipes-core/rauc/                                 slot table (templated) + keyring
  recipes-bsp/rauc-rpi-backend/                      tryboot bootloader backend
  recipes-segno/segno-bundle/                        installs the PREBUILT bundle + launcher + units + homescreen.toml (which screen goes where)
  recipes-graphics/ivi-homescreen/                   the DRM/KMS embedder (pinned, no patches), installed as /usr/bin/segno
  recipes-graphics/flutter-engine/                   meta-flutter's prebuilt engine + its pin
```

### The engine and the app bundle

- The engine is meta-flutter's prebuilt release build, not a source build, and
  this layer does not include meta-flutter: it has no recipe for walnascar,
  and its engine recipe needs a 14 GB+ checkout.
- The app bundle must come from the Flutter release named in
  `recipes-graphics/flutter-engine/flutter-engine-version.inc`, and
  `segno-bundle` refuses any other. `deploy/rpi/build` builds it with
  `flutter assemble` and the engine's own CMake project; there is no Flutter
  desktop runner.

**ALSA-only** (no PipeWire/JACK → no `pw-jack`; the engine drives ALSA
directly).

## Getting an image

### The easy way — CI

`appliance-release.yml` builds both the `.raucb` and the flashable `.wic`.
Dispatch it and download the image artifact:

```bash
gh workflow run appliance-release.yml -f channel=experimental -f runner=self-hosted -f publish=no
```

The run publishes a `segno-image-rpi5-<version>` artifact holding `*.wic.gz`,
its `.bmap`, the `.raucb` and `SHA256SUMS`. On dispatch `publish` defaults to
**no**, so a bench build cannot move the OTA channel. Push to `experimental`
and `v*` tags still publish — that is what they are for.

### The local way — kas-container

Needs Docker Desktop (or colima/podman) with **≥120 GB disk, ≥16 GB RAM, 4–6
cores**. First build is **~2–5 h**.

1. **Build the aarch64 bundle** and stage it where the container can see it
   (under the repo, so kas's mount picks it up):
   ```bash
   deploy/rpi/build/build-arm64-bundle.sh
   mkdir -p deploy/yocto/prebuilt
   cp -a build/appliance/bundle deploy/yocto/prebuilt/bundle
   ```
   (`deploy/yocto/prebuilt/` is gitignored — it's a ~30 MB binary artifact.)

2. **Get `kas-container`** (Siemens' image runs **native arm64** on Apple Silicon —
   do **not** use crops/poky, which is amd64-only):
   ```bash
   curl -O https://raw.githubusercontent.com/siemens/kas/master/kas-container
   chmod +x kas-container
   ```

3. **Build:**
   ```bash
   ./kas-container build deploy/yocto/kas-segno-rpi5.yml
   ```
   Keep BitBake's `tmp/`/`sstate`/`downloads` **off** any `/Users` bind mount
   (VirtioFS is a perf cliff); kas-container's default in-container build dir is fine.

## Flashing

The image is ~8.4 GiB whatever the target size — two 3 GiB rootfs slots, two boot
slots, a 2 GiB `/data` seed. `segno-data-grow` expands `/data` to fill the media
on first boot, so a 1 TB NVMe ends up with ~990 GiB of user space.

Decompress **first**: Etcher has a bug where a compressed image yields an
unbootable card.

```bash
gunzip -k segno-appliance-*.wic.gz
diskutil list                      # find the target, e.g. /dev/disk5
diskutil unmountDisk /dev/disk5
sudo dd if=segno-appliance-*.wic of=/dev/rdisk5 bs=4m status=progress
sync
```

(or `bmaptool copy --bmap segno-appliance-*.wic.bmap segno-appliance-*.wic.gz /dev/rdisk5`,
which skips the unwritten blocks.)

### Pi 5: the EEPROM settings no image can carry

The bootloader EEPROM lives on the **board**, not on the drive. Nothing in the
`.wic` can set it, and reflashing never changes it. Do this once per board, from
whatever OS is on it now:

```bash
sudo rpi-eeprom-config --edit
```

```
BOOT_ORDER=0xf416
PSU_MAX_CURRENT=5000
BOOT_UART=1
```

and delete the `NET_INSTALL_AT_POWER_ON=1` line that a new board comes with.

- **`BOOT_ORDER=0xf416`** — right-to-left: `6`=NVMe, `1`=SD, `4`=USB,
  `f`=restart the loop. Without it the firmware never looks at the NVMe, and a
  perfectly good image is indistinguishable from a broken one.
- **`PSU_MAX_CURRENT=5000`** — declares a 5 A supply. A Pi 5 that can't confirm
  one budgets **600 mA across all USB ports combined**, which this console blows
  through with a hub, a touch controller, the pedal and the Scarlett. See
  [#740](https://github.com/tomassasovsky/segno/issues/740). Only set this behind
  a real 5 V/5 A supply — on a 3 A brick a loaded bus browns the board out.
- **`BOOT_UART=1`** — the bootloader's log on the debug UART, the only
  diagnostics there are when nothing boots.
- **`NET_INSTALL_AT_POWER_ON`** — `1` shows the "Configure this Raspberry Pi 5"
  screen at every cold power-on, never at a warm reboot.

The image reports a board that differs. `segno-eeprom-check` compares the
board's settings with `/etc/segno/eeprom.conf` once per boot, logs one line for
each that differs, and shows in `systemctl --failed`. It never writes the
EEPROM and nothing in the boot waits for it (SEG-25):

```bash
journalctl -b -u segno-eeprom-check
```

The image side of the same two concerns is already baked into
`kas-segno-rpi5.yml`: `usb_max_current_enable=1` (stops the firmware capping USB
when it can't identify the supply — the EEPROM value above is the stronger half)
and `dtparam=pciex1`, without which the kernel never enumerates the NVMe
controller even though the firmware booted from it. Its kernel cmdline also
turns off the drive's APST and PCIe ASPM on every link
(`nvme_core.default_ps_max_latency_us=0 pcie_aspm.policy=performance`), after
the console's SN770 dropped off the bus mid-recording
([#1795](https://github.com/tomassasovsky/segno/issues/1795)).

One mechanical trap while you're in there: the M.2 carrier's PCIe ribbon latches
at **both** ends, and a half-seated one enumerates intermittently rather than
failing outright.

### Hostname: the unit is `segno`

The appliance announces itself as **`segno`** (#496) — that is the name on the
router/AP client list (NetworkManager sends it in DHCP requests) and the SSH
prompt. Set as image policy in `kas-segno-common.yml`
(`hostname:pn-base-files`); older images announced the `MACHINE` name
(`raspberrypi5`, and before the Pi 5 `raspberrypi4-64`).

Avahi runs, as on Raspberry Pi OS, so the console also answers as
**`segno.local`** on the local network (#1843). It also announces
`_segno._tcp` on port 7346, which is how the companion app finds consoles
(SEG-295), whether or not "Phones and tablets" is on.

After updating a unit from an old-name image: `known_hosts` entries keyed by
the old name go stale (`ssh-keygen -R raspberrypi5`), but the dropbear host
keys live on `/data` and do not move — expect a re-learn under the new name,
never a key-change warning. IP-keyed entries are untouched.

## Who gets in over SSH

Only approved computers, with their SSH keys (SEG-304). No account has a
password, and dropbear refuses password logins for all of them, so a computer
that is not approved gets `Permission denied (publickey)` and is never asked
for one. Root's password is locked, which also closes the login prompts on the
debug UART (`ttyAMA10`) and on `tty1` with a USB keyboard. The DIN MIDI port
(`ttyAMA0`) has no prompt at all.

The list is `/data/ssh/authorized_keys`, one public key per line. It is on
`/data`, so an update does not touch it. `segno-ssh-persist` links root's
`~/.ssh` there at every boot and sets the owner and modes dropbear insists on
(root, `0700`, `0600`). A change counts from the next connection.

**Approve a computer** in one of two ways. Once is enough.

- **With a USB drive.** Copy the computer's public key to the top of a drive as
  `segno-approved-computers.txt`, then plug the drive into the console:

  ```bash
  cp ~/.ssh/id_ed25519.pub /Volumes/<drive>/segno-approved-computers.txt
  ```

  A computer without that file makes a key with `ssh-keygen -t ed25519` first.
  The file takes one key per line and may hold several. Use only the `.pub`
  file. The console shows nothing. A few seconds later
  `ssh root@segno.local` works, and the file on the drive is called
  `segno-approved-computers-done.txt`, so the drive approves nobody again.
  `journalctl -t segno-usb-ctl` names what was approved.
- **From a computer that is already approved:**

  ```bash
  ssh root@segno.local 'cat >> /data/ssh/authorized_keys' < new-computer.pub
  ```

**Remove a computer** by deleting its line from `/data/ssh/authorized_keys`
from an approved one. A USB drive only adds, so delete
`segno-approved-computers.txt` from any drive that still has it (a
write-protected one keeps it).

What to expect:

| Situation | What happens |
|-----------|--------------|
| A fresh console | Nobody is approved, so SSH refuses everybody until a USB drive approves the first computer |
| An update, with approved computers | They keep getting in |
| An update from a build that took the empty password, with nobody approved | SSH refuses everybody. The app and updates from Settings work as before. A USB drive approves a computer |
| Every approved computer is lost | A USB drive approves a new one. Then remove the lost ones |
| `/data` does not mount | Nobody gets in, not even with a USB drive: the keys are on `/data`, as the SSH host key already was, and the login prompts are closed. Take the NVMe drive out and repair `/data` (`e2fsck` on the partition labelled `data`) on another computer |
| A fallback to a build from before this change | That build takes the empty password again, until an update replaces it |

Whoever can plug a drive into the console can approve a computer, and the
console does not ask. Home Assistant OS takes keys from a USB drive too, but
only at a restart or on a command. Do not plug in a drive from somebody you do
not trust.

## After a crash or a freeze

The unit recovers from a hang by itself and leaves a record on `/data`
(#438, #1437):

| What | Where | Read it with |
|------|-------|--------------|
| Journal of earlier boots | `/data/log/journal` | `journalctl -b -1` |
| Native crashes of the app | `/data/log/coredump` | `coredumpctl list` |
| Kernel panic or oops, and the kernel console of the boot that hung | `/data/log/pstore/<UTC time>/` | `ls /data/log/pstore`, or `journalctl -b -u systemd-pstore` |

- **Watchdog.** The BCM2835 hardware watchdog resets the board when PID 1
  stops pinging for 60 s (long enough to ride out an NVMe I/O timeout), or
  within about 12 s when the kernel itself dies, because the kernel feeds the
  hardware on PID 1's behalf only while it is running.
- **Panics reboot.** A panic, a soft lockup (a CPU stuck 20 s) or a hard
  lockup (10 s with interrupts off) reboots after 10 s. A hung task (120 s in
  uninterruptible sleep) is only logged, because a slow USB stick can cause
  one while the audio is fine.
- **pstore.** The kernel writes the panic's log, and a copy of every kernel
  error, into 1 MiB of reserved RAM (the `ramoops` overlay). A warm reset
  keeps that RAM, so systemd-pstore finds the records at the next boot and
  moves them to `/data/log/pstore`, one directory per boot. The newest 50
  crash sets and the newest 10 console-only sets (every warm reboot leaves
  one) are kept. A power cut erases the RAM: pull the power on a frozen unit
  only after the watchdog had its minute.
- **Exec or storage dead.** `segno-freeze-watchdog` covers the freeze the
  hardware watchdog cannot see: PID 1 alive and feeding it, while nothing can
  be started and the disks do not answer (#1527). Every 5 s it reads one
  block of a file on `/` from every core (each core has its own NVMe queue)
  and one on `/data`, past the page cache, and starts `/bin/true`. A round that fails or takes over 10 s counts as failed. Once
  the rounds have failed for 90 s, at least 3 in a row, it logs
  `segno-freeze-watchdog: rebooting: <why>`, dumps the blocked tasks and
  every CPU's backtrace into the kernel log (sysrq `w` and `l`), syncs, and
  panics through sysrq. The panic writes the log into a dmesg record and the
  board resets warm 10 s later. In the next boot,
  `journalctl -b -u systemd-pstore` says "the console restarted itself after
  a freeze" and names the record. Its deadline and recovery run at
  SCHED_FIFO 85 on core 0 with its memory locked; the probes run at
  SCHED_OTHER. It logs only to the kernel log, which never waits on a disk:
  `dmesg | grep segno-freeze-watchdog`.
- A reset during a tryboot trial boot comes back on the committed slot,
  because the tryboot flag only lasts one boot. None of these resets asks for
  the tryboot slot, so one during an update install also comes back on the
  committed slot, with the install reported as cut off. So does one after an
  install: only `segno-update-ctl reboot` with an update staged asks for the
  tryboot slot. Our RAUC backend does not arm the firmware's tryboot flag at
  install as upstream's does, because the kernel keeps an armed flag across a
  reset without the tryboot argument (SEG-101). A shell `rauc install` is
  tried only by `systemctl reboot --reboot-argument="0 tryboot"`.

To check the chain on a unit: `echo c > /proc/sysrq-trigger` panics the
kernel. The unit is back about a minute later, with a new directory under
`/data/log/pstore` holding `dmesg-ramoops-0`.

## Iterating

App-only changes don't need a reflash. Build the bundle, copy its three parts
over the running unit's `/opt/segno`, and restart the app. This needs an
approved computer ("Who gets in over SSH"). The unit has no
`rsync` or sftp server (dropbear), so copy with `scp -O` or `ssh ... cat`:

```bash
deploy/rpi/build/build-arm64-bundle.sh --keep-dart-symbols
tar -C build/appliance/bundle -cf - data lib | ssh root@<unit> 'tar -C /opt/segno -xf - && systemctl restart segno'
```

The bundle must come from the Flutter release the image's engine is
(`flutter-engine-version.inc`); the build script uses it. OS changes go out as
a `.raucb` through the normal update flow.

## When to bail to a cloud builder

The local container route usually works, but two things can make it painful:
**arm64-host recipe breakage** (any vendor layer shipping prebuilt x86_64 host
binaries) and the **Docker-on-macOS filesystem tax**. If either costs more than it
saves, build on the self-hosted Proxmox runner (`-f runner=self-hosted`) or a
native x86_64 Linux host — the reference arch Yocto/meta-raspberrypi CI validate
against.
