#!/usr/bin/env bash
#
# Runs the packages' own test suites, each against its coverage floor, the
# way the Very Good workflows ran them one job per package (#1771): `very_good
# test` for the Flutter packages and `very_good dart test` for the pure Dart
# ones, with test optimization, randomized order and the floor below. CI's
# analyze job already formats and analyzes every package (its directory
# lists glob packages/*), so this runs only the tests.
#
# Run it from anywhere after `very_good packages get --recursive` at the
# root. PACKAGE_TEST_JOBS sets how many packages test at once: half the CPUs
# by default, so a suite gets about the CPU it had in a job of its own (with
# four at once on four CPUs, session_repository's 8-track Free-mode
# round-trip, 16 s on an idle runner, ran past its 30 s timeout). After the
# first, which runs alone (below), the list runs longest first. Every package's output prints when all are done, the failed
# ones last.
#
# A floor is pinned AT the value measured when the package's job was added:
# never rounded up (a blind 100 blocks every later part) and never silently
# lowered (raise-only). Notes on the floors that are below 100:
#   touch_calibration_client: the factory's return of the real helper, which
#     only the appliance has installed.
#   brightness_client: the two factories, which pick the real client only on
#     the appliance.
#   spawn_process: its macOS branches and the libc failures a test cannot
#     provoke; the tests force the EPIPE and ECHILD paths (#1457), so the
#     figure is 89.3% on every run.
#   uart_client: moved out of pedal_repository, whose 96 counted it with the
#     coverage:ignore comments honored. The Dart runner counts those lines
#     (the device open, a failed read, a spawn failure), and no test can
#     provoke the fcntl, cfsetspeed and driver refusals: 88.5% on Linux with
#     UartPort, counted from a macOS run plus the lines the Linux-only
#     termios tests reach (pseudo-terminals and stty). On macOS it is far
#     lower.
#   screen_capture_client: the delete that finds its file already gone,
#     which no test can time; 96.8%.
#   power_key_client: the reader's by-path and name scan of /dev/input,
#     which needs the console's node, and an isolate that fails to start;
#     77.9% on macOS, where the tests point the reader at a file.
#   systemd_notify_client: measured on macOS, where the socket tests skip
#     (the notifier is Linux only) and only the factory's null branches
#     run: 6.3%. Linux runs the rest.
#   update_repository: the manifest's and the recovery's toString and
#     hashCode, and setChannel's forwarding; 93.8% on Linux, where the
#     appliance branch of createPlatformUpdateBackend runs (92.5% on macOS).
# The native-backed suites (fuzz-tagged) run here too: segno_engine's build
# hook builds the engine for each package's test run (#1783).
set -euo pipefail
cd "$(dirname "$0")/.."

# package  runner  floor
PACKAGES="
cpu_load_repository   flutter 100
session_repository    flutter 89
looper_repository     flutter 95
performance_repository flutter 99
controller_repository flutter 82
controller_source         dart    100
spawn_process         dart    88
daw_export            dart    100
usb_storage_client    dart    100
touch_calibration_client dart 98
backing_repository    flutter 95
storage_repository    flutter 100
instrument_repository flutter 100
pedal_repository      flutter 96
uart_client           dart    88
update_repository     flutter 97
appliance_client      dart    100
fx_catalogue          flutter 100
brightness_client     dart    80
console_facts_repository dart 100
touch_calibration_repository dart 100
operation_guards      flutter 100
audio_values          dart    100
audio_values_engine   flutter 100
screen_capture_client dart    96
power_key_client      dart    77
console_services_repository dart 100
systemd_notify_client dart    6
brightness_repository dart    100
console_facts_client  dart    90
local_storage_client  flutter 98
midi_device_repository flutter 95
routing_graph         flutter 97
segno_engine          flutter 76
settings_repository   flutter 86
wav_codec             dart    97
wifi_client           dart    78
wifi_repository       dart    100
"

CPUS="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 4)"
JOBS="${PACKAGE_TEST_JOBS:-$(( CPUS > 1 ? CPUS / 2 : 1 ))}"
LOGS="$(mktemp -d "${TMPDIR:-/tmp}/segno_package_tests.XXXXXX")"
export LOGS

test_package() {   # test_package NAME RUNNER FLOOR
  local name=$1 runner=$2 floor=$3 start=$SECONDS status=passed
  local -a cmd
  if [ "$runner" = flutter ]; then
    cmd=(very_good test -j 4 --optimization)
  else
    cmd=(very_good dart test -j 4 --platform vm --no-check-ignore --optimization)
  fi
  cmd+=(--coverage --min-coverage "$floor" --report-on lib --show-uncovered
    --test-randomize-ordering-seed random)
  echo "== $name started =="
  if ! (cd "packages/$name" && "${cmd[@]}") >"$LOGS/$name.log" 2>&1; then
    status=FAILED
    : >"$LOGS/$name.failed"
  fi
  echo "== $name $status in $((SECONDS - start)) s =="
}
export -f test_package

# The first suite runs alone: very_good builds its test optimizer's hooks
# into ~/.mason-cache on first use, and two first uses at once collide
# there ("Generating kernel failed!"). It is a short one.
first=$(printf '%s\n' "$PACKAGES" | awk 'NF { print; exit }')
# shellcheck disable=SC2086
test_package $first
# shellcheck disable=SC2086
printf '%s\n' "$PACKAGES" | awk 'NF' | tail -n +2 | xargs -n 3 -P "$JOBS" bash -c 'test_package "$0" "$1" "$2"'

failed=""
for name in $(printf '%s\n' "$PACKAGES" | awk 'NF { print $1 }'); do
  if [ -e "$LOGS/$name.failed" ]; then
    failed="$failed $name"
    continue
  fi
  if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::group::$name (passed)"; else echo "== $name (passed) =="; fi
  cat "$LOGS/$name.log"
  [ -n "${GITHUB_ACTIONS:-}" ] && echo "::endgroup::"
done
for name in $failed; do
  echo "== $name FAILED; its output: =="
  cat "$LOGS/$name.log"
done
if [ -n "$failed" ]; then
  echo "FAILED:$failed" >&2
  exit 1
fi
echo "== all package suites passed =="
