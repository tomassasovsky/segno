#!/usr/bin/env bash
# Tests for the install attempt marker of `segno-update-ctl install`, and its
# `attempt` / `clear-attempt` verbs (#1270 Part 7).
#
# An install cut off by a power loss or a stopped service used to leave no
# trace: nothing staged, nothing said, and the Updates page simply offered the
# build again. The helper now records the version it is installing at
# /data/segno/update-attempt before the download, and the app reads it back
# at the next start to show "Update paused". What is asserted here is the
# marker's whole life:
#
#   - a successful install removes it (the staged marker speaks instead);
#   - a failed install removes it (a failure is reported there and then);
#   - a SIGTERM during the download, the checksum or the rauc install LEAVES
#     it, removes the work dir, stages nothing, and stops at once rather than
#     when the running command ends; during the manifest fetch no attempt has
#     begun yet;
#   - `attempt` prints it as JSON, and `clear-attempt` forgets it.
#
# The appliance's /bin/sh is busybox ash; the script under test is run via
# TEST_SHELL (default `sh`) so CI can prove it under bash,
# dash AND busybox ash.
set -uo pipefail

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
CTL="$here/../files/segno-update-ctl"
SHELL_UNDER_TEST="${TEST_SHELL:-sh}"

real_sha256sum=$(command -v sha256sum)

pass=0
fail=0

# Stubs: a rauc that "installs", and a curl that copies file:// URLs — or,
# with CURL_MODE=fail, fails the bundle download. With HANG=manifest, bundle,
# sum or rauc, that step's command writes its pid to "$work/hung" and blocks,
# so the test can kill the helper there.
setup() {
    work=$(mktemp -d "${TMPDIR:-/tmp}/update-attempt-test.XXXXXX")
    mkdir -p "$work/state" "$work/bin" "$work/tmp" "$work/channel/production"
    echo "boot-a" > "$work/boot_id"
    echo "0.6.0" > "$work/state/build-version"

    # `rauc status` answers from "$work/rauc-status.json" (a test writes
    # it with slot_status), and fails when there is none.
    cat > "$work/bin/rauc" <<STUB
#!/bin/sh
if [ "\$1" = status ]; then
    cat "$work/rauc-status.json" 2>/dev/null || exit 1
    exit 0
fi
if [ "\${HANG:-}" = rauc ]; then
    echo " 50% Copying image"
    echo \$\$ > "$work/hung"
    exec sleep 30
fi
echo "100% installing done."
exit 0
STUB
    chmod +x "$work/bin/rauc"
    # RAUC's D-Bus Operation (#1498): idle unless a test writes
    # "$work/operation".
    cat > "$work/bin/busctl" <<STUB
#!/bin/sh
printf 's "%s"\\n' "\$(cat "$work/operation" 2>/dev/null || echo idle)"
STUB
    chmod +x "$work/bin/busctl"

    cat > "$work/bin/curl" <<STUB
#!/bin/sh
out=""; url=""
while [ \$# -gt 0 ]; do
    case "\$1" in
        -o) out=\$2; shift 2 ;;
        --max-time) shift 2 ;;
        -*) shift ;;
        *) url=\$1; shift ;;
    esac
done
case "\$url" in
    *.raucb)
        case "\${CURL_MODE:-ok}" in
            fail) exit 22 ;;
        esac
        step=bundle ;;
    *) step=manifest ;;
esac
if [ "\${HANG:-}" = "\$step" ]; then
    echo \$\$ > "$work/hung"
    exec sleep 30
fi
cp "\${url#file://}" "\$out"
STUB
    chmod +x "$work/bin/curl"

    cat > "$work/bin/sha256sum" <<STUB
#!/bin/sh
if [ "\${HANG:-}" = sum ]; then
    echo \$\$ > "$work/hung"
    exec sleep 30
