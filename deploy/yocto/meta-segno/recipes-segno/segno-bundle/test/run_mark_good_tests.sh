#!/usr/bin/env bash
# TRIAL IMAGE ONLY: tests of the guard that takes segno-mark-good's place.
#
# Time is a file: the sleep stub moves it on, and a script of "<second> <state>"
# lines says what the network does at that moment.
set -uo pipefail
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
GUARD="$here/../files/segno-mark-good"
TEST_SHELL="${TEST_SHELL:-sh}"
pass=0
fail=0
check() {
    if [ "$2" = "$3" ]; then echo "  ok   $1"; pass=$((pass + 1))
    else echo "  FAIL $1 (expected '$2', got '$3')"; fail=$((fail + 1)); fi
}
setup() {
    work=$(mktemp -d "${TMPDIR:-/tmp}/trial-guard.XXXXXX")
    mkdir -p "$work/bin" "$work/net/wlan1" "$work/net/eth0"
    : > "$work/net/wlan1/phy80211"
    : > "$work/calls"
    echo "${START:-20}.00 1" > "$work/uptime"
    printf '[all]\ntryboot_a_b=1\nboot_partition=3\n[tryboot]\nboot_partition=2\n' > "$work/autoboot"
    echo "${BOOTED:-2}" > "$work/booted"
    printf '%s\n' "$1" > "$work/plan"
    # What the plan says now: up, or the part that is missing.
    cat > "$work/bin/state" <<S
#!/bin/sh
read -r t _ < "$work/uptime"
awk -v t="\${t%%.*}" '\$1 <= t { s = \$2 } END { print s }' "$work/plan"
S
    cat > "$work/bin/ip" <<S
#!/bin/sh
s=\$("$work/bin/state")
case "\$*" in
    *addr*) [ "\$s" = noaddr ] || [ "\$s" = gone ] || echo "4: wlan1 inet 10.0.0.9/24" ;;
    *route*) [ "\$s" = noroute ] || [ "\$s" = gone ] || echo "default via 10.0.0.1 src 10.0.0.9 metric 600" ;;
esac
S
    cat > "$work/bin/ping" <<S
#!/bin/sh
echo "ping \$*" >> "$work/pings"
[ "\$("$work/bin/state")" = stuck ] && exec /bin/sleep 20
[ "\$("$work/bin/state")" = up ]
S
    cat > "$work/bin/systemctl" <<S
#!/bin/sh
read -r t _ < "$work/uptime"
echo "\$* @\${t%%.*}" >> "$work/calls"
[ "\$*" = "reboot" ] && [ -z "${HANG:-}" ] && kill "\$(cat "$work/pid")"
[ "\$*" = "reboot --force" ] && [ "${HANG:-}" != hard ] && kill "\$(cat "$work/pid")"
exit 0
S
    cat > "$work/bin/fdtget" <<S
#!/bin/sh
[ -s "$work/booted" ] && cat "$work/booted"
S
    # The end of the test's time ends the guard too.
    cat > "$work/bin/sleep" <<S
#!/bin/sh
# One second is the wait for a check. It takes time only when the check hangs.
if [ "\$1" = 1 ]; then
    /bin/sleep 0.03
    [ "\$("$work/bin/state")" = stuck ] || exit 0
fi
read -r t _ < "$work/uptime"
t=\$((\${t%%.*} + \$1))
echo "\$t.00 1" > "$work/uptime"
carrier=1
[ "\$("$work/bin/state")" = nocarrier ] && carrier=0
echo \$carrier > "$work/net/wlan1/carrier"
[ "\$t" -lt "${UNTIL:-500}" ] || kill "\$(cat "$work/pid")"
S
    chmod +x "$work"/bin/*
    echo 1 > "$work/net/wlan1/carrier"
    [ "$(PATH="$work/bin:$PATH" state)" = nocarrier ] && echo 0 > "$work/net/wlan1/carrier"
    SEGNO_SYSTEMCTL="$work/bin/systemctl" SEGNO_FDTGET="$work/bin/fdtget" SEGNO_FDT=x \
        SEGNO_IP="$work/bin/ip" SEGNO_PING="$work/bin/ping" SEGNO_SLEEP="$work/bin/sleep" \
        SEGNO_AUTOBOOT="$work/autoboot" SEGNO_UPTIME="$work/uptime" SEGNO_NET="$work/net" \
        SEGNO_RUN="$work" SEGNO_SYSRQ="$work/sysrq" \
        sh -c 'echo $$ > "$1/pid"; exec "$2" "$3"' _ "$work" "$TEST_SHELL" "$GUARD" \
        > "$work/log" 2>&1
    rc=$?
    calls=$(tr '\n' ' ' < "$work/calls")
}
end() { rm -rf "$work"; unset START BOOTED HANG UNTIL; }

echo "trial guard ($TEST_SHELL)"
setup "0 up"; check "Wi-Fi up all along: it stays" "" "$calls"; end
for what in nocarrier noaddr noroute noping gone; do
    setup "0 $what"; check "never up ($what): back 4 minutes after the boot" 1 "$(grep -cE "^reboot @2[45]" "$work/calls")"; end
done
setup "$(printf '0 gone\n200 up')"; check "up late, after 200 s: it stays" "" "$calls"; end
setup "$(printf '0 gone\n300 up')"; check "up too late, after 300 s: back at 240" "reboot @240 " "$calls"; end
setup "$(printf '0 gone\n60 up\n100 gone')"; check "up, then gone for good: back 4 minutes later" "reboot @335 " "$calls"; end
setup "$(printf '0 up\n100 gone\n280 up')"; check "gone for 3 minutes (adapter replugged): it stays" "" "$calls"; end
UNTIL=900 setup "$(printf '0 up\n400 noping')"; check "the router stops answering much later: back" "reboot @635 " "$calls"; end
setup "$(printf '0 up\n50 gone\n250 up\n255 gone\n455 up')"; check "two short losses do not add up" "" "$calls"; end
HANG=1 setup "0 gone"; check "the orderly restart hangs: forced after 2 minutes" "reboot @240 reboot --force @360 " "$calls"; end
HANG=hard setup "0 gone"; check "that hangs too: the board is reset, 4 minutes after the first try" "reboot @240 reboot --force @360 b" "$calls$(cat "$work/sysrq")"; end
setup "0 stuck"; check "the check itself hangs in the kernel: back all the same" 1 "$(grep -cE '^reboot @2[45]' "$work/calls")"; end
BOOTED=3 setup "0 gone"; check "on a committed slot: never restarts" "0 " "$rc $calls"; end
UNTIL=2000 START=900 setup "0 gone"; check "a guard started again late gets its own 4 minutes" "reboot @1140 " "$calls"; end
setup "0 up"; check "asks the router, through the Wi-Fi" "ping -c 1 -W 2 -I wlan1 10.0.0.1" "$(head -n 1 "$work/pings")"; end
BOOTED=" " setup "0 gone"; check "cannot tell which slot this is: taken for a trial" "reboot @240 " "$calls"; end
check "nothing in the image commits this slot" "" \
    "$(grep -vE '^[[:space:]]*#' "$GUARD" | grep -E 'mark-good|rauc')"
echo "$pass passed, $fail failed"
[ "$fail" -eq 0 ]
