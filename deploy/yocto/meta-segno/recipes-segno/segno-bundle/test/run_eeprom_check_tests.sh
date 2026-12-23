#!/usr/bin/env bash
# Tests for `segno-eeprom-check` (SEG-25).
#
# The check compares the board's bootloader settings with the image's
# eeprom.conf. `vcgencmd` is stubbed, so what is asserted is the comparison,
# what it logs, and the wiring that ships it. Only a board shows that the real
# vcgencmd answers. TEST_SHELL picks the shell the script runs under (CI runs
# bash and dash).
set -uo pipefail

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
FILES_DIR="$here/../files"
SCRIPT="$FILES_DIR/segno-eeprom-check"
CONF="$FILES_DIR/eeprom.conf"
UNIT="$FILES_DIR/segno-eeprom-check.service"
BB="$here/../segno-bundle.bb"
RASPI_UTILS="$here/../../../recipes-devtools/raspi-utils/raspi-utils_%.bbappend"

pass=0
fail=0

check() {
    local label=$1 expected=$2 actual=$3
    if [ "$expected" = "$actual" ]; then
        echo "  ok   $label"
        pass=$((pass + 1))
    else
        echo "  FAIL $label (expected '$expected', got '$actual')"
        fail=$((fail + 1))
    fi
}

work=$(mktemp -d "${TMPDIR:-/tmp}/eeprom-check-test.XXXXXX")
trap 'rm -rf "$work"' EXIT

cat > "$work/vcgencmd" <<STUB
#!/bin/sh
echo "\$*" >> "$work/calls"
cat "$work/answer"
exit "\$(cat "$work/status")"
STUB
chmod +x "$work/vcgencmd"

# Run the check on a board whose vcgencmd prints stdin and exits with $1.
run_check() {
    cat > "$work/answer"
    echo "${1:-0}" > "$work/status"
    : > "$work/calls"
    SEGNO_EEPROM_CONF="${conf:-$CONF}" SEGNO_VCGENCMD="$work/vcgencmd" \
        "${TEST_SHELL:-sh}" "$SCRIPT" 2> "$work/stderr"
    rc=$?
}

said() { grep -qF -- "$1" "$work/stderr" && echo yes || echo no; }
drift_lines() { grep -c 'EEPROM drift:' "$work/stderr"; }

echo "a board with the expected settings"
run_check <<'BOARD'
[all]
BOOT_UART=1
BOOT_ORDER=0xf416
PSU_MAX_CURRENT=5000
BOARD
check "exits 0" 0 "$rc"
check "logs no drift" 0 "$(drift_lines)"
check "says the settings match" yes "$(said "the EEPROM settings match")"
check "only reads the config" bootloader_config "$(cat "$work/calls")"

echo "a new board"
run_check <<'BOARD'
[all]
BOOT_UART=1
BOOT_ORDER=0xf461
NET_INSTALL_AT_POWER_ON=1
BOARD
check "fails" 1 "$rc"
check "logs one line per setting that differs" 3 "$(drift_lines)"
check "names the boot order" yes "$(said "BOOT_ORDER is 0xf461, expected 0xf416")"
check "names the missing supply current" yes \
    "$(said "PSU_MAX_CURRENT is not set, expected 5000")"
check "names the network install screen" yes \
    "$(said "NET_INSTALL_AT_POWER_ON is 1, expected 0")"

echo "the same settings, written differently"
printf '# a comment\r\nBOOT_ORDER = 0xF416\r\nPSU_MAX_CURRENT=5000\r\nBOOT_UART=1\r\nNET_INSTALL_AT_POWER_ON=0\r\n' |
    { run_check; echo "$rc" > "$work/rc"; }
check "exits 0" 0 "$(cat "$work/rc")"

echo "settings under filters"
run_check <<'BOARD'
[all]
BOOT_UART=1
BOOT_ORDER=0xf461
PSU_MAX_CURRENT=5000
[pi5]
BOOT_ORDER=0xf416
[gpio7=0]
BOOT_ORDER=0xf1
NET_INSTALL_AT_POWER_ON=1
BOARD
check "[pi5] overrides [all], other filters do not count" 0 "$rc"

echo "a commented-out setting"
run_check <<'BOARD'
[all]
BOOT_UART=1
#BOOT_ORDER=0xf416
PSU_MAX_CURRENT=5000
BOARD
check "is not set" yes "$(said "BOOT_ORDER is not set, expected 0xf416")"

# vcgencmd prints these on stdout, and exits 0 after the ioctl error.
echo "the EEPROM cannot be read"
for answer in "Can't open device file: /dev/vcio" "ioctl_set_msg failed:-1" \
    'error=1 error_msg="Command not registered"' ""; do
    for status in 0 255; do
        run_check "$status" <<< "$answer"
        check "fails on '$answer' ($status)" 1 "$rc"
        check "does not call it drift" 0 "$(drift_lines)"
        check "says so" yes "$(said "cannot read the board's EEPROM settings")"
    done
done

echo "no expected settings"
conf="$work/missing.conf" run_check <<< "BOOT_ORDER=0xf416"
check "fails" 1 "$rc"
check "says so" yes "$(said "cannot read the expected settings")"

echo "the wiring"
has() { grep -qE -- "$1" "$2" && echo yes || echo no; }
check "the unit is enabled" yes \
    "$(has '^SYSTEMD_SERVICE.*[" ]segno-eeprom-check\.service[" ]' "$BB")"
for file in eeprom.conf segno-eeprom-check segno-eeprom-check.service; do
    check "$file is in SRC_URI" yes "$(has "file://$file " "$BB")"
    check "$file is installed" yes "$(has "UNPACKDIR\}/$file " "$BB")"
done
check "nothing in the boot waits for it" yes "$(has '^After=multi-user\.target$' "$UNIT")"
check "a hung read ends" yes "$(has '^TimeoutStartSec=[0-9]+$' "$UNIT")"
check "the image builds vcgencmd" yes \
    "$(has '^OECMAKE_TARGET_COMPILE:append = ".* vcgencmd/all"' "$RASPI_UTILS")"
check "and installs it" yes \
    "$(has '^OECMAKE_TARGET_INSTALL:append = ".* vcgencmd/install"' "$RASPI_UTILS")"
check "and ships its bash completion (do_package fails otherwise)" yes \
    "$(has '^FILES:\$\{PN\}:append = ".*/completions/vcgencmd"' "$RASPI_UTILS")"

echo
echo "eeprom-check: $pass passed, $fail failed"
[ "$fail" -eq 0 ] || exit 1
echo "ALL PASSED"
