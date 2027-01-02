#!/usr/bin/env bash
# Tests for who gets into the console over SSH (SEG-304): only the computers
# whose keys are in /data/ssh/authorized_keys.
#
# Three things decide it, and all three fail silently on a console: the image
# has to leave every password locked and dropbear refusing them, root's ~/.ssh
# has to lead to /data with modes dropbear accepts (segno-ssh-persist), and a
# USB drive has to be able to approve a computer when no approved one is left
# (segno-ssh-approve). A mistake in the first lets anybody in; a mistake in
# the other two locks the owner out.
set -uo pipefail

here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PERSIST="$here/../files/segno-ssh-persist"
APPROVE="$here/../files/segno-ssh-approve"
META="$here/../../.."
IMAGE="$META/recipes-core/images/segno-kiosk-image.bb"
DROPBEAR_DEFAULT="$META/recipes-core/dropbear/files/dropbear.default"
SHELL_UNDER_TEST="${TEST_SHELL:-sh}"

ED="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEZha2VLZXlGb3JUZXN0c09ubHlPbmVPbmVPbmUx"
RSA="ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAAAgQDFakeKeyForTestsOnly=="
EC="ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYFakeKeyForTestsOnly="

pass=0
fail=0

setup() {
    work=$(mktemp -d "${TMPDIR:-/tmp}/ssh-access-test.XXXXXX")
    mkdir -p "$work/bin" "$work/home" "$work/drive" "$work/etc"
    printf 'daemon:*:1:1::/:/bin/false\nroot:x:0:0:root:%s:/bin/sh\n' "$work/home" \
        > "$work/passwd"
    echo "/dev/nvme0n1p7 /data ext4 rw 0 0" > "$work/mounts"
    : > "$work/chowns"
    # The tests do not run as root; the owner asked for is the behaviour.
    printf '#!/bin/sh\necho "$*" >> "%s"\n' "$work/chowns" > "$work/bin/chown"
    # GNU `sync -f`, which macOS does not have.
    printf '#!/bin/sh\nexit 0\n' > "$work/bin/sync"
    printf '#!/bin/sh\necho host-key > "$4"\n' > "$work/bin/dropbearkey"
    chmod +x "$work/bin/"*
}

teardown() { rm -rf "$work"; }

persist() {
    PATH="$work/bin:$PATH" \
    SEGNO_SSH_KEY_DIR="$work/data/dropbear" \
    SEGNO_SSH_ETC_DIR="$work/etc/dropbear" \
    SEGNO_SSH_APPROVED_DIR="$work/data/ssh" \
    SEGNO_PASSWD_FILE="$work/passwd" \
        "$SHELL_UNDER_TEST" "$PERSIST" 2>"$work/stderr"
}

approve() {
    PATH="$work/bin:$PATH" \
    SEGNO_SSH_APPROVED_DIR="$work/data/ssh" \
    SEGNO_MOUNTS_FILE="$work/mounts" \
        "$SHELL_UNDER_TEST" "$APPROVE" "$work/drive" 2>"$work/stderr"
}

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

mode() { stat -c %a "$1" 2>/dev/null || stat -f %Lp "$1"; }
keys() { cat "$work/data/ssh/authorized_keys" 2>/dev/null; }
drive_file="segno-approved-computers.txt"

