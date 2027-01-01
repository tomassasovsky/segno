#!/usr/bin/env bash
# Tests for segno-rtirq (SEG-347): which USB interrupt thread gets which core
# and priority, and where the Wi-Fi driver's work queues go.
#
# /sys and /proc are trees in a temporary directory, laid out as on the Pi 5
# and the Pi 4. chrt and taskset are stubs that write down what they are asked.
set -uo pipefail

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
RTIRQ="$here/../files/segno-rtirq"
TEST_SHELL="${TEST_SHELL:-sh}"

pass=0
fail=0
check() {
    if [ "$2" = "$3" ]; then
        echo "  ok   $1"
        pass=$((pass + 1))
    else
        echo "  FAIL $1"
        echo "       expected: $2"
        echo "       got:      $3"
        fail=$((fail + 1))
    fi
}

# controller <n> <bus> <bus>: controller n with its two USB buses.
controller() {
    mkdir -p "$work/sys/devices/xhci-hcd.$1/usb$2" "$work/sys/devices/xhci-hcd.$1/usb$3"
}
# usb_device <n> <bus> <name>: an interface on that bus.
usb_device() {
    mkdir -p "$work/sys/devices/xhci-hcd.$1/usb$2/$3"
    ln -s "../../../devices/xhci-hcd.$1/usb$2/$3" "$work/sys/bus/usb/devices/$3"
}
# card <n> <device's path below devices/> <pcm|midi>
card() {
    mkdir -p "$work/sys/class/sound/card$1"
    ln -s "../../../devices/$2" "$work/sys/class/sound/card$1/device"
    [ "$3" = pcm ] && mkdir "$work/sys/class/sound/card$1/pcmC$1D0p"
    return 0
}
# adapter <n> <bus> <name>: a Wi-Fi adapter, with the queues of its driver.
adapter() {
    usb_device "$1" "$2" "$3"
    for q in rtw88_usb_rx rtw88_usb_tx rtw88_tx; do
        mkdir "$work/sys/devices/virtual/workqueue/$q-$3"
        echo f > "$work/sys/devices/virtual/workqueue/$q-$3/cpumask"
    done
}
thread() {
    mkdir "$work/proc/$1"
    echo "$2" > "$work/proc/$1/comm"
}

setup() {
    work=$(mktemp -d "${TMPDIR:-/tmp}/rtirq-test.XXXXXX")
    mkdir -p "$work/bin" "$work/proc" "$work/sys/class/sound" \
        "$work/sys/bus/usb/devices" "$work/sys/devices/virtual/workqueue/writeback"
    echo f > "$work/sys/devices/virtual/workqueue/cpumask"
    echo f > "$work/sys/devices/virtual/workqueue/writeback/cpumask"
    # chrt -f -p <prio> <pid>; taskset -pc <core> <pid>
    printf '#!/bin/sh\necho "$3" > "%s/prio-$4"\n' "$work" > "$work/bin/chrt"
    printf '#!/bin/sh\necho "$2" > "%s/core-$3"\n' "$work" > "$work/bin/taskset"
    chmod +x "$work/bin/chrt" "$work/bin/taskset"
}
# The Pi 5: two controllers, and the sound card on the second.
pi5() {
    controller 0 1 2
    controller 1 3 4
    usb_device 1 3 3-1:1.0
    card 2 xhci-hcd.1/usb3/3-1:1.0 pcm
    mkdir -p "$work/sys/devices/hdmi"
    card 0 hdmi pcm
    thread 122 irq/139-xhci-hcd:usb1
    thread 123 irq/144-xhci-hcd:usb3
    thread 200 irq/150-mmc0
}
run() {
    PATH="$work/bin:$PATH" SEGNO_RTIRQ_SYS="$work/sys" SEGNO_RTIRQ_PROC="$work/proc" \
        $TEST_SHELL "$RTIRQ" > "$work/out" 2>&1
    rc=$?
}
# "<core>/<priority>" of a thread, "-" for what was not set.
placed() {
    echo "$(cat "$work/core-$1" 2>/dev/null || echo -)/$(cat "$work/prio-$1" 2>/dev/null || echo -)"
}
masks() { cat "$work"/sys/devices/virtual/workqueue/rtw88*/cpumask | tr '\n' ' '; }
teardown() { rm -rf "$work"; }

