SUMMARY = "Prebuilt Segno Flutter bundle (installed as-is; NOT built from source)"
DESCRIPTION = "Installs the aarch64 app bundle built by deploy/rpi/build \
(the AOT snapshot, its assets and the audio engine) into /opt/segno, plus the \
launcher and systemd unit that run it on ivi-homescreen, and the appliance's \
host helpers. See #1318 and #1330."
# CLOSED: a prebuilt binary we install verbatim — no in-tree license file to
# checksum here (the app's licensing lives in the main repo, not this recipe).
LICENSE = "CLOSED"

# Path to the prebuilt bundle dir (build/appliance/bundle from deploy/rpi/build:
# data/flutter_assets, lib/libapp.so, lib/libsegno_engine.so,
# lib/libbssl_dart.so, flutter-version.json). Defaults to deploy/yocto/prebuilt/bundle relative to
# this recipe (resolves inside the build container regardless of mount point);
# override via SEGNO_BUNDLE_DIR in kas/local.conf to point elsewhere.
SEGNO_BUNDLE_DIR ?= "${THISDIR}/../../../prebuilt/bundle"

# Semver (e.g. "0.2.0" or "0.2.0-experimental.42") stamped into
# /etc/segno/build-version; the OTA client compares the channel manifest's
# version against it. CI sets SEGNO_BUILD_VERSION per release.
SEGNO_BUILD_VERSION ?= "0.0.0"

# Channel stamped into /etc/segno/update-channel (`experimental` / `production`).
# CI sets this to match the release channel so experimental images don't
# silently poll production (which has no manifests yet).
SEGNO_UPDATE_CHANNEL ?= "production"

# The engine commit the bundle must have been built against.
require recipes-graphics/flutter-engine/flutter-engine-version.inc

SRC_URI = "file://segno.service \
           file://segno-screen-power \
           file://segno-screen-power.service \
           file://30-segno-screen-power.conf \
           file://segno-kiosk-launch \
           file://homescreen.toml \
           file://segno-runtime.conf \
           file://segno-memory-sysctl.conf \
           file://segno-rtirq.service \
           file://segno-rtirq \
           file://segno-data-grow.service \
           file://segno-data-grow \
           file://data.mount \
           file://boot.mount \
           file://segno-ota-check \
           file://segno-ota-check.service \
           file://segno-ota-check.timer \
           file://segno-update-ctl \
           file://segno-wifi-ctl \
           file://segno-nm-persist.service \
           file://var-lib-NetworkManager.mount \
           file://segno-ssh-persist \
           file://segno-ssh-persist.service \
           file://segno-ssh-approve \
           file://segno-mark-good \
           file://segno-mark-good.service \
           file://dropbear-segno.conf \
           file://segno-brightness-ctl \
           file://segno-touch-ctl \
           file://segno-capture \
           file://segno-touch-persist \
           file://segno-touch-persist.service \
           file://segno-keyfile-on-data.conf \
           file://rpi-no-scan-rand-mac-address.conf \
           file://default-wifi-powersave-off.conf \
           file://rfkill_default.conf \
           file://segno-wifi-retry \
           file://segno-wifi-retry.service \
           file://segno-wifi-dispatch \
           file://brcmfmac.conf \
           file://update-channel \
           file://journald-segno.conf \
           file://coredump-segno.conf \
           file://segno-coredump-retention.conf \
           file://segno-log-dirs.service \
           file://segno-log-check \
           file://segno-log-check.service \
           file://eeprom.conf \
           file://segno-eeprom-check \
           file://segno-eeprom-check.service \
           file://var-volatile-log-journal.mount \
           file://var-lib-systemd-coredump.mount \
           file://var-lib-systemd-pstore.mount \
           file://segno-pstore-retention.conf \
           file://segno-pstore-keep \
           file://systemd-pstore-segno.conf \
           file://segno-usb-ctl \
           file://segno-usb-mount@.service \
           file://segno-usb-eject.path \
           file://segno-usb-eject.service \
           file://98-segno-usb-storage.rules \
           file://98-segno-wifi-adapter.rules \
           file://98-segno-rtirq.rules"

# No source tree (prebuilt install). walnascar bans S=${WORKDIR}; SRC_URI local
# files land in ${UNPACKDIR}, which do_install references directly.