fi
exec "$real_sha256sum" "\$@"
STUB
    chmod +x "$work/bin/sha256sum"

    printf 'bundle-bytes\n' > "$work/channel/production/segno-0.7.0.raucb"
    bundle_sha=$(sha256sum "$work/channel/production/segno-0.7.0.raucb" | cut -d' ' -f1)
    cat > "$work/channel/production/manifest.json" <<JSON
{ "version": "0.7.0", "bundle": "segno-0.7.0.raucb",
  "sha256": "$bundle_sha", "channel": "production" }
JSON
}

teardown() { rm -rf "$work"; }

# Exports every path the helper reads, pointed into the fixture.
ctl_env() {
    export SEGNO_UPDATE_BASE="file://$work/channel" \
        SEGNO_CHANNEL_FILE="/nonexistent" \
        SEGNO_CHANNEL_OVERRIDE_FILE="/nonexistent" \
        SEGNO_VERSION_FILE="$work/state/build-version" \
        SEGNO_STAGED_FILE="$work/state/ota-staged-version" \
        SEGNO_STAGED_BOOT_ID_FILE="$work/state/ota-staged-boot-id" \
        SEGNO_BOOT_ID_FILE="$work/boot_id" \
        SEGNO_PENDING_FLAG="$work/state/update-pending" \
        SEGNO_UPDATE_ATTEMPT_FILE="$work/state/segno/update-attempt" \
        SEGNO_MOUNTS_FILE="/nonexistent" \
        TMPDIR="$work/tmp" \
        PATH="$work/bin:$PATH"
}

# Runs the helper; "$@" is the verb and its args. A subshell that execs the
# helper, so a backgrounded call's $! is the helper itself.
ctl() ( ctl_env; exec "$SHELL_UNDER_TEST" "$CTL" "$@" )

check() {
    local label=$1 expected=$2 actual=$3
    if [ "$expected" = "$actual" ]; then
        echo "  ok   $label"
        pass=$((pass + 1))
    else
        echo "  FAIL $label (expected '$expected', got '$actual')"
        [ -s "$work/stderr" ] && sed 's/^/       | /' "$work/stderr"
        fail=$((fail + 1))
    fi
}

attempt() { cat "$work/state/segno/update-attempt" 2>/dev/null; }
has_attempt() { [ -f "$work/state/segno/update-attempt" ] && echo yes || echo no; }
attempt_boot() { cat "$work/state/segno/update-attempt-boot-id" 2>/dev/null; }
staged() { cat "$work/state/ota-staged-version" 2>/dev/null; }
has_file() { [ -e "$1" ] && echo yes || echo no; }

# An attempt as the helper records it: the version, and the boot it began in.
write_attempt() {
    mkdir -p "$work/state/segno"
    echo "$1" > "$work/state/segno/update-attempt"
    echo "$2" > "$work/state/segno/update-attempt-boot-id"
}

# What `rauc status --detailed --output-format=json` prints on a console
# booted from slot A: the inactive group (firmware.1, rootfs.1) carries
# STATUS for VERSION, written at TIMESTAMP; the booted group an old 0.6.0.
# FIRMWARE_STATUS defaults to STATUS.
write_rauc_status() {
    local status=$1 version=$2 timestamp=$3 firmware_status=${4:-$1}
    cat > "$work/rauc-status.json" <<JSON
{"compatible":"segno-rpi5","booted":"A","boot_primary":"rootfs.1",
 "slots":[
  {"firmware.0":{"class":"firmware","state":"active","parent":"rootfs.0",
    "slot_status":{"bundle":{"version":"0.6.0"},"status":"ok",
      "installed":{"timestamp":"2026-01-01T00:00:00Z","count":1}}}},
  {"rootfs.0":{"class":"rootfs","state":"booted","bootname":"A",
    "slot_status":{"bundle":{"version":"0.6.0"},"status":"ok",
      "installed":{"timestamp":"2026-01-01T00:00:00Z","count":1}}}},
  {"firmware.1":{"class":"firmware","state":"inactive","parent":"rootfs.1",
    "slot_status":{"bundle":{"version":"$version"},"status":"$firmware_status",
      "installed":{"timestamp":"$timestamp","count":2}}}},
  {"rootfs.1":{"class":"rootfs","state":"inactive","bootname":"B",
    "slot_status":{"bundle":{"version":"$version"},"status":"$status",
      "installed":{"timestamp":"$timestamp","count":2}}}}
 ]}
JSON
}

