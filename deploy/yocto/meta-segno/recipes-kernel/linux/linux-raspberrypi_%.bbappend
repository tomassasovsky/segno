# Segno appliance: build the Pi 5 kernel with PREEMPT_RT for glitch-free
# low-latency live looping. linux-raspberrypi is a kernel-yocto (kmeta) recipe, so
# a plain .cfg fragment in SRC_URI is merged into the config automatically (same
# mechanism as the stock powersave.cfg). rt.cfg selects CONFIG_PREEMPT_RT, which is
# selectable on the 6.12 kernel pinned in kas-segno-common.yml (arm64 gains
# ARCH_SUPPORTS_RT at ~6.12; it is NOT selectable on 6.6).
#
# Applies to PN=linux-raspberrypi (raspberrypi5); the 32-bit v7 recipe has a
# different PN and is untouched.
FILESEXTRAPATHS:prepend := "${THISDIR}/files:"

SRC_URI += "file://rt.cfg"

# Freeze recovery (#1437): pstore pinned on, reboot on panic, lockup detectors
# that panic, hung-task detection that only logs. The reasons are in the file.
SRC_URI += "file://freeze-recovery.cfg"

# A picture for one screen no longer waits for the other screen's refresh,
# which made the main screen miss its own (SEG-251).
SRC_URI += "file://0001-drm-vc4-don-t-wait-for-the-other-output-before-a-flip.patch"

# Asking the GPU driver whether a buffer is free no longer sleeps for up to 4 ms
# on the thread that draws (SEG-251).
SRC_URI += "file://0002-drm-v3d-don-t-sleep-when-asked-whether-a-BO-is-idle.patch"

# Each work queue of the USB Wi-Fi adapter's driver gets a cpumask of its own,
# which segno-rtirq sets (SEG-347).
SRC_URI += "file://0003-wifi-rtw88-let-user-space-place-the-work-queues.patch"
