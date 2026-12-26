import 'dart:async';
import 'dart:math';

import 'package:fake_async/fake_async.dart';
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

  /// Holds the next read of a mix, as a slow disk would.
  Completer<void>? readGate;

  @override
  Future<String?> getString(String key) async {
    if (key.contains('mix')) {
      final gate = readGate;
      readGate = null;
      await gate?.future;
    }
    if (refuse && key.contains('mix')) throw StateError('unreadable');
    return await super.getString(key);
  }
}

final List<le.TrackSnapshot> _tracks = [
  for (var channel = 0; channel < 8; channel++) const le.TrackSnapshot.empty(),
];

Future<Set<int>> _disabledOutputs(
  SettingsRepository settings,
  String device,
) async => {
  for (var output = 0; output < 4; output++)
    if (await settings.loadOutputEnabled(device: device, output: output) ==
        false)
      output,
};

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

  /// Leaves every mix sent from now on without a receipt.
  void holdReceipts() => engine
    ..publishMixCommands = false
    ..commandsAreSettled = false;

  void giveReceipts() => engine
    ..publishMixCommands = true
    ..commandsAreSettled = true
    ..publishMix();

  /// Longer than the wait for a receipt.
  Future<void> outlast() =>
      Future<void>.delayed(const Duration(milliseconds: 700));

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

  Future<void> seedTrims(Map<String, double> trims) async {
    for (final MapEntry(:key, :value) in trims.entries) {
      await settings.seedInputSetup(key, (
        trimDb: {0: value},
        pan: {},
        pairs: {},
      ));
    }
  }

  Future<double?> savedTrim(String device) async =>
      (await settings.loadMixSettings(device)).inputSetup.trimDb[0];

  test('a load cut short leaves no setup under the interface that comes '
      'back', () async {
    await seedTrims({'A': -6, 'B': 12});
    final rig = console();
    await rig.boot();

    // The setup of B is live or on its way, and has no receipt yet.
    rig
      ..holdReceipts()
      ..plugIn('B');
    await rig.settle();
    rig
      ..plugIn('A')
      ..giveReceipts();
    await rig.settle();
    expect(rig.looper.inputSetup.trimDb, {0: -6});

    expect((await rig.mix.setTrackVolume(0.5)).isOk, isTrue);
    expect(await savedTrim('A'), -6);
    expect(await savedTrim('B'), 12);
  });

  test('a setup that never got its receipt is not taken for the one of the '
      'interface that comes back', () async {
    await seedTrims({'A': -6, 'B': 12});
    final rig = console();
    await rig.boot();

    final gate = store.readGate = Completer<void>();
    rig.plugIn('B');
    await rig.settle();
    // The start of B has its receipt; the setup of B never gets one.
    rig.holdReceipts();
    gate.complete();
    await rig.outlast();
    expect(rig.mix.recoveryRequired, isTrue);
    // Opening A lands what is owed: the setup of B.
    rig
      ..plugIn('A')
      ..giveReceipts();
    await rig.settle();

    expect(rig.looper.inputSetup.trimDb, {0: -6});
    expect((await rig.mix.setTrackVolume(0.5)).isOk, isTrue);
    expect(await savedTrim('A'), -6);
    expect(await savedTrim('B'), 12);
  });

  test('an interface that opens while another one is loading is loaded '
      'after it, and an edit made then is kept', () async {
    await seedTrims({'A': -6, 'B': 12, 'C': 3});
    final rig = console();
    await rig.boot();

    final gate = store.readGate = Completer<void>();
    rig.plugIn('B');
    await rig.settle();
    rig.plugIn('C');
    final edit = rig.mix.setInputTrimDb(input: 1, db: 5);
    gate.complete();
    expect((await edit).isOk, isTrue);
    await rig.settle();

    expect(rig.looper.inputSetup.trimDb, {0: 3, 1: 5});
    expect(await savedTrim('B'), 12);
    expect((await settings.loadMixSettings('C')).inputSetup.trimDb, {
      0: 3,
      1: 5,
    });
    expect(rig.failures, isEmpty);
  });

  test('an interface opened again while it was loading is loaded without an '
      'edit', () async {
    await seedTrims({'A': -6, 'B': 12});
    final rig = console();
    await rig.boot();

    final gate = store.readGate = Completer<void>();
    rig.plugIn('B');
    await rig.settle();
    rig.plugIn('B');
    gate.complete();
    await rig.settle();

    expect(rig.looper.inputSetup.trimDb, {0: 12});
    expect(rig.failures, isEmpty);
  });

  test(
    'Retry of an owed mix loads the interface that opened meanwhile',
    () async {
      await seedTrims({'A': -6, 'B': 12});
      final rig = console();
      await rig.boot();

      rig
        ..holdReceipts()
        ..plugIn('B');
      await rig.outlast();
      expect(rig.mix.recoveryRequired, isTrue);

      rig.giveReceipts();
      expect((await rig.mix.recover()).isOk, isTrue);
      expect(rig.looper.inputSetup.trimDb, {0: 12});
      expect((await rig.mix.setTrackVolume(0.5)).isOk, isTrue);
      expect(await savedTrim('A'), -6);
      expect(await savedTrim('B'), 12);
    },
  );

  test('an output switched off while a setup loads stays off, live and '
      'saved', () async {
    await seedTrims({'A': -6, 'B': 12});
    final rig = console();
    await rig.boot();

    final gate = store.readGate = Completer<void>();
    rig.plugIn('B');
    await rig.settle();
    final toggled = rig.mix.setOutputEnabled(output: 1, enabled: false);
    gate.complete();
    expect((await toggled).isOk, isTrue);

    expect(rig.looper.outputEnabled(1), isFalse);
    expect(await _disabledOutputs(settings, 'B'), {1});
    expect(await _disabledOutputs(settings, 'A'), isEmpty);
  });

  // Whatever happens, an interface keeps the last edits made while it was
  // the open one, and never gets a value of another one.
  for (var seed = 0; seed < 60; seed++) {
    test('random use of three interfaces keeps their setups apart, seed '
        '$seed', () {
      fakeAsync((async) {
        final random = Random(seed);
        final log = <String>[];
        T run<T>(Future<T> Function() action) {
          late T value;
          var done = false;
          unawaited(
            action().then((result) {
              value = result;
              done = true;
            }),
          );
          for (var i = 0; i < 400 && !done; i++) {
            async.elapse(const Duration(milliseconds: 10));
          }
          expect(done, isTrue, reason: 'it never ended: $log');
          return value;
        }

        final store = _Store();
        final settings = SettingsRepository(store: store);
        const names = ['A', 'B', 'C'];
        final model = {
          for (final (index, name) in names.indexed)
            name: (trims: {0: -3.0 - index}, off: {index}),
        };
        run(() async {
          for (final MapEntry(key: name, value: setup) in model.entries) {
            await settings.seedInputSetup(name, (
              trimDb: setup.trims,
              pan: {},
              pairs: {},
            ));
            await settings.saveOutputEnabled(
              device: name,
              output: setup.off.single,
              enabled: false,
            );
          }
          await settings.saveAudioConfig(
            const StoredAudioConfig(
              sampleRate: 48000,
              bufferFrames: 128,
              playbackDeviceId: 'id A',
              captureDeviceId: 'id A',
            ),
          );
        });

        // The futures a stream returns on cancel never complete in a fake
        // clock, so this waits for what comes before them.
        void shutDown(_Console rig) {
          unawaited(rig.close());
          async.elapse(const Duration(seconds: 2));
          unawaited(rig.looper.dispose());
          async.elapse(const Duration(seconds: 1));
        }

        ({Map<int, double> trims, Set<int> off}) saved(String name) =>
            run(() async {
              final mix = await settings.loadMixSettings(name);
              final off = await _disabledOutputs(settings, name);
              return (trims: mix.inputSetup.trimDb, off: off);
            });

        var rig = _Console(store);
        run(() => rig.boot());
        var edits = 0;

        for (var round = 0; round < 25; round++) {
          final submitted = <String, Map<int, List<double>>>{};
          final toggled = <String, Map<int, bool>>{};
          final outcomes = <Future<MixSettingsOutcome>>[];
          log.add('round $round');
          Completer<void>? gate;
          for (var step = random.nextInt(8) + 1; step > 0; step--) {
            final open = rig.looper.state.status.deviceName;
            switch (random.nextInt(15)) {
              case 0 || 1 || 2:
                final name = names[random.nextInt(3)];
                log.add('open $name');
                rig.engine.runningDeviceName = name;
                rig.looper.startEngine(
                  EngineConfig(playbackDeviceId: 'id $name'),
                );
              case 3:
                log.add('close');
                rig.looper.stopEngine();
              case 4:
                log.add('hold receipts');
                rig.holdReceipts();
              case 5:
                log.add('give receipts');
                rig.giveReceipts();
              case 6:
                log.add('refuse');
                rig.engine.mixResult = le.EngineResult.notReady;
              case 7:
                log.add('unreadable');
                store.refuse = true;
              case 8:
                log.add('slow disk');
                gate?.complete();
                gate = store.readGate = Completer<void>();
              case 9:
                log.add('disk goes on');
                gate?.complete();
                gate = null;
              case 10:
                final name = names[random.nextInt(3)];
                log.add('open $name, whose setup gets no receipt');
                gate?.complete();
                gate = store.readGate = Completer<void>();
                rig
                  ..giveReceipts()
                  ..engine.runningDeviceName = name
                  ..looper.startEngine(
                    EngineConfig(playbackDeviceId: 'id $name'),
                  );
                async.elapse(const Duration(milliseconds: 30));
                rig.holdReceipts();
                gate.complete();
                gate = null;
                async.elapse(const Duration(milliseconds: 700));
              case 11:
                final output = random.nextInt(4);
                if (open.isEmpty) break;
                final enabled = random.nextBool();
                log.add('output $output $enabled on $open');
                (toggled[open] ??= {})[output] = enabled;
                outcomes.add(
                  rig.mix.setOutputEnabled(output: output, enabled: enabled),
                );
              case _:
                if (open.isEmpty) break;
                final input = random.nextInt(4);
                // Every edit has its own value.
                final db = ++edits / 64;
                log.add('trim $input $db on $open');
                ((submitted[open] ??= {})[input] ??= []).add(db);
                outcomes.add(rig.mix.setInputTrimDb(input: input, db: db));
            }
            async.elapse(
              // The last one outlasts the wait for a receipt.
              Duration(milliseconds: const [0, 15, 30, 700][random.nextInt(4)]),
            );
          }
          gate?.complete();
          store.readGate = null;
          final results = run(() => Future.wait(outcomes));
          final clean = results.every((result) => result.isOk);
          // An unfinished receipt times out.
          async.elapse(const Duration(seconds: 1));

          // Back to an engine and a disk that work, then Retry.
          store.refuse = false;
          rig.engine.mixResult = le.EngineResult.ok;
          rig.giveReceipts();
          async.elapse(const Duration(seconds: 1));
          if (rig.mix.recoveryRequired) {
            log.add('retry');
            expect(run(() => rig.mix.recover()).isOk, isTrue, reason: '$log');
          }

          for (final name in names) {
            final now = saved(name);
            final before = model[name]!;
            for (var input = 0; input < 4; input++) {
              final values = submitted[name]?[input];
              expect(
                now.trims[input],
                values == null
                    ? before.trims[input]
                    : clean
                    ? values.last
                    : isIn([before.trims[input], ...values]),
                reason: 'input $input of $name\n$log',
              );
            }
            for (var output = 0; output < 4; output++) {
              final enabled = toggled[name]?[output];
              if (enabled != null && !clean) continue;
              expect(
                now.off.contains(output),
                enabled == null ? before.off.contains(output) : !enabled,
                reason: 'output $output of $name\n$log',
              );
            }
            model[name] = now;
          }

          if (random.nextInt(5) == 0) {
            log.add('restart');
            shutDown(rig);
            rig = _Console(store);
            run(() => rig.boot());
          }
          final open = rig.looper.state.status.deviceName;
          if (open.isEmpty) continue;
          // An edit loads what a failure left unloaded.
          expect(
            run(() => rig.mix.setTrackVolume(++edits / 4096)).isOk,
            isTrue,
            reason: '$log',
          );
          expect(
            rig.looper.inputSetup.trimDb,
            model[open]!.trims,
            reason: 'live on $open\n$log',
          );
          for (var output = 0; output < 4; output++) {
            expect(
              rig.looper.outputEnabled(output),
              !model[open]!.off.contains(output),
              reason: 'live output $output on $open\n$log',
            );
          }
        }
        shutDown(rig);
        for (final name in names) {
          expect(saved(name).trims, model[name]!.trims, reason: '$log');
        }
      });
    });
  }
}