# These are prebuilt aarch64 target binaries we install verbatim — do not let
# Yocto strip/relocate them or run host-oriented QA that assumes we compiled them.
INHIBIT_PACKAGE_STRIP = "1"
INHIBIT_SYSROOT_STRIP = "1"
# Prebuilt binaries: skip already-stripped/arch/textrel QA, and file-rdeps too —
# the auto shlib scan can't map every SONAME for a binary we didn't compile. The
# actual libs still land in the image via the RDEPENDS below.
INSANE_SKIP:${PN} += "already-stripped ldflags arch textrel file-rdeps"

# Contains target ELF/.so, so it is machine-specific, not allarch.
PACKAGE_ARCH = "${MACHINE_ARCH}"

# Runtime deps, named explicitly so they're guaranteed in the image (hard `=`).
# ivi-homescreen + flutter-engine-prebuilt: the embedder (installed as
# /usr/bin/segno) and the engine it dlopens. It reads the libinput calibration
# matrix segno-touch-ctl persists.
# curl/jq/ca-certificates: the OTA client (segno-ota-check). rauc: the installer.
# systemd: busctl, which segno-update-ctl uses to ask RAUC whether it is
# installing before a reboot or halt (#1498), and segno-wifi-ctl uses to
# clear the key of a saved profile it tests a typed key on (#1872). It is the
# init system anyway, but a missing busctl would make that check refuse every
# reset while RAUC runs, and fail every join with a new key for a saved
# network, so it is named.
# parted + e2fsprogs-resize2fs: segno-data-grow (expand /data to fill the SD card).
# coreutils: the app's pedal link configures the pedal UART with stty.
# iw: as on Raspberry Pi OS, for `iw reg get` and `iw event` on the console.
# linux-firmware-rtl8822: the rtw88 firmware for USB Wi-Fi adapters on the
# RTL8822BU/CU chips (TP-Link Archer T3U and the like). The kernel has their
# driver (rtw_8822bu) built in, but without rtw88/rtw8822b_fw.bin its probe
# fails. One of these replaced the Pi 5's on-board Wi-Fi on the console when
# that stopped transmitting (#1816).
# NOT wireless-regdb: packagegroup-base-wifi already pulls
# wireless-regdb-static (the signed /lib/firmware/regulatory.db the kernel
# reads for cfg80211.ieee80211_regdom), and the two RCONFLICT, so requesting
# it here fails the rootfs outright.
# networkmanager-nmcli: segno-wifi-ctl. networkmanager-wifi: the Wi-Fi plugin,
# which pulls wpa-supplicant, NetworkManager's backend as on Pi OS (#1843).
# ddcutil: segno-brightness-ctl. No BlueZ: Bluetooth was retired (#1199).
# util-linux mount tools: the USB storage service.
# dosfstools + util-linux-fsck: systemd-fsck checks the FAT /boot before
# boot.mount mounts it (#1397). It runs the `fsck` wrapper, which runs
# fsck.vfat, and it skips the check without an error when fsck.vfat is missing.
# raspi-utils: vcgencmd, which segno-eeprom-check reads the board's bootloader
# settings with (SEG-25).
# dtc: fdtget, which segno-mark-good reads the firmware's tryboot flag with
# (#976). rauc-rpi-backend also pulls it in, but a missing fdtget would read as
# "not a trial boot" and silently disable the rollback reboot, so it is named.
RDEPENDS:${PN} = "mesa alsa-lib libstdc++ dtc raspi-utils \
                  curl jq ca-certificates rauc systemd \
                  parted e2fsprogs-resize2fs \
                  networkmanager-nmcli networkmanager-wifi \
                  ddcutil \
                  iw linux-firmware-rtl8822 \
                  util-linux-mount util-linux-umount util-linux-blkid util-linux-flock \
                  dosfstools util-linux-fsck \
                  coreutils python3-core python3-io python3-gpiod \
                  ivi-homescreen flutter-engine-prebuilt"

