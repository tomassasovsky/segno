---
description: Layer direction for views, cubits, repositories, and data clients
alwaysApply: true
---

# Layered dependencies

Dependencies flow view → cubit → repository → data client.

- A view reads a cubit. It calls a repository only inside `BlocProvider(create:)`.
- A cubit calls a repository. It does not import a `*_client` package, `spawn_process`, `wav_codec`, `package:flutter/`, or another cubit.
- A repository takes data clients through its constructor. It does not construct a client, open a device file, or import another repository, the app, or `package:flutter/`.
- A data client wraps one external source. It does not depend on a repository or on another data package. Domain models and policies stay in the repository. `spawn_process`, `usb_storage_client`, and `wav_codec` are the clean shape.
- Flavor `main_*.dart` files and `lib/app/run_segno.dart` are the files that construct data clients.
- A repository's public model is its own. It does not re-export `segno_engine` types.
- A package that is not UI does not import `package:flutter/`. A barrel does not re-export `material_ui`.
- A cubit file lives in `lib/<feature>/cubit/`.
- `lib/theme/` and `lib/common/` do not import a repository or a feature cubit.

The root `pubspec.yaml` depends on a repository. A new feature does not add a direct data-client dependency. It already depends on `brightness_client`, `console_facts_client`, `spawn_process`, `touch_calibration_client`, and `usb_storage_client`.

A new file follows the rules above. Copying a listed skip into code a diff adds is a correctness finding for `/code-review` and blocks the merge. A skip the diff does not touch is a follow-up.

Do not copy the existing skips. Cubits and views already import `brightness_client`, `console_facts_client`, `touch_calibration_client`, `usb_storage_client`, and `spawn_process`. `App`'s constructor defaults already construct `UpdateRepository`, `WifiRepository`, `CpuLoadRepository`, and the `Unsupported*` clients; `_AppState` also constructs `PedalRepository` and `StorageRepository`. `midi_client` depends on `controller_repository`. `midi_device_repository` depends on `controller_repository` and `settings_repository`. `lib/theme/looper_theme.dart` imports `looper_repository` for `TrackState`. `lib/common/pedal_color_display.dart` imports `pedal_repository`. `storage_repository` constructs `NativeStorageIo`, `uart_pedal_link.dart` constructs `NativeUartPedalIo`, `native_midi_source.dart` defaults to a `MidiClient`, and `CpuLoadRepository.system` opens `/proc`. `wifi_repository` is the clean shape. `brightness_client`, `touch_calibration_client`, and `wifi_client` depend on `spawn_process`. `console_facts_client` holds `StorageUsage`, `ConsoleFacts`, and `deleteCapturesOlderThan`. `touch_calibration_client` fits the matrix in `fitTouchMatrix`. `midi_client` implements `ControllerSource`. `local_storage_client` and `midi_client` depend on the Flutter SDK for a plugin. Views under `lib/looper/`, `lib/control/`, and `lib/library/` call repositories outside `BlocProvider.create`. `ControlCubit` reads `PerformanceRecorderCubit`, `LibraryAudioCubit` imports `LibraryCubit`, `NewLoopCubit` imports `session/session.dart`, and `SessionPreviewCubit` imports `flutter_bloc`. `lib/performance/`, `lib/audio_setup/`, `lib/storage/`, and `lib/pedal/` are the clean features. `daw_export` and `operation_guards` are the clean support packages. The audio repositories (`backing_repository`, `instrument_repository`, `looper_repository`, `performance_repository`, `session_repository`) re-export `segno_engine` types; `looper_repository` constructs `NativeAudioEngine`, `backing_repository` constructs `NativeAudioDecoder` and `NativeStorageIo`, `performance_repository` defaults to `NativeStorageIo`, and `session_repository` binds `open`/`fsync` in `directory_sync.dart`. `segno_engine` and `fx_catalogue` import Flutter for licenses and asset bundles. `routing_graph` re-exports `material_ui`. `DisplayBrightnessCubit` constructs `UnsupportedBrightnessClient`. Views under `lib/appliance/`, `lib/settings/`, and `lib/update/` call repositories outside `BlocProvider.create`. `FakeWifiClient.changePassword` throws for a network that was never saved; `SystemWifiClient` sends that change to the helper. A fake matches the system client. Settings checkpoint tests that expect a throw for a stored string or bool are seeing the test store's cast. The checkpoint readers only validate the int or bool they already received. Tests of `NativeUartPedalIo`, termios, and `spawn_process` open a pipe, a PTY, or a real helper because those packages are that call. New code does not add another one of these.
