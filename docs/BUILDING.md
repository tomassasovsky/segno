# How to build and test

<!-- cspell:words clang -->

The commands, and the traps of this environment. Which checks a change needs
is in `AGENTS.md`, "Verify loop".

- **Dart/Flutter tests:** in Claude Code, use the Very Good CLI MCP `test`
  tool: the package's absolute path in `directory`, the files in `paths`, and
  `tags` and `update_goldens` for the screenshot suites. The Very Good
  plugin's hook refuses any shell command that contains `flutter test` or
  `dart test`, by absolute path too. An agent without that plugin runs
  `flutter test`. `flutter` on the PATH is `/Users/Tomas/development/flutter`,
  which is on 3.50. After changing checkout, run `flutter pub get` and
  `flutter gen-l10n` first, or the app's tests can fail to compile.
- **Screenshot suites** (`test/screenshots/`, tag `screenshots`): no goldens
  are committed. They render only with `--update-goldens`, into
  `test/screenshots/goldens/` (ignored), using the SDK's Roboto and every font
  in the font manifest (`loadScreenshotFonts`, one call per suite), so they
  render on Linux CI as well as on a Mac. CI's
  `design` job uploads them as the `screenshots` artifact (a suite that fails
  to render fails the job). The job also clones segno-design's `docs/design/`
  (sparse, blobless) next to the checkout, at the commit in
  `.github/segno-design.sha`; no check reads it at the moment. Compare the
  PNGs against the approved artifact, when there is one.
- **The companion app** (`apps/companion`) is an app of its own, with its own
  packages. Run `flutter pub get`, its tests and its screenshot suites from
  there, and `bash tool/run_companion_tests.sh` for its packages' tests. The
  analyzer, `bloc lint .` and `tool/check_no_widget_methods.dart` cover it from
  the root. Its tests build flutter_soloud, which needs clang. The commands
  are in [`COMPANION.md`](COMPANION.md).
- **Scaffolding:** prefer the Very Good CLI templates for normal packages.
  The Very Good MCP `create` tool only makes federated method-channel plugins.