now_utc() { date -u +%Y-%m-%dT%H:%M:%SZ; }
work_dirs() { find "$work/tmp" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' '; }

echo "a successful install leaves no attempt marker"
setup
ctl install >"$work/stdout" 2>"$work/stderr"; rc=$?
check "exits 0" 0 "$rc"
check "stages the version" "0.7.0" "$(cat "$work/state/ota-staged-version" 2>/dev/null)"
check "removes the attempt marker" no "$(has_attempt)"
check "removes its work dir" 0 "$(work_dirs)"
check "ends on PROGRESS 100" "PROGRESS 100" "$(tail -n1 "$work/stdout")"
teardown

echo "a failed download removes the attempt marker"
setup
CURL_MODE=fail ctl install >/dev/null 2>"$work/stderr"; rc=$?
check "exits non-zero" 1 "$rc"
check "removes the attempt marker" no "$(has_attempt)"
check "stages nothing" no "$([ -f "$work/state/ota-staged-version" ] && echo yes || echo no)"
check "removes its work dir" 0 "$(work_dirs)"
teardown

echo "a failed rauc install removes the attempt marker"
setup
printf '#!/bin/sh\necho "rauc: refused"\nexit 1\n' > "$work/bin/rauc"
ctl install >/dev/null 2>"$work/stderr"; rc=$?
check "exits non-zero" 1 "$rc"
check "removes the attempt marker" no "$(has_attempt)"
check "stages nothing" no "$([ -f "$work/state/ota-staged-version" ] && echo yes || echo no)"
teardown

echo "nothing newer: no attempt is recorded at all"
setup
echo "0.7.0" > "$work/state/build-version"
ctl install >/dev/null 2>"$work/stderr"; rc=$?
check "exits non-zero" 1 "$rc"
check "writes no attempt marker" no "$(has_attempt)"
teardown

# Starts an install that blocks at the step $1, sends the helper SIGTERM, and
# checks that it stops at once, takes the blocked command with it and stages
# nothing.
terminate_during() {
    ( ctl_env; export HANG=$1; exec "$SHELL_UNDER_TEST" "$CTL" install ) \
        >/dev/null 2>"$work/stderr" &
    helper=$!
    for _ in $(seq 1 100); do
        [ -s "$work/hung" ] && break
        sleep 0.05
    done
    check "the step started" yes "$([ -s "$work/hung" ] && echo yes || echo no)"
    attempt_while_running=$(attempt)
    started=$(date +%s)
    kill -TERM "$helper"
    wait "$helper"; rc=$?
    elapsed=$(( $(date +%s) - started ))
    check "exits 143" 143 "$rc"
    check "stops at once, not after the step" yes \
        "$([ "$elapsed" -lt 10 ] && echo yes || echo no)"
    check "removes its work dir" 0 "$(work_dirs)"
    check "stages nothing" no "$(has_file "$work/state/ota-staged-version")"
    check "sets no pending flag" no "$(has_file "$work/state/update-pending")"
    hung=$(cat "$work/hung")
    for _ in $(seq 1 20); do
        kill -0 "$hung" 2>/dev/null || break
        sleep 0.05
    done
    check "the step itself is stopped" no \
        "$(kill -0 "$hung" 2>/dev/null && echo yes || echo no)"
}

echo "SIGTERM during the manifest fetch stops it; no attempt was begun"
setup
terminate_during manifest
check "records no attempt" no "$(has_attempt)"
teardown

echo "SIGTERM during the checksum leaves the attempt marker"
setup
terminate_during sum
check "leaves the attempt marker" "0.7.0" "$(attempt)"
teardown

