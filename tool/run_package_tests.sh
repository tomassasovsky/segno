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
# The Dart command must not name a --platform: very_good then leaves the test
# files unbundled. The runner opens a connection to the VM service for every
# file it loads, and since Dart 3.14 it can pick one that the service is just
# closing, so a file failed to load about once in 30 CI runs ("Connection
# closed before full header was received", SEG-334, dart-lang/sdk#65333). A
# bundle is one file, so there is no second connection to go wrong.
#
# A floor is pinned AT the value measured when the package's job was added:
# never rounded up (a blind 100 blocks every later part) and never silently
# lowered (raise-only). Notes on the floors that are below 100:
#   touch_calibration_client: the factory's return of the real helper, which
#     only the appliance has installed; 97.1% on macOS, 100% in dart:3.14.0
#     on Linux.
#   brightness_client: the two factories, which pick the real client only on
#     the appliance; 82.8% on macOS and in dart:3.14.0 on Linux.
#   spawn_process: its macOS branches and the libc failures a test cannot
#     provoke; the tests force the EPIPE and ECHILD paths (#1457). 88.1% on
#     macOS; the dart:3.14.0 image runs it under amd64 emulation, where
#     posix_spawn reports a missing program differently, so it gives no
#     Linux figure.
#   uart_client: moved out of pedal_repository, whose 96 counted it with the
#     coverage:ignore comments honored. The Dart runner counts those lines
#     (the device open, a failed read, a spawn failure), and no test can
#     provoke the fcntl, cfsetspeed and driver refusals: 89.3% in CI's
#     very_good run on ubuntu (91.1% from a plain dart test in dart:3.14.0;
#     the termios tests need pseudo-terminals and stty, so macOS runs far
#     less).
#   screen_capture_client: the delete that finds its file already gone,
#     which no test can time; 96.8%.
#   power_key_client: the reader's by-path and name scan of /dev/input,
#     which needs the console's node, and an isolate that fails to start;
#     77.9% on Linux and on macOS, where the tests point the reader at a
#     file.
#   update_repository: the appliance branch of createPlatformUpdateBackend,
#     which only a Linux host takes; 98.7% on macOS.
#   session_repository: the typed exceptions' messages, the lane-map JSON
#     writer, and the parse and filesystem failures of listing, duplicating
#     and migrating a bundle that the tests do not provoke; 98.0% on macOS.
#   looper_repository: the engine refusals the fake engine never returns
#     (chain, plugin and retime calls), the poll timer's teardown, and the
#     plugin and track-effect value classes' equality; 96.3% on macOS.
#   performance_repository: the arm failures the fake engine does not
#     return, filesystem failures while recovering, moving and converting a
#     take, and the take-being-recorded guards; 99.2% on macOS.
#   controller_repository: the mapping model's JSON round trip for action
#     and parameter controls, copyWith, and the enum name lookups; 89.6% on
#     macOS.
#   backing_repository: the forEngine factory and store getter, a decoder
#     refusal mid-load, and the play after a reload; 97.2% on macOS.
#   pedal_repository: the CTRL and power value classes' toString and props
#     and the board-less link's override; 97.9% on macOS.
#   screen_link_client: the unlinked readout's StateError; 99.5% on macOS
#     and on Linux (dart:3.14.0).
#   readout_repository: two command classes' equality overrides; 99.3% on
#     macOS and on Linux (dart:3.14.0).
#   console_facts_client: the fake factory behind kFakeConsoleFacts, the
#     fake's retired-pairings answer, and the FileSystemException catches of
#     the size and capture walks; 92.2% on macOS and in dart:3.14.0 on Linux.
#   local_storage_client: nothing on macOS (100%).
#   midi_device_repository: MidiConnection.hasSelection and the testing
#     FakeMidiCapture's defaults and its send-while-closed error; 98.3% on
#     macOS.
#   pedal_art: a finish no look uses, a label split its own guard rules out,
#     and a picture waiting while another is taken; 99.4% on Linux.
#   routing_graph: one focus wrapper branch, a straight edge's line, and a
#     geometry constructor; 99.0% on macOS.
#   segno_engine: NativeAudioEngine's device, plugin and render calls that
#     need an audio interface or a plugin, MockAudioEngine (the app's mock
#     flavor and suite drive it), and the snapshot and value classes'
#     equality; 78.6% on macOS.
#   settings_repository: the save failures' messages, the value classes'
#     hashCode, the checkpoint-not-restored throws, and load and save pairs
#     no test reads back (pedal bindings, recent plugins, lane volumes);
#     88.9% on macOS.
#   wav_codec: the close of a part whose write failed; 99.5% on macOS and in
#     dart:3.14.0 on Linux.
#   wifi_client: SystemWifiClient's status, scan, disconnect and radio
#     verbs and the monitor's error and late-kill paths, the unsupported
#     client, and WifiNetwork.fromJson; 80.6% on macOS, 81.5% in dart:3.14.0
#     on Linux, which this floor follows.
# The native-backed suites (fuzz-tagged) run here too: segno_engine's build
# hook builds the engine for each package's test run (#1783).
set -euo pipefail
cd "$(dirname "$0")/.."

# package  runner  floor
PACKAGES="
session_repository    flutter 97
looper_repository     flutter 95
performance_repository flutter 99
controller_repository flutter 89
controller_source         dart    100
spawn_process         dart    88
daw_export            dart    100
ableton_preset        dart    100
usb_storage_client    dart    100
touch_calibration_client dart 99
backing_repository    flutter 97
storage_repository    flutter 100
instrument_repository flutter 100
pedal_repository      flutter 97
uart_client           dart    89
update_repository     flutter 98
appliance_client      dart    100
fx_catalogue          flutter 100
instrument_art        flutter 100
fx_catalogue_repository dart  100
brightness_client     dart    82
console_facts_repository dart 100
touch_calibration_repository dart 100
operation_guards      flutter 100
pairing_crypto        dart    100
raw_socket_adapter    dart    100
audio_values          dart    100
audio_values_engine   flutter 100
screen_capture_client dart    96
power_key_client      dart    77
console_services_repository dart 100
screen_link_client    dart    99
readout_repository    dart    99
systemd_notify_client dart    100
brightness_repository dart    100
console_facts_client  dart    92
kernel_facts_client   dart    100
companion_protocol    dart    100
companion_server_client dart  100
companion_repository  dart    100
local_storage_client  flutter 99
midi_device_repository flutter 98
pedal_art             flutter 99
routing_graph         flutter 98
segno_engine          flutter 78
settings_repository   flutter 88
wav_codec             dart    99
wifi_client           dart    81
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
    cmd=(very_good dart test -j 4 --no-check-ignore --optimization)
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