- **The engine is a code asset (#1783).** `segno_engine` is a plain package
  with a build hook, not a Flutter FFI plugin. `packages/segno_engine/hook/build.dart`
  runs CMake on `src/CMakeLists.txt` (the one description of the shipped
  library) whenever Dart code that uses the package is built: `flutter run`,
  `flutter build`, `flutter test` in the app or any package that depends on
  it, and the appliance's `flutter assemble`. The bindings are `@Native`
  externals (`tool/ffigen.dart`), so nothing opens the library, in any
  isolate. Building needs CMake, clang (or Xcode's compiler) and, on Linux,
  `libasound2-dev`. The hook sees only the environment variables
  `hooks_runner` passes (PATH, HOME, TMPDIR, `CCACHE_*` and a few others):
  `CC`, `CXX`, `CFLAGS` and `SEGNO_ENABLE_PLUGINS` do not reach CMake, so the
  hook names the compiler and the plugin option itself. The build tree is
  under `.dart_tool/hooks_runner/shared/segno_engine/build/`.
  - **macOS:** plugin hosting on; Flutter bundles the library as
    `segno_engine.framework`.
  - **Appliance:** plugin hosting off, clang, `Release`; the manifest
    (`flutter_assets/NativeAssetsManifest.json`) names the library
    `libsegno_engine.so`, which the Flutter engine `dlopen`s through the
    loader's path, so `segno-kiosk-launch` puts `/opt/segno/lib` on
    `LD_LIBRARY_PATH` (ivi-homescreen's run path does not include it).
- **Segno.vst3** (#1804), the effects as VST3 plugins for a DAW on the dev
  Mac: `FLUTTER=/Users/Tomas/development/flutter/bin/flutter bash
  packages/segno_engine/vst3/install.sh` runs `build.sh`, which renders the
  editors' pedal faces (#1815, about a minute) and builds it (Release, into
  `packages/segno_engine/build/vst3`), then installs it in
  `~/Library/Audio/Plug-Ins/VST3`; `--test` also runs the null test and the
  binding test against the installed bundle (`test/run_bundle_tests.sh`).
  Its `CFBundleVersion` is the commit time of the checkout's HEAD, which
  Segno Transfer compares with the copy it carries (#1829). After a change
  to the pedal faces, `flutter test --update-goldens
  test/vst3_faces/vst3_faces_test.dart` rewrites the layout
  the editors read. Live finds it on its next plugin scan (start, or
  Settings > Plug-Ins > Rescan) under Plug-Ins > Segno. Signed ad hoc;
  Segno Transfer's `build-app.sh` builds it the same way and ships it in
  the app's `Contents/PlugIns`, to install on request (#1829).
  `bash packages/segno_engine/vst3/test/run_null_test.sh` builds a separate
  tree and runs the null test, as CI does on Linux (clang, CMake,
  `libasound2-dev`).
- **Native engine tests** (deterministic, no device — the real safety net since
  the audio thread can't be runtime-tested here):
  ```sh
  bash packages/segno_engine/src/test/run_native_tests.sh
  ```
  Concurrent native configurations need separate `TMPDIR` directories: the
  script uses fixed executable names there, so sharing a directory can make
  builds overwrite another run's binaries.

  The script self-locates (no preceding `cd` needed) and builds/runs the
  engine core test suite and the MIDI test suite on every desktop OS
  (`gcc`/`gnu11` by default, overridable via `CC`), plus macOS-only plugin
  scan/slot native tests against the vendored VST3/CLAP SDKs. Each suite
  prints "ALL PASSED"; the script exits non-zero on any compile or test
  failure.

  Since #1771 it compiles each engine TU once per flag set, in parallel and
  through `ccache` when installed, then runs the test binaries side by side,
  each in a `TMPDIR` of its own, and prints each one's output when all are
  done (the failed ones last). `BUILD_JOBS` sets how many run at once (one
  per CPU). The core suite runs as `SEGNO_CORE_SHARDS` processes (32, on
  every machine, so every run splits it the same way): each takes every
  n-th entry of `test_engine_core.c`'s
  `main` (`SEGNO_TEST_TOTAL_SHARDS`, `SEGNO_TEST_SHARD_INDEX`), so every
  entry there goes through `SHARD(...)` (the script refuses a bare call)
  and every test must pass without the ones before it. The engine source
  list for this script, the benches, the pitch oracle and the test library
  is `ENGINE_SRC` in `src/test/engine_build.sh`. `NATIVE_TESTS_ONLY` takes
  a comma-separated list of `races`, `core`, `rest` and `fuzz`, and
  `SEGNO_CORE_PART=k/n` a share of the core shards; CI's ASan job runs as
  three such parts.

  Every night `nightly-fuzz.yaml` runs the decoder fuzzer and the press
  sequence fuzzer (`test/fuzz/`) with a new seed, and opens a GitHub issue on
  a failure. Start that workflow with a seed to run it again (SEG-338).

  It compiles with `-O1` (SEG-331): without it, the core suite takes about
  three times the processor time. `EXTRA_CFLAGS` comes after it, so `-O0`
  there turns it off. That helps while working on one test, because
  `test_engine_core.c` then compiles in 3 s instead of 21 s on a Mac, and in
  a debugger. On a Mac it also gives the exact line in an AddressSanitizer
  report, where `-O1` gives the caller's line for a function the compiler
  inlined.

  CI runs the same script in **two more configurations**, both of which must
  stay green and both of which are worth running locally after touching the
  engine:
  ```sh
  EXTRA_CFLAGS="-fsanitize=address -g" bash packages/segno_engine/src/test/run_native_tests.sh
  EXTRA_CFLAGS="-DLE_CALLBACK_TELEMETRY=0" bash packages/segno_engine/src/test/run_native_tests.sh
  ```
  The second is the callback-telemetry gate (#722) — the escape hatch if the
  instrument ever perturbs the appliance, so it has to *pass*, not merely
  compile. Assertions that can only hold with the instrument compiled in are
  wrapped in `CHECK_TIMING` in `test_engine_core.c`; everything else is asserted
  in both builds.
- **Effects matrix (#1547):** every effect kind at 44.1, 48 and 96 kHz and at
  blocks of 32 to 512 frames, at every factory preset's settings: block
  invariance (bit-exact), response and envelope against 48 kHz, aliasing and
  blow-ups. The full run is a bench,
  `bash packages/segno_engine/src/test/bench/bench_fx_matrix.sh` (about 2.5
  minutes on an M4 Pro, `--kind NAME` for one kind, `--detail` for every
  setting's figures); `run_native_tests.sh` runs its `--ci` subset, one
  setting a kind. At 96 kHz the kinds' filter sections run their 48 kHz
  designs on alternate samples (`le_rs_phases` in `engine_fx.c`), exact
  below 24 kHz; at 44.1 kHz they take fitted corrections from
  `src/core/engine_fx_eq_rate.inc` (the EQ, `tool/eq_rate_fit.py`) and
  `src/core/engine_fx_rate.inc` (the rest, `tool/rate_fit.py`; one table
  at a time with `python3 rate_fit.py SHAPE 44100`, numpy and scipy, a
  few minutes each). The pitch kinds (Octaver, Dual Octaver, Whammy, Smart
  Tune) instead run their kernel at 48 kHz at every rate, between two
  Kaiser-windowed sinc resamplers (`fx_octaver_run`). The Transient
  reads its level's true peak between samples and smooths its gain over
  0.1 ms, which keeps its folds under -69 dB. What fails today is the
  `k_known` list in `bench_fx_matrix.c` (the Dual Octaver's envelope and
  12.8 kHz response at 96 kHz with Octave 2 up, #1884; the Overdrive's
  alias at 44.1 kHz), each entry with a ceiling: a new failure, or a
  listed one past its ceiling, fails the run, and in the full run so does a
  listed one that now passes. The settings come from
  `src/test/bench/fx_factory_settings.inc`, generated from the catalogue;
  after a catalogue or module-build change, regenerate it with
  `flutter test tool/generate_fx_factory_settings.dart` in
  `packages/looper_repository` (its test fails until then).
- **Effects against the reference engine (#1755):**
  `bash packages/segno_engine/src/test/bench/bench_fx_equiv.sh` builds the
  effects island twice, from the commit pinned in the script (`REF`) and
  from the working tree, and runs every kind through both at every factory
  setting, 44.1 to 96 kHz, 32 and 64 frames, tails included: bit-identical
  but for the kinds in `k_reordered` (`bench_fx_equiv.c`), which must stay
  under -120 dBFS. About 4 minutes on an M4 Pro; `--kind NAME`, `--detail`
  (the first frame that differs), `--ci` (one setting a kind, which
  `run_native_tests.sh` runs). `FX_EQUIV_OPT=-O3 CC=clang` checks the
  appliance library's build. A change meant to alter a kind's sound moves
  `REF` to the commit that makes it, in the same PR. Bit-identity depends on
  each compiler forming the same fused multiply-adds: a loop of taps
  rewritten in another shape can make clang split them (#1755), and GCC
  fuses the other product of `b x - a y` in vector code (`LE_ROUNDED`,
  `engine_fx_simd.h`).
- **Regenerate FFI bindings** after touching `src/core/segno_engine_api.h`:
  ```sh
  cd packages/segno_engine
  dart run tool/ffigen.dart
  ```
  The configuration is `tool/ffigen.dart` (ffigen's Dart API; its YAML format
  is deprecated since ffigen 23). ffigen formats the file with the package's
  own formatter settings, so a regen needs no `dart format` pass and its diff
  is only what the header changed. Declarations come out sorted by name.
- **FFI symbol parity — the skew a clean build will not catch.** The `@Native`
  bindings resolve through `dlsym` at *first call*. A bundle
  whose bindings name an entry point its `libsegno_engine.so` does not export
  therefore compiles, packages, installs and launches — then throws
  `Failed to lookup symbol '...'` on the device, on whatever path reaches it
  first. That is not theoretical: the appliance threw 137 such exceptions on
  2026-08-25, across six app starts, off a *periodic* timer -- so it repeated
  for as long as each run lasted -- from a bundle whose halves came from
  different trees. Compare the two lists against a built library with:
  ```sh
  packages/segno_engine/tool/check_ffi_symbols.sh <path-to-libsegno_engine.so>
  ```
  CI's `appliance-bundle` job and the release build run it against the bundle
  they just built, and `build-arm64-bundle.sh` runs it before the bundle can be
  deployed or staged for Yocto, so ordinary work should never see it fail. It is worth running by
  hand after a regen if you are about to hand-stage a bundle. The check is
  itself tested (`bash packages/segno_engine/tool/test/run_check_ffi_symbols_tests.sh`),
  including that it **fails closed**: if ffigen's emitted call shape ever drifts
  out from under the extractor, it aborts rather than quietly checking a subset.
- **macOS app run/build:** flavor schemes required.
  `flutter build macos --debug --flavor development -t lib/main_development.dart`
  Run: `flutter run -d macos --flavor development -t lib/main_development.dart`
- **Appliance bundle:** `deploy/rpi/build/build-arm64-bundle.sh` builds what
  the console runs (`build/appliance/bundle`) in an arm64 container, on the
  Flutter release the image's engine is (`FLUTTER_ENGINE_VERSION` in
  `deploy/yocto/meta-segno/recipes-graphics/flutter-engine/flutter-engine-version.inc`).
  There is no `linux/` and no Linux desktop build: the app is built with
  `flutter assemble` and the engine with its own CMake project, and the
  console runs it on ivi-homescreen (#1330). macOS is the dev host.
- **Driving the Network page off the appliance:** Wi-Fi is a Linux-only
  helper (`segno-wifi-ctl`), so on macOS every path past "no WiFi on this
  build" is unreachable — including the ones with the most
  behaviour in them. Add `--dart-define=SEGNO_FAKE_RADIOS=true` to swap in
  an in-memory stack:
  ```sh
  flutter run -d macos --flavor development -t lib/main_development.dart \
    --dart-define=SEGNO_FAKE_RADIOS=true
  ```
  The define is read inside `createWifiClient` **before** its platform test,
  so every entry point picks it up with no app wiring change. The fake is
  opinionated rather than empty — it exists to reach the states the mockups
  draw, with deliberate delays so in-flight spinners and banners are visible.
  Failure is reachable on purpose: `segno123` is the only passphrase that
  joins. **Off by default**, so a shipped build can never
  present invented networks as real ones; the factory tests assert the flag
  from both sides, so the branch is covered by the ordinary CI run.
- **Seeing what the pedal shows:** every change of the pedal's lights is a
  `pedal frame:` line in the app's journal (`ssh root@<console> journalctl
  -u segno.service | grep 'pedal frame'`): the mode, the ring colour and each
  lit switch with its colour, at most 20 lines a second (#1957).
- **Seeing what the console's screens draw:** `ssh root@<console>
  segno-capture` prints one PNG path per screen under `/data/capture`; copy
  them with `scp 'root@<console>:/data/capture/*.png' .`. It is Flutter's
  rendered frame, not the HDMI scanout. Details in
  [`docs/RUNNING_ON_RPI.md`](RUNNING_ON_RPI.md#screen-capture) (#1555).
- **Appliance helper suites** (shell, no device): every
  `deploy/yocto/meta-segno/recipes-segno/segno-bundle/test/run_*_tests.sh`,
  as the `appliance-shell-tests` CI job runs them. Bluetooth was retired (#1199): the
  image ships no BlueZ, and the pairings an earlier image kept stay on
  `/data/bluetooth` for a fallback to the previous slot.
