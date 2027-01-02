#!/usr/bin/env bash
#
# Runs the suites of the companion app's own packages (apps/companion/packages),
# each against the coverage floor in its `coverage_floor` file: one number, in
# percent. A package without tests or without a floor fails, so a new one is
# never skipped in silence. The app's own suite is not run here.
# As in tool/run_package_tests.sh, the Dart command must not name a --platform
# (SEG-334).
#
# Run it from anywhere after `very_good packages get --recursive` in
# apps/companion. A floor is raise-only, as in tool/run_package_tests.sh.
set -euo pipefail
cd "$(dirname "$0")/../apps/companion"
shopt -s nullglob

test_package() {   # test_package DIRECTORY
  local floor=""
  if [ -z "$(find "$1/test" -name '*_test.dart' 2>/dev/null)" ]; then
    echo "$1 has no tests"
    return 1
  fi
  if [ -f "$1/coverage_floor" ]; then
    floor=$(tr -d '[:space:]' <"$1/coverage_floor")
  fi
  if ! [[ "$floor" =~ ^[0-9]+$ ]]; then
    echo "$1/coverage_floor is missing or is not a whole number"
    return 1
  fi
  local -a cmd=(very_good dart test -j 4 --no-check-ignore)
  if grep -q '^ *sdk: flutter$' "$1/pubspec.yaml"; then
    cmd=(very_good test -j 4)
  fi
  (cd "$1" && "${cmd[@]}" --optimization --coverage --min-coverage "$floor" \
    --report-on lib --show-uncovered --test-randomize-ordering-seed random)
}

failed=""
for package in packages/*/; do
  package=${package%/}
  echo "== $package =="
  test_package "$package" || failed="$failed $package"
done
if [ -n "$failed" ]; then
  echo "FAILED:$failed" >&2
  exit 1
fi
echo "== the companion app's package suites passed =="
