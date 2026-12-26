import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/audio_bootstrap.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';

/// Refuses to read the mix while [refuse].
class _Store extends FakeKeyValueStore {
  bool refuse = false;

  @override
  Future<String?> getString(String key) async {
    if (refuse && key.contains('mix')) throw StateError('unreadable');
    return await super.getString(key);
  }
}

final List<le.TrackSnapshot> _tracks = [
  for (var channel = 0; channel < 8; channel++) const le.TrackSnapshot.empty(),
];

/// One launch of the console over a shared store.
class _Console {
  new(this.store) {
    engine.nextSnapshot = const le.EngineSnapshot.initial().copyWith(
      isRunning: true,
      sampleRate: 48000,
      bufferFrames: 128,
      inputChannels: 4,
      outputChannels: 4,
      tracks: _tracks,
    );
    looper = LooperRepository(engine: engine, ticker: ticker.stream);
    settings = SettingsRepository(store: store);
    mix = testMixSettings(looper, settings: settings);
    sub = mix.failures.listen(failures.add);
  }

  final _Store store;
  final engine = FakeAudioEngine();
  final ticker = StreamController<void>.broadcast();
  final failures = <MixSettingsOutcome>[];
  late final LooperRepository looper;
  late final SettingsRepository settings;
  late final MixSettingsCoordinator mix;
  late final StreamSubscription<MixSettingsOutcome> sub;

  Future<AutoStartResult> boot({bool present = true, String name = 'A'}) {
    engine
      ..runningDeviceName = name
      ..startResult = present ? le.EngineResult.ok : le.EngineResult.device;
    return tryAutoStartEngine(
      repository: looper,
      settings: settings,
      mixSettings: mix,
    );
  }

  /// Opens interface [name], as the recovery and the audio setup do.
  void plugIn(String name) {
    engine
      ..runningDeviceName = name
      ..startResult = le.EngineResult.ok;
    expect(
      looper.startEngine(EngineConfig(playbackDeviceId: 'id $name')),
      EngineResult.ok,
    );
  }

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 60));

  Future<void> close() async {
    await mix.close();
    await sub.cancel();
    await looper.dispose();
    await ticker.close();
  }
}

