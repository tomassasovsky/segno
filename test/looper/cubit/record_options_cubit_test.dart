import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/cubit/record_options_cubit.dart';
import 'package:segno/looper/model/record_length.dart';
import 'package:segno/looper/model/record_options.dart';
import 'package:segno/looper/model/record_options_view_state.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/helpers.dart';
import '../../helpers/test_log.dart';

class _MockSettings extends Mock implements RecordSettings;

class _Store extends FakeKeyValueStore {
  Completer<void>? writeGate;
  bool writeEntered = false;
  @override
  Future<void> setInt(String key, int value) async {
    if (key == 'looper.default_length_bars') {
      writeEntered = true;
      await writeGate?.future;
    }
    await super.setInt(key, value);
  }
}

void main() {
  group('length attempt acknowledgement', () {
    late _MockSettings owner;
    late StreamController<RecordOptions> states;
    late RecordLengthLifetime lifetime;
    late RecordOptionsCubit cubit;
    late List<Completer<RecordLengthOutcome>> writes;

    setUp(() {
      owner = _MockSettings();
      states = StreamController<RecordOptions>.broadcast(sync: true);
      lifetime = (sessionRevision: 0, mixGeneration: 0);
      writes = [];
      when(() => owner.state).thenReturn(
        const RecordOptions(recordLengthReady: true, defaultLengthBars: 4),
      );
      when(() => owner.stream).thenAnswer((_) => states.stream);
      when(() => owner.recordLengthLifetime).thenAnswer((_) => lifetime);
      Future<RecordLengthOutcome> write() {
        final pending = Completer<RecordLengthOutcome>();
        writes.add(pending);
        return pending.future;
      }

      when(() => owner.setDefaultLengthBars(any())).thenAnswer((_) => write());
      when(
        () => owner.setTrackRecordLength(
          channel: any(named: 'channel'),
          bars: any(named: 'bars'),
        ),
      ).thenAnswer((_) => write());
      cubit = RecordOptionsCubit(settings: owner);
    });
    tearDown(() async {
      await cubit.close();
      await states.close();
    });

    test('measures each looper mode, and keeps it through a new option', () {
      registerFallbackValue(LooperMode.multi);
      when(() => owner.looperModeGate(any())).thenAnswer(
        (call) => call.positionalArguments.first == LooperMode.free
            ? LooperModeGate.playing
            : LooperModeGate.open,
      );
      expect(cubit.state.looperModeGates, isEmpty);
      cubit.measureLooperModes();
      expect(cubit.state.looperModeGates, {
        for (final mode in LooperMode.values)
          mode: mode == LooperMode.free
              ? LooperModeGate.playing
              : LooperModeGate.open,
      });
      states.add(const RecordOptions(recDub: true));
      expect(cubit.state.options.recDub, isTrue);
      expect(
        cubit.state.looperModeGates[LooperMode.free],
        LooperModeGate.playing,
      );
    });

    group('a looper mode request', () {
      late LooperModeGate gate;

      setUp(() {
        registerFallbackValue(LooperMode.multi);
        gate = LooperModeGate.open;
        when(() => owner.looperModeGate(any())).thenAnswer((_) => gate);
        when(() => owner.setLooperMode(any())).thenAnswer(
          (_) async => const RecordLengthOutcome(RecordLengthStatus.applied),
        );
      });

      test('switches at once over a stopped rig', () {
        cubit.requestLooperMode(LooperMode.free);
        expect(cubit.state.modeRequest?.outcome, LooperModeOutcome.switched);
        expect(cubit.state.modeRequest?.mode, LooperMode.free);
        verify(() => owner.setLooperMode(LooperMode.free)).called(1);
      });

      test('over playing loops asks first, and switches once confirmed', () {
        gate = LooperModeGate.playing;
        cubit.requestLooperMode(LooperMode.free);
        expect(cubit.state.modeRequest?.outcome, LooperModeOutcome.confirm);
        verifyNever(() => owner.setLooperMode(any()));
        cubit.requestLooperMode(LooperMode.free, confirmed: true);
        expect(cubit.state.modeRequest?.outcome, LooperModeOutcome.switched);
        verify(() => owner.setLooperMode(LooperMode.free)).called(1);
      });

      test('is refused by a capture, even once confirmed', () {
        gate = LooperModeGate.capturing;
        cubit.requestLooperMode(LooperMode.free, confirmed: true);
        expect(cubit.state.modeRequest?.outcome, LooperModeOutcome.refused);
        expect(cubit.state.modeRequest?.gate, LooperModeGate.capturing);
        verifyNever(() => owner.setLooperMode(any()));
      });

      // Every gate, asked and confirmed: what the request answers.
      const outcomes = {
        LooperModeGate.open: (
          asked: LooperModeOutcome.switched,
          confirmed: LooperModeOutcome.switched,
        ),
        LooperModeGate.playing: (
          asked: LooperModeOutcome.confirm,
          confirmed: LooperModeOutcome.switched,
        ),
        LooperModeGate.capturing: (
          asked: LooperModeOutcome.refused,
          confirmed: LooperModeOutcome.refused,
        ),
        LooperModeGate.queued: (
          asked: LooperModeOutcome.refused,
          confirmed: LooperModeOutcome.refused,
        ),
        LooperModeGate.spans: (
          asked: LooperModeOutcome.refused,
          confirmed: LooperModeOutcome.refused,
        ),
      };

      test('covers every gate', () {
        expect(outcomes.keys, unorderedEquals(LooperModeGate.values));
      });

      for (final MapEntry(key: measured, value: expected) in outcomes.entries) {
        for (final confirmed in [false, true]) {
          final outcome = confirmed ? expected.confirmed : expected.asked;
          test('${measured.name}, ${confirmed ? 'confirmed' : 'asked'}: '
              '${outcome.name}', () {
            gate = measured;
            cubit.requestLooperMode(LooperMode.band, confirmed: confirmed);
            expect(
              cubit.state.modeRequest,
              isA<LooperModeRequest>()
                  .having((r) => r.mode, 'mode', LooperMode.band)
                  .having((r) => r.gate, 'gate', measured)
                  .having((r) => r.outcome, 'outcome', outcome),
            );
            if (outcome == LooperModeOutcome.switched) {
              verify(() => owner.setLooperMode(LooperMode.band)).called(1);
            } else {
              verifyNever(() => owner.setLooperMode(any()));
            }
          });
        }
      }

      test('says each request apart, and nothing once closed', () async {
        cubit.requestLooperMode(LooperMode.free);
        final first = cubit.state.modeRequest!;
        cubit.requestLooperMode(LooperMode.free);
        expect(cubit.state.modeRequest, isNot(first));
        await cubit.close();
        cubit.requestLooperMode(LooperMode.band);
        verify(() => owner.setLooperMode(LooperMode.free)).called(2);
        verifyNever(() => owner.setLooperMode(LooperMode.band));
      });
    });

    blocTest<RecordOptionsCubit, RecordOptionsViewState>(
      'refused candidate remains distinct from the accepted length',
      build: () => cubit,
      act: (cubit) async {
        final edit = cubit.setDefaultLengthBars(8);
        expect(cubit.state.lengthAttempt?.phase, LengthEditPhase.pending);
        expect(cubit.state.options.defaultLengthBars, 4);
        writes.single.complete(
          const RecordLengthOutcome(RecordLengthStatus.rejected),
        );
        await edit;
        expect(cubit.state.lengthAttempt?.phase, LengthEditPhase.refused);
        expect(cubit.state.lengthAttempt?.bars, 8);
        expect(cubit.state.options.defaultLengthBars, 4);
      },
    );

    for (final nextChannel in <int?>[null, 1]) {
      blocTest<RecordOptionsCubit, RecordOptionsViewState>(
        'older completion cannot replace a newer same-bars attempt '
        'on $nextChannel',
        build: () => cubit,
        act: (cubit) async {
          final first = cubit.setDefaultLengthBars(8);
          final firstId = cubit.state.lengthAttempt!.id;
          final second = nextChannel == null
              ? cubit.setDefaultLengthBars(8)
              : cubit.setTrackRecordLength(channel: nextChannel, bars: 8);
          final secondId = cubit.state.lengthAttempt!.id;
          expect(secondId, greaterThan(firstId));
          writes.first.complete(
            const RecordLengthOutcome(RecordLengthStatus.rejected),
          );
          await first;
          expect(cubit.state.lengthAttempt?.id, secondId);
          expect(cubit.state.lengthAttempt?.phase, LengthEditPhase.pending);
          writes.last.complete(
            const RecordLengthOutcome(RecordLengthStatus.applied),
          );
          await second;
          expect(cubit.state.lengthAttempt?.channel, nextChannel);
          expect(cubit.state.lengthAttempt?.phase, LengthEditPhase.applied);
        },
      );
    }

    for (final publish in [false, true]) {
      blocTest<RecordOptionsCubit, RecordOptionsViewState>(
        'replacement lifetime ignores old completion with publication $publish',
        build: () => cubit,
        act: (cubit) async {
          final edit = cubit.setDefaultLengthBars(8);
          lifetime = (sessionRevision: 1, mixGeneration: 1);
          if (publish) states.add(owner.state);
          writes.single.complete(
            const RecordLengthOutcome(RecordLengthStatus.rejected),
          );
          await edit;
          expect(cubit.state.lengthAttempt, isNull);
          expect(cubit.state.options.defaultLengthBars, 4);
        },
      );
    }
  });

  group('borrowed application owner', () {
    late _Store store;
    late LooperRepository repository;
    late RecordSettings owner;
    late RecordOptionsCubit cubit;
    setUp(() {
      store = _Store()..values['looper.mode'] = LooperMode.free.code;
      repository = LooperRepository(engine: FakeAudioEngine());
      owner = RecordSettings(
        log: silentLog,
        repository: repository,
        settings: SettingsRepository(store: store),
      );
      cubit = RecordOptionsCubit(settings: owner);
    });
    tearDown(() async {
      await cubit.close();
      await owner.close();
      await repository.dispose();
    });

    blocTest<RecordOptionsCubit, RecordOptionsViewState>(
      'explicit Auto remains Custom until Use default removes membership',
      build: () => cubit,
      act: (cubit) async {
        await owner.load();
        await cubit.setTrackRecordLength(channel: 0, bars: 0);
        expect(cubit.state.options.trackLengthPresetOverrides, {0: 0});
        expect(cubit.state.lengthAttempt?.phase, LengthEditPhase.applied);
        await cubit.setTrackRecordLength(channel: 0, bars: null);
        expect(cubit.state.options.trackLengthPresetOverrides, isEmpty);
        expect(cubit.state.lengthAttempt?.bars, isNull);
      },
    );

    blocTest<RecordOptionsCubit, RecordOptionsViewState>(
      'closing and remounting preserves the core and excludes old attempts',
      build: () => cubit,
      act: (cubit) async {
        await owner.load();
        await cubit.setDefaultLengthBars(4);
        await cubit.close();
        expect((await owner.setDefaultLengthBars(8)).isOk, isTrue);
        final reopened = RecordOptionsCubit(settings: owner);
        expect(reopened.state.options, same(owner.state));
        expect(reopened.state.options.defaultLengthBars, 8);
        expect(reopened.state.lengthAttempt, isNull);
        await reopened.close();
      },
    );

    blocTest<RecordOptionsCubit, RecordOptionsViewState>(
      'an admitted edit completes after view disposal '
      'without late acknowledgement',
      build: () => cubit,
      act: (cubit) async {
        await owner.load();
        final gate = Completer<void>();
        store.writeGate = gate;
        final edit = cubit.setDefaultLengthBars(8);
        await pumpEventQueue();
        expect(store.writeEntered, isTrue);
        expect(owner.state.defaultLengthBars, 0);
        await cubit.close();
        final closedState = cubit.state;
        gate.complete();
        await edit;
        expect(cubit.state, same(closedState));
        expect(owner.state.defaultLengthBars, 8);
        expect((await owner.owner.flush()).isOk, isTrue);
      },
    );
  });
}