echo "SIGTERM while rauc is silent leaves the attempt marker, never a staged one"
setup
# The slot being overwritten held an earlier staged build: a reset after the
# kill must not try it.
echo "0.6.9" > "$work/state/ota-staged-version"
echo "boot-a" > "$work/state/ota-staged-boot-id"
: > "$work/state/update-pending"
terminate_during rauc
check "leaves the attempt marker" "0.7.0" "$(attempt)"
# RAUC's daemon goes on writing with no client: still not staged.
echo installing > "$work/operation"
check "attempt reports it" '{"version":"0.7.0"}' "$(ctl attempt 2>/dev/null)"
check "and stages nothing" no "$(has_file "$work/state/ota-staged-version")"
teardown

echo "SIGTERM during the download leaves the marker and sweeps the work dir"
setup
terminate_during bundle
check "the attempt was recorded while it ran" "0.7.0" "$attempt_while_running"
check "with the boot it began in" "boot-a" "$(attempt_boot)"
check "leaves the attempt marker" "0.7.0" "$(attempt)"
# The cut-off install is what `attempt` reports to the app.
out=$(ctl attempt 2>"$work/stderr"); rc=$?
check "attempt exits 0" 0 "$rc"
check "attempt prints the version" '{"version":"0.7.0"}' "$out"
ctl clear-attempt 2>"$work/stderr"; rc=$?
check "clear-attempt exits 0" 0 "$rc"
check "clear-attempt forgets it" no "$(has_attempt)"
check "and its boot id" no "$(has_file "$work/state/segno/update-attempt-boot-id")"
check "attempt then prints {}" '{}' "$(ctl attempt 2>/dev/null)"
teardown

# --- an install RAUC finished after its helper was killed (#1507) -----------

echo "RAUC finished the install after its helper was gone: attempt stages it"
setup
write_attempt 0.7.0 boot-a
write_rauc_status ok 0.7.0 "$(now_utc)"
out=$(ctl attempt 2>"$work/stderr"); rc=$?
check "exits 0" 0 "$rc"
check "reports nothing cut off" '{}' "$out"
check "stages the version" "0.7.0" "$(staged)"
check "records this boot's id" "boot-a" \
    "$(cat "$work/state/ota-staged-boot-id" 2>/dev/null)"
check "sets the pending flag" yes "$(has_file "$work/state/update-pending")"
check "ends the attempt" no "$(has_attempt)"
check "and its boot id" no "$(has_file "$work/state/segno/update-attempt-boot-id")"
check "says so" yes \
    "$(grep -q 'after its helper was gone' "$work/stderr" && echo yes || echo no)"
teardown

echo "RAUC still writing: attempt reports the install, stages nothing"
setup
write_attempt 0.7.0 boot-a
echo installing > "$work/operation"
write_rauc_status pending 0.7.0 "$(now_utc)"
out=$(ctl attempt 2>"$work/stderr")
check "prints the version" '{"version":"0.7.0"}' "$out"
check "stages nothing" no "$(has_file "$work/state/ota-staged-version")"
check "keeps the attempt" "0.7.0" "$(attempt)"
teardown

echo "RAUC failed the install: attempt reports it as cut off"
setup
write_attempt 0.7.0 boot-a
write_rauc_status failed 0.7.0 "$(now_utc)"
out=$(ctl attempt 2>"$work/stderr")
check "prints the version" '{"version":"0.7.0"}' "$out"
check "stages nothing" no "$(has_file "$work/state/ota-staged-version")"
teardown

echo "one slot of the group still pending: attempt reports it as cut off"
setup
write_attempt 0.7.0 boot-a
write_rauc_status ok 0.7.0 "$(now_utc)" pending
out=$(ctl attempt 2>"$work/stderr")
check "prints the version" '{"version":"0.7.0"}' "$out"
check "stages nothing" no "$(has_file "$work/state/ota-staged-version")"
teardown