void main() {
  late _Store store;
  late SettingsRepository settings;

  setUp(() async {
    store = _Store();
    settings = SettingsRepository(store: store);
    await settings.saveAudioConfig(
      const StoredAudioConfig(
        sampleRate: 48000,
        bufferFrames: 128,
        playbackDeviceId: 'id A',
        captureDeviceId: 'id A',
      ),
    );
  });

  _Console console() {
    final console = _Console(store);
    addTearDown(console.close);
    return console;
  }

  Future<void> seedA() => settings.seedInputSetup('A', (
    trimDb: {0: -6},
    pan: {3: 0.5},
    pairs: {0: 0.2},
  ));
  final setupA = InputSetup(
    trimDb: const {0: -6},
    pan: const {3: 0.5},
    pairs: const {0: 0.2},
  );

  test('started with no interface: what is saved loads when one is plugged '
      'in, and an edit saves over none of it', () async {
    await seedA();
    await settings.seedTrackPan(1, -0.5);
    await settings.seedLaneVolume(2, 0, 0.5);
    await settings.saveOutputEnabled(device: 'A', output: 2, enabled: false);
    await settings.saveLaneMute(3, 0, muted: true);

    final first = console();
    final result = await first.boot(present: false);
    expect(result.started, isFalse);
    expect(result.recoveryConfig, isNotNull);

    // An edit before there is any interface.
    expect((await first.mix.setTrackVolume(0.75)).isOk, isTrue);
    first.plugIn('A');
    // The very first edit, before the load had a chance to run on its own.
    final edited = await first.mix.setInputTrimDb(input: 1, db: 3);
    expect(edited.isOk, isTrue, reason: '${edited.status} ${edited.error}');
    await first.settle();

    final expected = setupA.withTrim(1, 3);
    expect(first.looper.inputSetup, expected);
    expect(first.engine.inputTrim[0], closeTo(0.501, 1e-3));
    expect(first.looper.outputEnabled(2), isFalse);
    expect(first.looper.trackPans[1], -0.5);
    expect(first.engine.laneMute[(3, 0)], isTrue);
    expect(first.failures, isEmpty);

    final second = console();
    expect((await second.boot()).started, isTrue);
    expect(second.looper.inputSetup, expected);
    final mix = second.looper.mixSettingsSnapshot;
    expect(mix.trackLevels[0], 0.75);
    expect(mix.trackPans[1], -0.5);
    expect(mix.laneLevels[(2, 0)], 0.5);
    expect(second.looper.outputEnabled(2), isFalse);
  });

  test('two interfaces keep their own setup, there and back', () async {
    await seedA();
    await settings.seedInputSetup('B', (
      trimDb: {2: 12},
      pan: {},
      pairs: {2: 0},
    ));
    await settings.saveOutputEnabled(device: 'A', output: 1, enabled: false);
    final setupB = InputSetup(trimDb: const {2: 12}, pairs: const {2: 0});

    final rig = console();
    await rig.boot();
    expect(rig.looper.inputSetup, setupA);
    expect(rig.looper.outputEnabled(1), isFalse);

    // No edit: it loads on its own.
    rig.plugIn('B');
    await rig.settle();
    expect(rig.looper.inputSetup, setupB);
    expect(rig.looper.outputEnabled(1), isTrue);
    expect((await rig.mix.setTrackVolume(0.5)).isOk, isTrue);
    expect((await rig.mix.setOutputLevel(bus: 1, level: 0.5)).isOk, isTrue);

    rig.plugIn('A');
    expect((await rig.mix.setTrackVolume(0.6)).isOk, isTrue);
    expect(rig.looper.inputSetup, setupA);
    expect(rig.looper.outputSetup, const OutputSetup());
    expect(rig.looper.outputEnabled(1), isFalse);

    expect((await settings.loadMixSettings('A')).inputSetup.trimDb, {0: -6});
    final savedB = await settings.loadMixSettings('B');
    expect(savedB.inputSetup.trimDb, {2: 12});
    expect(savedB.inputSetup.pairs, {2: 0});
    expect(savedB.outputSetup.level, {1: 0.5});
    expect(rig.failures, isEmpty);
  });

  test('an interface with nothing saved opens at the defaults', () async {
    await seedA();
    final rig = console();
    await rig.boot();

    rig.plugIn('B');
    expect((await rig.mix.setTrackVolume(0.5)).isOk, isTrue);

    expect(rig.looper.inputSetup, const InputSetup.empty());
    expect(rig.engine.inputTrim[0], 1);
    final savedB = await settings.loadMixSettings('B');
    expect(savedB.inputSetup.trimDb, isEmpty);
    expect(savedB.inputSetup.pairs, isEmpty);
    expect((await settings.loadMixSettings('A')).inputSetup.trimDb, {0: -6});
  });

  test('the same interface coming back keeps what plays', () async {
    await seedA();
    final rig = console();
    await rig.boot();
    expect((await rig.mix.setInputTrimDb(input: 0, db: -9)).isOk, isTrue);
    rig.plugIn('A');
    await rig.settle();
    expect(rig.looper.inputSetup.trimDbOf(0), -9);
  });

  test('a setup that cannot be read is never saved over; the next edit '
      'reads it again', () async {
    await seedA();
    await settings.seedInputSetup('B', (trimDb: {2: 12}, pan: {}, pairs: {}));
    final rig = console();
    await rig.boot();

    store.refuse = true;
    rig.plugIn('B');
    await rig.settle();
    expect(rig.failures.map((f) => f.status), [
      MixSettingsStatus.storageFailed,
    ]);
    expect((await rig.mix.setTrackVolume(0.5)).isOk, isFalse);

    store.refuse = false;
    expect((await settings.loadMixSettings('B')).inputSetup.trimDb, {2: 12});
    expect((await rig.mix.setTrackVolume(0.5)).isOk, isTrue);
    expect(rig.looper.inputSetup.trimDb, {2: 12});
  });

  test('a pair comes back over tracks that record one of its inputs, and '
      'the empty ones record both', () async {
    await settings.seedInputSetup('B', (trimDb: {}, pan: {}, pairs: {0: 0}));
    final rig = console();
    await rig.boot();
    rig.plugIn('B');
    await rig.settle();
    expect(rig.looper.inputSetup.pairs, {0: 0});
    expect(rig.looper.laneCount(0), 2);
    expect((await settings.loadMixSettings('B')).laneCounts[0], 2);
    expect(rig.failures, isEmpty);
  });
}