echo "the image: no password opens anything"
setup
# Indented too: in the kas files every setting is inside a header block.
features=$(grep -hE '^[[:space:]]*(EXTRA_)?IMAGE_FEATURES' "$IMAGE" "$META"/../kas-*.yml "$META"/conf/*.conf)
check "the image's features are where the test looks" yes \
    "$(printf '%s\n' "$features" | grep -q ssh-server-dropbear && echo yes || echo no)"
check "no feature that empties or allows a password" "" \
    "$(printf '%s\n' "$features" | grep -oE 'allow-empty-password|empty-root-password|serial-autologin-root|debug-tweaks|allow-root-login')"
check "dropbear runs with -s and nothing else" 'DROPBEAR_EXTRA_ARGS="-s"' \
    "$(grep -vE '^(#|$)' "$DROPBEAR_DEFAULT")"
check "the bbappend puts that file in front of poky's" 1 \
    "$(grep -c '^FILESEXTRAPATHS:prepend := "${THISDIR}/files:"$' "$META/recipes-core/dropbear/dropbear_%.bbappend")"
check "the recipe installs the approve helper" 3 \
    "$(grep -c 'segno-ssh-approve' "$here/../segno-bundle.bb" | awk '{ print ($1 >= 3) ? 3 : $1 }')"
teardown

echo "boot: a console nobody is approved on yet"
setup
persist; rc=$?
check "exits 0" 0 "$rc"
check "root's .ssh leads to /data" "$work/data/ssh" "$(readlink "$work/home/.ssh")"
check "the directory is private" 700 "$(mode "$work/data/ssh")"
check "and root's" "0:0 $work/data/ssh" "$(cat "$work/chowns")"
check "no list is made up" no "$([ -e "$work/data/ssh/authorized_keys" ] && echo yes || echo no)"
check "the host key is still made" host-key "$(cat "$work/data/dropbear/dropbear_rsa_host_key")"
teardown

echo "boot: after an update, with approved computers on /data"
setup
mkdir -p "$work/data/ssh"
echo "$ED owner" > "$work/data/ssh/authorized_keys"
chmod 777 "$work/data/ssh"
chmod 666 "$work/data/ssh/authorized_keys"
persist
check "the list is reached through root's home" "$ED owner" "$(cat "$work/home/.ssh/authorized_keys")"
check "modes dropbear refuses are put right" "700 600" \
    "$(mode "$work/data/ssh") $(mode "$work/data/ssh/authorized_keys")"
check "and the owner" yes \
    "$(grep -qxF "0:0 $work/data/ssh/authorized_keys" "$work/chowns" && echo yes || echo no)"
persist; rc=$?
check "the next boot changes nothing" "0 $ED owner" "$rc $(cat "$work/home/.ssh/authorized_keys")"
teardown

echo "boot: a real .ssh directory in root's home"
setup
mkdir -p "$work/home/.ssh"
echo old > "$work/home/.ssh/known_hosts"
persist
check "is replaced by the link, not linked inside" "$work/data/ssh" "$(readlink "$work/home/.ssh")"
check "and kept" old "$(cat "$work/home/.ssh.replaced/known_hosts")"
rm "$work/home/.ssh"
mkdir "$work/home/.ssh"
echo newer > "$work/home/.ssh/known_hosts"
persist
check "a second time as well" "$work/data/ssh newer" \
    "$(readlink "$work/home/.ssh") $(cat "$work/home/.ssh.replaced/known_hosts")"
check "the links are written after root is writable" yes \
    "$(grep -q '^After=.*systemd-remount-fs.service' "$PERSIST.service" && echo yes || echo no)"
teardown

echo "boot: the host key cannot be made"
setup
printf '#!/bin/sh\nexit 1\n' > "$work/bin/dropbearkey"
persist
check "the approved computers are still in place" "$work/data/ssh" "$(readlink "$work/home/.ssh")"
teardown

echo "boot: /data is full"
setup
mkdir -p "$work/data"
: > "$work/data/ssh"
persist
check "the link is still made" "$work/data/ssh" "$(readlink "$work/home/.ssh")"
teardown

echo "drive: approves a computer on a console with none"
setup
printf '%s' "$ED owner@mac" > "$work/drive/$drive_file"
approve; rc=$?
check "exits 0" 0 "$rc"
check "the key is in the list" "$ED owner@mac" "$(keys)"
check "with modes dropbear accepts" "700 600" \
    "$(mode "$work/data/ssh") $(mode "$work/data/ssh/authorized_keys")"
check "the log names the computer" yes \
    "$(grep -qF 'approved: ssh-ed25519 owner@mac' "$work/stderr" && echo yes || echo no)"
check "and nothing else is left in the directory" authorized_keys "$(ls -A "$work/data/ssh")"
check "the file on the drive is renamed" segno-approved-computers-done.txt "$(ls -A "$work/drive")"
: > "$work/data/ssh/authorized_keys"
approve
check "so the drive does not bring back a computer that was removed" "" "$(keys)"
printf '%s\n' "$ED owner@mac" "$ED owner@mac" > "$work/drive/$drive_file"
approve
check "a key named twice is added once" "$ED owner@mac" "$(keys)"
teardown

echo "drive: write-protected"
setup
echo "$ED owner@mac" > "$work/drive/$drive_file"
printf '#!/bin/sh\ncase "$*" in *done.txt) exit 1 ;; esac\nexec /bin/mv "$@"\n' > "$work/bin/mv"
chmod +x "$work/bin/mv"
approve; rc=$?
check "approves, and says the file is still there" "0 $ED owner@mac yes" \
    "$rc $(keys) $(grep -q 'delete it by hand' "$work/stderr" && echo yes || echo no)"
teardown

echo "drive: a key that is in the list but does not let anybody in"
setup
mkdir -p "$work/data/ssh"
printf '%s\n' "#$ED off" "# $ED off" "from=\"10.0.0.1\" $ED limited" "${ED}x longer" "x$ED mistyped" > "$work/data/ssh/authorized_keys"
echo "$ED owner@mac" > "$work/drive/$drive_file"
approve
check "is approved" "$ED owner@mac" "$(keys | tail -1)"
teardown

echo "drive: adds to the list and never removes from it"
setup
mkdir -p "$work/data/ssh"
printf '%s' "$RSA lost laptop" > "$work/data/ssh/authorized_keys"
printf '\357\273\277%s new mac\r\n\r\n%s\r\n' "$ED" "$EC" > "$work/drive/$drive_file"
approve
check "the old key stays, both new ones follow (Windows line ends, no comment)" \
    "$RSA lost laptop
$ED new mac
$EC " "$(keys)"
teardown

echo "drive: untrusted content"
setup
{
    echo "-----BEGIN OPENSSH PRIVATE KEY-----"
    echo "c2VjcmV0"
    echo "command=\"/bin/sh\" $RSA"
    echo "ssh-ed25519 not-a-key"
    echo "# $RSA commented out"
    printf '%s evil\033]0;x\007$(id)\n' "$ED"
} > "$work/drive/$drive_file"
approve
check "only the plain key line is taken, its comment made safe" "$ED evil__0_x___id_" "$(keys)"
check "the rest of the file is not logged" no \
    "$(grep -q 'c2VjcmV0\|PRIVATE' "$work/stderr" && echo yes || echo no)"
teardown

echo "drive: a link where the renamed file goes"
setup
mkdir "$work/elsewhere"
ln -s "$work/elsewhere" "$work/drive/segno-approved-computers-done.txt"
echo "$ED x" > "$work/drive/$drive_file"
approve
check "nothing is written off the drive" "" "$(ls -A "$work/elsewhere")"
check "and the drive's file is still renamed" "segno-approved-computers-done.txt" "$(ls -A "$work/drive")"
teardown

echo "drive: nothing to approve"
setup
approve; rc=$?
check "a drive without the file is silent, exit 0" "0 " "$rc $(cat "$work/stderr")"
echo "hello" > "$work/drive/$drive_file"
approve; rc=$?
check "a file with no key says so, exit 1" "1 yes" \
    "$rc $(grep -q 'has no public key' "$work/stderr" && echo yes || echo no)"
check "and leaves no list" no "$([ -e "$work/data/ssh" ] && echo yes || echo no)"
rm "$work/drive/$drive_file"
echo "$ED x" > "$work/elsewhere"
ln -s "$work/elsewhere" "$work/drive/$drive_file"
approve
check "a link on the drive is not followed" "" "$(keys)"
teardown

echo "drive: /data is not mounted"
setup
: > "$work/mounts"
echo "$ED x" > "$work/drive/$drive_file"
approve; rc=$?
check "refuses, so no key is lost with the next update" "1 " "$rc $(keys)"
teardown

echo
echo "ssh access: $pass passed, $fail failed"
[ "$fail" -eq 0 ] || exit 1
echo "ALL PASSED"