inherit systemd
# App + rtirq oneshot + data-grow oneshot + the /boot(tryboot selector) and
# /data mounts + the OTA update timer. Direct-ALSA appliance — no PipeWire/WirePlumber.
# The OTA check/install is OPT-IN: the app does the read-only manifest check on
# launch and the user triggers install/reboot from Settings (via segno-update-ctl).
# So segno-ota-check.timer is installed but NOT auto-enabled — no background
# auto-staging. (Re-enable the timer manually for a headless auto-update device.)
SYSTEMD_SERVICE:${PN} = "segno.service segno-rtirq.service segno-data-grow.service segno-nm-persist.service var-lib-NetworkManager.mount segno-ssh-persist.service segno-touch-persist.service segno-mark-good.service segno-wifi-retry.service boot.mount data.mount segno-log-dirs.service segno-log-check.service segno-eeprom-check.service var-volatile-log-journal.mount var-lib-systemd-coredump.mount var-lib-systemd-pstore.mount segno-usb-eject.path"

FILES:${PN} += "/opt/segno ${bindir}/segno-kiosk-launch ${bindir}/segno-rtirq \
                ${sysconfdir}/segno/homescreen.toml \
                ${bindir}/segno-screen-power \
                ${systemd_system_unitdir}/segno-screen-power.service \
                ${systemd_system_unitdir}/segno.service.d/30-segno-screen-power.conf \
                ${bindir}/segno-data-grow \
                ${bindir}/segno-ota-check \
                ${bindir}/segno-update-ctl \
                ${bindir}/segno-wifi-ctl \
                ${bindir}/segno-wifi-retry \
                ${bindir}/segno-ssh-persist \
                ${bindir}/segno-ssh-approve \
                ${bindir}/segno-mark-good \
                ${bindir}/segno-log-check \
                ${bindir}/segno-eeprom-check \
                ${sysconfdir}/segno/eeprom.conf \
                ${bindir}/segno-brightness-ctl \
                ${bindir}/segno-touch-ctl \
                ${bindir}/segno-capture \
                ${bindir}/segno-touch-persist \
                ${sysconfdir}/udev/rules.d/98-segno-usb-storage.rules \
                ${sysconfdir}/udev/rules.d/98-segno-wifi-adapter.rules \
                ${sysconfdir}/udev/rules.d/98-segno-rtirq.rules \
                ${bindir}/segno-usb-ctl \
                ${systemd_system_unitdir}/segno-usb-mount@.service \
                ${systemd_system_unitdir}/segno-usb-eject.path \
                ${systemd_system_unitdir}/segno-usb-eject.service \
                ${sysconfdir}/NetworkManager/conf.d/segno-keyfile-on-data.conf \
                ${sysconfdir}/NetworkManager/conf.d/default-wifi-powersave-off.conf \
                ${nonarch_libdir}/NetworkManager/conf.d/rpi-no-scan-rand-mac-address.conf \
                ${sysconfdir}/modprobe.d/rfkill_default.conf \
                ${sysconfdir}/NetworkManager/dispatcher.d/90-segno-wifi-retry \
                ${sysconfdir}/systemd/system/dropbear@.service.d/segno.conf \
                ${sysconfdir}/systemd/system/dropbearkey.service.d/segno.conf \
                ${sysconfdir}/modprobe.d/brcmfmac.conf \
                ${sysconfdir}/segno/update-channel ${sysconfdir}/segno/build-version \
                ${systemd_system_unitdir}/segno.service \
                ${systemd_system_unitdir}/segno-rtirq.service \
                ${systemd_system_unitdir}/segno-data-grow.service \
                ${systemd_system_unitdir}/segno-nm-persist.service \
                ${systemd_system_unitdir}/var-lib-NetworkManager.mount \
                ${systemd_system_unitdir}/segno-ssh-persist.service \
                ${systemd_system_unitdir}/segno-touch-persist.service \
                ${systemd_system_unitdir}/segno-mark-good.service \
                ${systemd_system_unitdir}/segno-wifi-retry.service \
                ${systemd_system_unitdir}/boot.mount \
                ${systemd_system_unitdir}/data.mount \
                ${systemd_system_unitdir}/segno-ota-check.service \
                ${systemd_system_unitdir}/segno-ota-check.timer \
                ${systemd_system_unitdir}/segno-log-dirs.service \
                ${systemd_system_unitdir}/segno-log-check.service \
                ${systemd_system_unitdir}/segno-eeprom-check.service \
                ${systemd_system_unitdir}/var-volatile-log-journal.mount \
                ${systemd_system_unitdir}/var-lib-systemd-coredump.mount \
                ${systemd_system_unitdir}/var-lib-systemd-pstore.mount \
                ${systemd_system_unitdir}/systemd-pstore.service.d/10-segno.conf \
                ${bindir}/segno-pstore-keep \
                ${sysconfdir}/systemd/journald.conf.d/10-segno.conf \
                ${sysconfdir}/systemd/coredump.conf.d/10-segno.conf \
                ${sysconfdir}/tmpfiles.d/10-segno-coredump.conf \
                ${sysconfdir}/tmpfiles.d/10-segno-pstore.conf \
                ${sysconfdir}/systemd/system/serial-getty@ttyS0.service \
                ${sysconfdir}/systemd/system/serial-getty@ttyAMA0.service \
                ${sysconfdir}/tmpfiles.d/segno-runtime.conf \
                ${sysconfdir}/sysctl.d/60-segno-memory.conf"

