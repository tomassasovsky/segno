import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/audio_bootstrap.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/bootstrap.dart';
import 'package:segno/logging/app_log.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:settings_repository/system.dart';

import '../helpers/helpers.dart';

/// The console's settings file on a drive that takes no more writes: what a
/// player keeps when nothing can be saved (SEG-303).
void main() {
  late Directory root;
  late FakeAudioEngine engine;
  late LooperRepository repository;
  late SettingsRepository settings;
  late MixSettingsCoordinator mix;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    root = Directory.systemTemp.createTempSync('segno_full_drive');
    addTearDown(() => root.deleteSync(recursive: true));
    engine = FakeAudioEngine();
    repository = LooperRepository(
      engine: engine,
      ticker: const Stream<void>.empty(),
    );
    addTearDown(repository.dispose);
    settings = SettingsRepository(
      store: JsonFileKeyValueStore(
        directory: () async => root.path,
        syncDirectory: (_) async {},
        log: (_) {},
      ),
    );
    mix = testMixSettings(repository, settings: settings);
  });

  /// A folder in the way of the file each write starts with.
  Directory fillDrive() =>
      Directory('${root.path}/shared_preferences.json.part')..createSync();

  Future<AutoStartResult> start() => tryAutoStartEngine(
    repository: repository,
    settings: settings,
    mixSettings: mix,
  );

  test('the first start still plays', () async {
    fillDrive();

    expect((await start()).started, isTrue);
    expect(engine.stopCalls, 0);
    expect(await settings.loadAudioConfig(), isNull);
  });

  test('a fader is refused, and the audio goes on', () async {
    await start();
    expect((await mix.setTrackVolume(0.5)).isOk, isTrue);

    final full = fillDrive();
    final refused = await mix.setTrackVolume(0.8);

    expect(refused.status, MixSettingsStatus.storageFailed);
    expect(mix.recoveryRequired, isFalse);
    expect(engine.stopCalls, 0);
    expect(repository.mixSettingsSnapshot.trackLevels[0], 0.5);

    full.deleteSync();
    expect((await mix.setTrackVolume(0.8)).isOk, isTrue);
    expect(repository.mixSettingsSnapshot.trackLevels[0], 0.8);
  });

  test('a save nothing waits for is logged, and the app goes on', () async {
    AppLog.close();
    await AppLog.init(directory: root);
    addTearDown(AppLog.close);

    expect(
      handleUncaughtError(
        const KeyValueStoreException(
          'the settings were not saved',
          FileSystemException('drive full'),
        ),
        StackTrace.empty,
      ),
      isTrue,
    );
    expect(handleUncaughtError(StateError('other'), StackTrace.empty), isFalse);
    expect(
      File('${root.path}/segno.log').readAsStringSync(),
      allOf(contains('a setting was not saved'), contains('drive full')),
    );
  });
}