echo "an earlier install of the same version: not this attempt's"
setup
write_attempt 0.7.0 boot-a
write_rauc_status ok 0.7.0 "2000-01-01T00:00:00Z"
out=$(ctl attempt 2>"$work/stderr")
check "prints the version" '{"version":"0.7.0"}' "$out"
check "stages nothing" no "$(has_file "$work/state/ota-staged-version")"
teardown

echo "the slot holds another version: attempt reports it as cut off"
setup
write_attempt 0.7.0 boot-a
write_rauc_status ok 0.6.9 "$(now_utc)"
out=$(ctl attempt 2>"$work/stderr")
check "prints the version" '{"version":"0.7.0"}' "$out"
check "stages nothing" no "$(has_file "$work/state/ota-staged-version")"
teardown

echo "an attempt from an earlier boot is never staged"
setup
write_attempt 0.7.0 boot-z
write_rauc_status ok 0.7.0 "$(now_utc)"
out=$(ctl attempt 2>"$work/stderr")
check "prints the version" '{"version":"0.7.0"}' "$out"
check "stages nothing" no "$(has_file "$work/state/ota-staged-version")"
teardown

echo "an attempt with no boot id (an older image's) is never staged"
setup
write_attempt 0.7.0 boot-a
rm "$work/state/segno/update-attempt-boot-id"
write_rauc_status ok 0.7.0 "$(now_utc)"
out=$(ctl attempt 2>"$work/stderr")
check "prints the version" '{"version":"0.7.0"}' "$out"
check "stages nothing" no "$(has_file "$work/state/ota-staged-version")"
teardown

echo "rauc status fails: attempt reports the install as cut off"
setup
write_attempt 0.7.0 boot-a
out=$(ctl attempt 2>"$work/stderr")
check "prints the version" '{"version":"0.7.0"}' "$out"
check "stages nothing" no "$(has_file "$work/state/ota-staged-version")"
teardown

echo "RAUC still installing an earlier run's install: install refuses first"
setup
mkdir -p "$work/state/segno"
echo "0.6.5" > "$work/state/segno/update-attempt"
echo installing > "$work/operation"
ctl install >/dev/null 2>"$work/stderr"; rc=$?
check "exits non-zero" 1 "$rc"
check "keeps the earlier attempt marker" "0.6.5" "$(attempt)"
check "says why" yes \
    "$(grep -q 'already installing' "$work/stderr" && echo yes || echo no)"
check "stages nothing" no "$([ -f "$work/state/ota-staged-version" ] && echo yes || echo no)"
check "leaves no work dir" 0 "$(work_dirs)"
teardown

echo "starting an install drops an earlier staged build's markers"
setup
echo "0.6.9" > "$work/state/ota-staged-version"
echo "boot-a" > "$work/state/ota-staged-boot-id"
: > "$work/state/update-pending"
printf '#!/bin/sh\necho "rauc: failed"\nexit 1\n' > "$work/bin/rauc"
ctl install >/dev/null 2>"$work/stderr"; rc=$?
check "exits non-zero" 1 "$rc"
# The slot that held 0.6.9 was being overwritten: a reset must not try it.
check "the staged marker is gone" no \
    "$([ -f "$work/state/ota-staged-version" ] && echo yes || echo no)"
check "the staged boot id is gone" no \
    "$([ -f "$work/state/ota-staged-boot-id" ] && echo yes || echo no)"
check "the pending flag is gone" no \
    "$([ -f "$work/state/update-pending" ] && echo yes || echo no)"
teardown

echo "attempt with no marker"
setup
out=$(ctl attempt 2>"$work/stderr"); rc=$?
check "exits 0" 0 "$rc"
check "prints {}" '{}' "$out"
ctl clear-attempt 2>"$work/stderr"; rc=$?
check "clear-attempt with nothing to clear exits 0" 0 "$rc"
teardown

echo
echo "update-attempt ($SHELL_UNDER_TEST): $pass passed, $fail failed"
[ "$fail" -eq 0 ] || exit 1
echo "ALL PASSED"