python do_fetch:prepend() {
    if not d.getVar('SEGNO_BUNDLE_DIR'):
        bb.fatal("SEGNO_BUNDLE_DIR is unset. Point it at the prebuilt bundle dir "
                 "(build/appliance/bundle from deploy/rpi/build).")
}

do_install() {
    bundle="${SEGNO_BUNDLE_DIR}"
    segno_check_bundle_engine "${bundle}"
    # What ivi-homescreen runs: the assets, the AOT snapshot, the audio
    # engine and BoringSSL. Its icudtl.dat comes from flutter-engine-prebuilt, matching the
    # engine, and the config that names the two views from homescreen.toml.
    install -d ${D}/opt/segno/data ${D}/opt/segno/lib
    cp -R "${bundle}/data/flutter_assets" ${D}/opt/segno/data/
    install -m 0755 "${bundle}/lib/libapp.so" "${bundle}/lib/libsegno_engine.so" \
        "${bundle}/lib/libbssl_dart.so" \
        ${D}/opt/segno/lib/
    # cp -R keeps the host uid/gid; staged files must not carry the build
    # user's uid (do_package fails with "host contamination").
    chown -R root:root ${D}/opt/segno
    install -d ${D}${sysconfdir}/segno
    install -m 0644 ${UNPACKDIR}/homescreen.toml ${D}${sysconfdir}/segno/homescreen.toml

    install -d ${D}${bindir}
    install -m 0755 ${UNPACKDIR}/segno-kiosk-launch ${D}${bindir}/segno-kiosk-launch
    install -d ${D}${systemd_system_unitdir}
    install -m 0644 ${UNPACKDIR}/segno.service ${D}${systemd_system_unitdir}/segno.service

    install -m 0755 ${UNPACKDIR}/segno-screen-power ${D}${bindir}/segno-screen-power
    install -m 0644 ${UNPACKDIR}/segno-screen-power.service ${D}${systemd_system_unitdir}/segno-screen-power.service
    install -d ${D}${systemd_system_unitdir}/segno.service.d
    install -m 0644 ${UNPACKDIR}/30-segno-screen-power.conf ${D}${systemd_system_unitdir}/segno.service.d/30-segno-screen-power.conf

    # rtirq: oneshot that raises the USB (xhci) sound-card IRQ thread to SCHED_FIFO
    # (above the app's audio thread) so the interrupt delivering a period preempts
    # the thread consuming it. Only meaningful with threaded IRQs (PREEMPT_RT
    # force-threads them; threadirqs on the cmdline otherwise).
    install -m 0755 ${UNPACKDIR}/segno-rtirq ${D}${bindir}/segno-rtirq
    install -m 0644 ${UNPACKDIR}/segno-rtirq.service ${D}${systemd_system_unitdir}/segno-rtirq.service

    # data-grow: oneshot that expands the seeded 2 GiB /data partition (and its
    # MBR extended container) to fill the SD card, then resize2fs. Idempotent;
    # runs before segno.service. See segno-data-grow + wic/segno-tryboot.wks.in.
    install -m 0755 ${UNPACKDIR}/segno-data-grow ${D}${bindir}/segno-data-grow
    install -m 0644 ${UNPACKDIR}/segno-data-grow.service ${D}${systemd_system_unitdir}/segno-data-grow.service


    # Mount units: /boot = tryboot selector (autoboot.txt, for the RAUC backend),
    # /data = persistent app data (survives updates).
    install -m 0644 ${UNPACKDIR}/boot.mount ${D}${systemd_system_unitdir}/boot.mount
    install -m 0644 ${UNPACKDIR}/data.mount ${D}${systemd_system_unitdir}/data.mount

    # Crash evidence on /data (#438): the journal and coredump storage bind
    # mounts, the oneshot that creates their source directories, the check that
    # reports it when a mount did not land (because journald will not), and the
    # journald/coredump policy drop-ins. Nothing here writes to the A/B rootfs,
    # so an OS update cannot take the evidence with it.
    install -m 0644 ${UNPACKDIR}/segno-log-dirs.service ${D}${systemd_system_unitdir}/segno-log-dirs.service
    install -m 0755 ${UNPACKDIR}/segno-log-check ${D}${bindir}/segno-log-check
    install -m 0644 ${UNPACKDIR}/segno-log-check.service ${D}${systemd_system_unitdir}/segno-log-check.service
    install -m 0644 ${UNPACKDIR}/var-volatile-log-journal.mount ${D}${systemd_system_unitdir}/var-volatile-log-journal.mount
    install -m 0644 ${UNPACKDIR}/var-lib-systemd-coredump.mount ${D}${systemd_system_unitdir}/var-lib-systemd-coredump.mount
    install -d ${D}${sysconfdir}/systemd/journald.conf.d
    install -m 0644 ${UNPACKDIR}/journald-segno.conf ${D}${sysconfdir}/systemd/journald.conf.d/10-segno.conf
    install -d ${D}${sysconfdir}/systemd/coredump.conf.d
    install -m 0644 ${UNPACKDIR}/coredump-segno.conf ${D}${sysconfdir}/systemd/coredump.conf.d/10-segno.conf
    # 10- so it sorts before systemd's own systemd.conf, which is how a
    # tmpfiles line is overridden: earliest filename wins for a given path.
    install -d ${D}${sysconfdir}/tmpfiles.d
    install -m 0644 ${UNPACKDIR}/segno-coredump-retention.conf ${D}${sysconfdir}/tmpfiles.d/10-segno-coredump.conf

    # Kernel crash records on /data (#1437): the pstore bind mount, the tmpfiles
    # line that stops systemd deleting records after 14 days, and the
    # systemd-pstore drop-in that files each set of records in its own
    # directory. systemd-pstore itself comes from the systemd bbappend.
    install -m 0644 ${UNPACKDIR}/var-lib-systemd-pstore.mount ${D}${systemd_system_unitdir}/var-lib-systemd-pstore.mount
    install -m 0644 ${UNPACKDIR}/segno-pstore-retention.conf ${D}${sysconfdir}/tmpfiles.d/10-segno-pstore.conf
    install -m 0755 ${UNPACKDIR}/segno-pstore-keep ${D}${bindir}/segno-pstore-keep
    install -d ${D}${systemd_system_unitdir}/systemd-pstore.service.d
    install -m 0644 ${UNPACKDIR}/systemd-pstore-segno.conf ${D}${systemd_system_unitdir}/systemd-pstore.service.d/10-segno.conf

    # EEPROM check (SEG-25): logs each bootloader setting on the board that
    # differs from eeprom.conf. It never writes the EEPROM.
    install -m 0644 ${UNPACKDIR}/eeprom.conf ${D}${sysconfdir}/segno/eeprom.conf
    install -m 0755 ${UNPACKDIR}/segno-eeprom-check ${D}${bindir}/segno-eeprom-check
    install -m 0644 ${UNPACKDIR}/segno-eeprom-check.service ${D}${systemd_system_unitdir}/segno-eeprom-check.service

    # OTA update client: timer-driven check that polls the channel manifest on
    # segno.aquiles.dev and rauc-installs newer signed bundles (deferred activation).
    install -m 0755 ${UNPACKDIR}/segno-ota-check ${D}${bindir}/segno-ota-check
    install -m 0755 ${UNPACKDIR}/segno-update-ctl ${D}${bindir}/segno-update-ctl
    install -m 0644 ${UNPACKDIR}/segno-ota-check.service ${D}${systemd_system_unitdir}/segno-ota-check.service
    install -m 0644 ${UNPACKDIR}/segno-ota-check.timer ${D}${systemd_system_unitdir}/segno-ota-check.timer

    # Control Center host helpers (WiFi / brightness) — Flutter
    # shells out to these the same way it drives segno-update-ctl.
    install -m 0755 ${UNPACKDIR}/segno-wifi-ctl ${D}${bindir}/segno-wifi-ctl
    install -m 0755 ${UNPACKDIR}/segno-brightness-ctl ${D}${bindir}/segno-brightness-ctl

    # Touchscreen calibration. The app measures it and stores it through
    # segno-touch-ctl; the matrix is kept on /data and replayed into a udev
    # rule by segno-touch-persist at boot, so it survives an A/B rootfs update.
    # Which touchscreen drives which screen is homescreen.toml's touch_device.
    install -m 0755 ${UNPACKDIR}/segno-touch-ctl ${D}${bindir}/segno-touch-ctl
    install -m 0755 ${UNPACKDIR}/segno-touch-persist ${D}${bindir}/segno-touch-persist
    install -m 0644 ${UNPACKDIR}/segno-touch-persist.service ${D}${systemd_system_unitdir}/segno-touch-persist.service

    # Screen capture for remote checks (#1555): asks the app for a PNG of what
    # each screen draws and prints the paths under /data/capture.
    install -m 0755 ${UNPACKDIR}/segno-capture ${D}${bindir}/segno-capture

    # Removable USB storage (#1177). udev hands each USB filesystem to the
    # segno-usb-mount@ template, which mounts it and writes the JSON the app
    # watches; the app ejects by dropping a request file that the .path unit
    # serves. The template is started by udev and is deliberately NOT in
    # SYSTEMD_SERVICE; the eject service is activated by its .path unit and
    # has no [Install] section, so only the .path is enabled. util-linux
    # mount/umount/blkid are RDEPENDS: the helper passes per-filesystem
    # option strings and parses util-linux's error vocabulary, not busybox's.
    # util-linux flock serialises the helper's verbs (parallel attaches).
    install -m 0755 ${UNPACKDIR}/segno-usb-ctl ${D}${bindir}/segno-usb-ctl
    install -m 0644 ${UNPACKDIR}/segno-usb-mount@.service ${D}${systemd_system_unitdir}/segno-usb-mount@.service
    install -m 0644 ${UNPACKDIR}/segno-usb-eject.path ${D}${systemd_system_unitdir}/segno-usb-eject.path
    install -m 0644 ${UNPACKDIR}/segno-usb-eject.service ${D}${systemd_system_unitdir}/segno-usb-eject.service
    install -d ${D}${sysconfdir}/udev/rules.d
    install -m 0644 ${UNPACKDIR}/98-segno-usb-storage.rules \
        ${D}${sysconfdir}/udev/rules.d/98-segno-usb-storage.rules
    install -m 0644 ${UNPACKDIR}/98-segno-wifi-adapter.rules \
        ${D}${sysconfdir}/udev/rules.d/98-segno-wifi-adapter.rules
    install -m 0644 ${UNPACKDIR}/98-segno-rtirq.rules \
        ${D}${sysconfdir}/udev/rules.d/98-segno-rtirq.rules

    # Network configuration: Raspberry Pi OS's, plus what A/B needs (#1843).
    # docs/NETWORK_PARITY.md lists every piece against Pi OS.
    #
    # From Pi OS, verbatim: raspberrypi-net-mods' scan MAC address setting
    # (/usr/lib, as Pi OS ships it) and raspberrypi-sys-mods' rfkill default.
    # rfkill_default.conf starts every radio soft-blocked; NetworkManager
    # lifts the block at start unless Wi-Fi was switched off, and it keeps
    # that switch in /var/lib/NetworkManager, below. The regulatory domain is
    # on the kernel command line (cfg80211.ieee80211_regdom, kas), as
    # raspi-config sets it.
    install -d ${D}${nonarch_libdir}/NetworkManager/conf.d
    install -m 0644 ${UNPACKDIR}/rpi-no-scan-rand-mac-address.conf \
        ${D}${nonarch_libdir}/NetworkManager/conf.d/rpi-no-scan-rand-mac-address.conf
    install -d ${D}${sysconfdir}/modprobe.d
    install -m 0644 ${UNPACKDIR}/rfkill_default.conf \
        ${D}${sysconfdir}/modprobe.d/rfkill_default.conf
    # Power save off: the file raspi-config writes for "Wi-Fi power save:
    # disabled" (A12), with its name and contents. Pi OS leaves power save on
    # unless that option is chosen. The console runs on mains power, and the
    # radio's power save delays traffic the console receives (SSH, updates,
    # the internet check) until the radio next wakes.
    install -d ${D}${sysconfdir}/NetworkManager/conf.d
    install -m 0644 ${UNPACKDIR}/default-wifi-powersave-off.conf \
        ${D}${sysconfdir}/NetworkManager/conf.d/default-wifi-powersave-off.conf
    # A/B: saved networks and NetworkManager's state on /data, which no
    # update touches. segno-nm-persist.service creates both directories;
    # each file says what it keeps and why.
    install -m 0644 ${UNPACKDIR}/segno-keyfile-on-data.conf \
        ${D}${sysconfdir}/NetworkManager/conf.d/segno-keyfile-on-data.conf
    install -m 0644 ${UNPACKDIR}/segno-nm-persist.service \
        ${D}${systemd_system_unitdir}/segno-nm-persist.service
    install -m 0644 ${UNPACKDIR}/var-lib-NetworkManager.mount \
        ${D}${systemd_system_unitdir}/var-lib-NetworkManager.mount
    # The console reconnects by itself after a failed join or a drop (#1326,
    # #1337), which Pi OS does not do; segno-wifi-retry says why it is needed.
    install -m 0755 ${UNPACKDIR}/segno-wifi-retry ${D}${bindir}/segno-wifi-retry
    install -m 0644 ${UNPACKDIR}/segno-wifi-retry.service \
        ${D}${systemd_system_unitdir}/segno-wifi-retry.service
    # A runtime WiFi drop restarts the retry (#1337). NM runs dispatcher
    # scripts only when root-owned and not group/world-writable.
    install -d ${D}${sysconfdir}/NetworkManager/dispatcher.d
    install -m 0755 ${UNPACKDIR}/segno-wifi-dispatch \
        ${D}${sysconfdir}/NetworkManager/dispatcher.d/90-segno-wifi-retry

    # Units masked by symlinking to /dev/null. The directory has to exist
    # before anything links into it — putting a mask above this line is what
    # broke the first build after #464.
    install -d ${D}${sysconfdir}/systemd/system

    # Nothing on this board exposes /dev/ttyS0, so serial-getty@ttyS0 waits out
    # systemd's 90s device timeout on every boot — 90 seconds of a dark screen
    # on an appliance, for a console nobody uses (#464).
    ln -sf /dev/null ${D}${sysconfdir}/systemd/system/serial-getty@ttyS0.service
    # ttyAMA0 is the DIN MIDI port (#1228): a login prompt there would go out of
    # MIDI OUT, and take what MIDI IN receives.
    ln -sf /dev/null ${D}${sysconfdir}/systemd/system/serial-getty@ttyAMA0.service

    # meta-rauc's own rauc-mark-good.service is condition-gated on a rauc.slot
    # kernel argument the Pi tryboot backend never sets, so it is skipped every
    # boot and every update silently rolls back. This replaces it, behind a
    # health gate (#307).
    install -m 0755 ${UNPACKDIR}/segno-mark-good ${D}${bindir}/segno-mark-good
    install -m 0644 ${UNPACKDIR}/segno-mark-good.service \
        ${D}${systemd_system_unitdir}/segno-mark-good.service

    # Dropbear host keys on /data so A/B OTA does not rotate SSH identity
    # (#309), and the approved computers' keys, the only way in over SSH
    # (SEG-304). segno-usb-ctl runs segno-ssh-approve on each drive it mounts.
    install -m 0755 ${UNPACKDIR}/segno-ssh-persist ${D}${bindir}/segno-ssh-persist
    install -m 0755 ${UNPACKDIR}/segno-ssh-approve ${D}${bindir}/segno-ssh-approve
    install -m 0644 ${UNPACKDIR}/segno-ssh-persist.service \
        ${D}${systemd_system_unitdir}/segno-ssh-persist.service
    install -d ${D}${sysconfdir}/systemd/system/dropbear@.service.d
    install -d ${D}${sysconfdir}/systemd/system/dropbearkey.service.d
    install -m 0644 ${UNPACKDIR}/dropbear-segno.conf \
        ${D}${sysconfdir}/systemd/system/dropbear@.service.d/segno.conf
    install -m 0644 ${UNPACKDIR}/dropbear-segno.conf \
        ${D}${sysconfdir}/systemd/system/dropbearkey.service.d/segno.conf

    # brcmfmac: Raspberry Pi OS's options, roamoff=1 and
    # feature_disable=0x282000. The file says why each one is set.
    install -m 0644 ${UNPACKDIR}/brcmfmac.conf \
        ${D}${sysconfdir}/modprobe.d/brcmfmac.conf

    # /etc/segno: update channel + this build's version number.
    # Prefer SEGNO_UPDATE_CHANNEL (set by CI) over the static file default.
    # vardeps below force a rebuild when CI changes either stamp.
    install -d ${D}${sysconfdir}/segno
    printf '%s\n' "${SEGNO_UPDATE_CHANNEL}" > ${D}${sysconfdir}/segno/update-channel
    echo "${SEGNO_BUILD_VERSION}" > ${D}${sysconfdir}/segno/build-version

    # The runtime directories the USB storage service and the app share
    # (/run/segno/usb, /run/media/segno), created at boot.
    install -m 0644 ${UNPACKDIR}/segno-runtime.conf ${D}${sysconfdir}/tmpfiles.d/segno-runtime.conf

    # No memory compaction in advance: it makes audio callbacks late (SEG-330).
    install -d ${D}${sysconfdir}/sysctl.d
    install -m 0644 ${UNPACKDIR}/segno-memory-sysctl.conf ${D}${sysconfdir}/sysctl.d/60-segno-memory.conf
}

