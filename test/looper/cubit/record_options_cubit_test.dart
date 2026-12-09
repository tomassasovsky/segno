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

    group('looper modes', () {
      const open = LooperModeBlock(LooperModeGate.open);
      const playing = LooperModeBlock(LooperModeGate.playing);
      const spans = LooperModeBlock(LooperModeGate.spans, channels: [2]);
      const take = LooperModeBlock(LooperModeGate.capturing, channels: [1]);
      const queued = LooperModeBlock(LooperModeGate.queued, channels: [0]);

      /// What the engine reads for every mode, and what the panel's action
      /// leaves behind.
      late LooperModeBlock block;
      late LooperModeBlock afterClear;
      late RecordLengthOutcome switchOutcome;

      setUp(() {
        registerFallbackValue(LooperMode.multi);
        block = open;
        afterClear = open;
        switchOutcome = const RecordLengthOutcome(RecordLengthStatus.applied);
        when(() => owner.looperModeBlock(any())).thenAnswer((_) => block);
        when(() => owner.clearLooperModeBlock(any())).thenAnswer((_) {
          final cleared = block;
          block = afterClear;
          return cleared;
        });
        when(() => owner.setLooperMode(any()))
            .thenAnswer((_) async => switchOutcome);
      });

      test('measures each mode, and keeps it through a new option', () {
        when(() => owner.looperModeBlock(any())).thenAnswer(
          (call) =>
              call.positionalArguments.first == LooperMode.free ? spans : open,
        );
        expect(cubit.state.looperModeBlocks, isEmpty);
        cubit.measureLooperModes();
        expect(cubit.state.looperModeBlocks, {
          for (final mode in LooperMode.values)
            mode: mode == LooperMode.free ? spans : open,
        });
        states.add(const RecordOptions(recDub: true));
        expect(cubit.state.options.recDub, isTrue);
        expect(cubit.state.looperModeBlocks[LooperMode.free], spans);
      });

      test('a mode nothing blocks switches at once, with no panel', () async {
        cubit.chooseLooperMode(LooperMode.free);
        expect(cubit.state.modeChoice, isNull);
        await pumpEventQueue();
        verify(() => owner.setLooperMode(LooperMode.free)).called(1);
        verifyNever(() => owner.clearLooperModeBlock(any()));
        expect(
          cubit.state.modeSwitched,
          const LooperModeSwitched(mode: LooperMode.free, block: open),
        );
      });

      for (final cause in [playing, spans, take, queued]) {
        test('${cause.gate.name} opens the panel and changes nothing', () {
          block = cause;
          cubit.chooseLooperMode(LooperMode.band);
          expect(
            cubit.state.modeChoice,
            const LooperModeChoice(LooperMode.band),
          );
          expect(cubit.state.looperModeBlocks[LooperMode.band], cause);
          verifyNever(() => owner.clearLooperModeBlock(any()));
          verifyNever(() => owner.setLooperMode(any()));
        });
      }

      test('picking the open card again, or Keep, closes the panel', () {
        block = spans;
        cubit
          ..chooseLooperMode(LooperMode.band)
          ..chooseLooperMode(LooperMode.band);
        expect(cubit.state.modeChoice, isNull);
        cubit
          ..chooseLooperMode(LooperMode.band)
          ..dismissLooperModeChoice();
        expect(cubit.state.modeChoice, isNull);
        verifyNever(() => owner.clearLooperModeBlock(any()));
        verifyNever(() => owner.setLooperMode(any()));
      });

      test('another card moves the panel to it', () {
        block = spans;
        cubit
          ..chooseLooperMode(LooperMode.band)
          ..chooseLooperMode(LooperMode.sync);
        expect(cubit.state.modeChoice, const LooperModeChoice(LooperMode.sync));
      });

      test(
        'playing loops: the action switches, and says they stopped',
        () async {
          block = playing;
          afterClear = playing;
          cubit
            ..chooseLooperMode(LooperMode.free)
            ..resolveLooperMode();
          await pumpEventQueue();
          verify(() => owner.setLooperMode(LooperMode.free)).called(1);
          expect(cubit.state.modeChoice, isNull);
          expect(
            cubit.state.modeSwitched,
            const LooperModeSwitched(mode: LooperMode.free, block: playing),
          );
        },
      );

      test('lengths: the action clears the tracks, then switches', () async {
        block = spans;
        cubit
          ..chooseLooperMode(LooperMode.multi)
          ..resolveLooperMode();
        verifyInOrder([
          () => owner.clearLooperModeBlock(LooperMode.multi),
          () => owner.setLooperMode(LooperMode.multi),
        ]);
        await pumpEventQueue();
        expect(cubit.state.modeChoice, isNull);
        expect(
          cubit.state.modeSwitched,
          const LooperModeSwitched(mode: LooperMode.multi, block: spans),
        );
        expect(cubit.state.modeRefusal, isNull);
      });

      test('lengths: a clear the engine refuses says so and switches '
          'nothing', () {
        block = spans;
        afterClear = spans;
        cubit
          ..chooseLooperMode(LooperMode.multi)
          ..resolveLooperMode();
        verifyNever(() => owner.setLooperMode(any()));
        expect(
          cubit.state.modeChoice,
          const LooperModeChoice(LooperMode.multi),
        );
        expect(
          cubit.state.modeRefusal,
          const LooperModeRefusal(
            serial: 1,
            mode: LooperMode.multi,
            gate: LooperModeGate.spans,
          ),
        );
      });

      for (final cause in [take, queued]) {
        test('${cause.gate.name}: the switch waits for the engine, then goes '
            'through', () async {
          block = cause;
          afterClear = cause;
          cubit
            ..chooseLooperMode(LooperMode.sync)
            ..resolveLooperMode();
          verify(() => owner.clearLooperModeBlock(LooperMode.sync)).called(1);
          verifyNever(() => owner.setLooperMode(any()));
          expect(
            cubit.state.modeChoice,
            LooperModeChoice(LooperMode.sync, resolving: cause),
          );
          // The action is not run a second time while it is held.
          cubit
            ..resolveLooperMode()
            ..measureLooperModes();
          verifyNever(() => owner.clearLooperModeBlock(any()));
          verifyNever(() => owner.setLooperMode(any()));

          // The take ended with loops playing: the switch stops them.
          block = playing;
          cubit.measureLooperModes();
          await pumpEventQueue();
          verify(() => owner.setLooperMode(LooperMode.sync)).called(1);
          expect(cubit.state.modeChoice, isNull);
          expect(
            cubit.state.modeSwitched,
            LooperModeSwitched(mode: LooperMode.sync, block: cause),
          );
        });
      }

      test('a held switch that meets another cause shows it and waits for '
          'the player', () {
        block = take;
        afterClear = take;
        cubit
          ..chooseLooperMode(LooperMode.sync)
          ..resolveLooperMode();
        // The take ended at a length Sync does not take.
        block = spans;
        cubit.measureLooperModes();
        expect(cubit.state.modeChoice, const LooperModeChoice(LooperMode.sync));
        verifyNever(() => owner.setLooperMode(any()));
      });

      test('a held switch drops when a track the action did not reach is '
          'capturing', () {
        // Only the count-in was cancelled; a take had started behind it.
        const countIn = LooperModeBlock(LooperModeGate.capturing);
        block = countIn;
        afterClear = countIn;
        cubit
          ..chooseLooperMode(LooperMode.sync)
          ..resolveLooperMode();
        expect(
          cubit.state.modeChoice,
          const LooperModeChoice(LooperMode.sync, resolving: countIn),
        );
        block = const LooperModeBlock(LooperModeGate.capturing, channels: [1]);
        cubit.measureLooperModes();
        expect(cubit.state.modeChoice, const LooperModeChoice(LooperMode.sync));
        verifyNever(() => owner.setLooperMode(any()));
      });

      test('a held switch stands while fewer of its takes are left', () {
        const two = LooperModeBlock(LooperModeGate.capturing, channels: [1, 2]);
        block = two;
        afterClear = two;
        cubit
          ..chooseLooperMode(LooperMode.sync)
          ..resolveLooperMode();
        block = const LooperModeBlock(LooperModeGate.capturing, channels: [2]);
        cubit.measureLooperModes();
        expect(
          cubit.state.modeChoice,
          const LooperModeChoice(LooperMode.sync, resolving: two),
        );
      });

      test('an action that uncovers another cause shows it', () {
        block = queued;
        afterClear = spans;
        cubit
          ..chooseLooperMode(LooperMode.sync)
          ..resolveLooperMode();
        expect(cubit.state.modeChoice, const LooperModeChoice(LooperMode.sync));
        expect(cubit.state.looperModeBlocks[LooperMode.sync], spans);
        expect(cubit.state.modeRefusal, isNull);
        verifyNever(() => owner.setLooperMode(any()));
      });

      test('Keep drops a held switch', () {
        block = take;
        afterClear = take;
        cubit
          ..chooseLooperMode(LooperMode.sync)
          ..resolveLooperMode()
          ..dismissLooperModeChoice();
        block = open;
        cubit.measureLooperModes();
        verifyNever(() => owner.setLooperMode(any()));
        expect(cubit.state.modeSwitched, isNull);
      });

      test('a switch the engine rejects names the mode (SEG-158)', () async {
        switchOutcome = const RecordLengthOutcome(RecordLengthStatus.rejected);
        cubit.chooseLooperMode(LooperMode.free);
        await pumpEventQueue();
        expect(cubit.state.modeSwitched, isNull);
        expect(
          cubit.state.modeRefusal,
          const LooperModeRefusal(
            serial: 1,
            mode: LooperMode.free,
            gate: LooperModeGate.open,
          ),
        );
        cubit.chooseLooperMode(LooperMode.free);
        await pumpEventQueue();
        expect(cubit.state.modeRefusal?.serial, 2);
      });

      test('a switch a newer change replaced says nothing', () async {
        switchOutcome = const RecordLengthOutcome(
          RecordLengthStatus.superseded,
        );
        cubit.chooseLooperMode(LooperMode.free);
        await pumpEventQueue();
        expect(cubit.state.modeSwitched, isNull);
        expect(cubit.state.modeRefusal, isNull);
      });

      test('does nothing once closed', () async {
        block = spans;
        cubit.chooseLooperMode(LooperMode.free);
        await cubit.close();
        cubit
          ..resolveLooperMode()
          ..chooseLooperMode(LooperMode.band)
          ..dismissLooperModeChoice()
          ..measureLooperModes();
        verifyNever(() => owner.clearLooperModeBlock(any()));
        verifyNever(() => owner.setLooperMode(any()));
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
