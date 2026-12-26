import 'package:local_storage_client/testing.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/looper/application/fade_settings.dart';
import 'package:settings_repository/settings_repository.dart';

import 'fake_audio_engine.dart';
import 'test_log.dart';

/// A Fade duration owner over its own fake store. Unloaded by default, so
/// Fade gestures refuse until a test calls `load()`. Without a [repository],
/// it follows a stopped repository of its own.
FadeSettings testFadeSettings({
  SettingsRepository? settings,
  LooperRepository? repository,
  bool Function()? blocked,
  bool Function()? sessionBlocked,
}) => FadeSettings(
  log: silentLog,
  repository:
      repository ??
      LooperRepository(engine: FakeAudioEngine(), ticker: const Stream.empty()),
  settings: settings ?? SettingsRepository(store: FakeKeyValueStore()),
  blocked: blocked ?? () => false,
  sessionBlocked: sessionBlocked ?? () => false,
);