# Rebuild when CI stamps a new version/channel (otherwise sstate can leave a
# stale /etc/segno/* from a prior package).
do_install[vardeps] += "SEGNO_BUILD_VERSION SEGNO_UPDATE_CHANNEL FLUTTER_ENGINE_COMMIT"

# The image runs the bundle's AOT snapshot (lib/libapp.so) on
# flutter-engine-prebuilt's engine. A snapshot only loads on the exact engine
# it was compiled for, and a
# mismatch builds, installs and boots, then dies on the device before the first
# frame. The build records `flutter --version --machine` in the bundle
# (segno-build.sh), so compare the engine it names with the one this image
# ships, here, where it costs seconds instead of a bench session.
segno_check_bundle_engine() {
    bundle="$1"
    for f in data/flutter_assets data/flutter_assets/NativeAssetsManifest.json \
             lib/libapp.so lib/libsegno_engine.so lib/libbssl_dart.so \
             flutter-version.json; do
        [ -e "${bundle}/$f" ] || bbfatal "SEGNO_BUNDLE_DIR=${bundle} has no $f"
    done
    revision=$(sed -n 's/.*"engineRevision"[[:space:]]*:[[:space:]]*"\([0-9a-f]*\)".*/\1/p' \
        "${bundle}/flutter-version.json")
    if [ "$revision" != "${FLUTTER_ENGINE_COMMIT}" ]; then
        bbfatal "The bundle was built on Flutter engine '$revision', but the image ships engine ${FLUTTER_ENGINE_COMMIT} (Flutter ${FLUTTER_ENGINE_VERSION}). Build the bundle with Flutter ${FLUTTER_ENGINE_VERSION}."
    fi
}
# The prebuilt bundle is read from outside SRC_URI, so bitbake has to be told
# it is an input or shared state would reuse a stale package. Today the
# version stamp above happens to re-run this task on every release; this
# makes the binaries themselves part of the signature, so a rebuild of the
# same version with a different app cannot ship the old one.
do_install[file-checksums] += "${SEGNO_BUNDLE_DIR}/:True"