echo "segno-rtirq ($TEST_SHELL)"

setup; pi5; adapter 0 1 1-2.4:1.0; run
check "the sound card's thread: core 0, above the audio thread" 0/90 "$(placed 123)"
check "the Wi-Fi adapter's thread: core 1, below the effects" 1/60 "$(placed 122)"
check "the adapter's queues go with it" "2 2 2 " "$(masks)"
check "other unbound work stays where it was" "f f" \
    "$(cat "$work/sys/devices/virtual/workqueue/cpumask") $(cat "$work/sys/devices/virtual/workqueue/writeback/cpumask")"
check "an interrupt that is not USB is left alone" -/- "$(placed 200)"
check "exit code" 0 "$rc"
teardown

setup; pi5; adapter 1 3 3-2:1.0; run
check "adapter beside the sound card: the card's thread stays" 0/90 "$(placed 123)"
check "adapter beside the sound card: so do the queues" "f f f " "$(masks)"
teardown

setup; pi5; adapter 0 2 2-1:1.0; run
check "adapter on the USB 3 bus: the thread is the same one" 1/60 "$(placed 122)"
teardown

setup; pi5; adapter 0 1 1-2.4:1.0; usb_device 0 1 1-1:1.0
card 3 xhci-hcd.0/usb1/1-1:1.0 midi; run
check "a MIDI keyboard beside the adapter is not a sound card" 1/60 "$(placed 122)"
teardown

setup; pi5; run
check "no adapter: both threads as before" "0/90 0/90" "$(placed 122) $(placed 123)"
check "no adapter: exit code" 0 "$rc"
teardown

# The adapter's thread was moved; then the sound card was plugged in beside it.
setup; pi5; adapter 0 1 1-2.4:1.0; run
usb_device 0 1 1-1:1.0; card 4 xhci-hcd.0/usb1/1-1:1.0 pcm; run
check "a sound card that comes to the adapter's side takes the thread back" 0/90 "$(placed 122)"
check "and the queues" "f f f " "$(masks)"
teardown

setup; controller 0 1 2; usb_device 0 1 1-1:1.0; card 1 xhci-hcd.0/usb1/1-1:1.0 pcm
adapter 0 1 1-2:1.0; thread 90 irq/37-xhci_hcd; run
check "one controller, no bus in the thread's name (Pi 4)" 0/90 "$(placed 90)"
check "and its queues stay" "f f f " "$(masks)"
teardown

setup; run
check "no USB at all: exit code" 0 "$rc"
check "no USB at all: it says so" 1 "$(grep -c "no threaded USB IRQ" "$work/out")"
teardown

# What the script relies on elsewhere in the image.
layer=$here/../../..
patch=$layer/recipes-kernel/linux/files/0003-wifi-rtw88-let-user-space-place-the-work-queues.patch
check "the kernel's patch names the queues the script looks for" 3 \
    "$(grep -cE '^\+.*alloc_workqueue\("rtw88_(usb_rx|usb_tx|tx)-%s"' "$patch")"
check "and gives each a cpumask" 3 "$(grep -c '^+.*WQ_SYSFS' "$patch")"
check "the kernel recipe applies it" 1 \
    "$(grep -c "^SRC_URI += \"file://${patch##*/}\"" "$layer/recipes-kernel/linux/linux-raspberrypi_%.bbappend")"
check "the rule waits for the card's PCM, which the script looks for" 1 \
    "$(grep -c '^ACTION=="add", SUBSYSTEM=="sound", KERNEL=="pcmC\*"' "$here/../files/98-segno-rtirq.rules")"
check "the rule is installed" 1 \
    "$(grep -c 'install -m 0644 .*98-segno-rtirq.rules' "$here/../segno-bundle.bb")"

echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
