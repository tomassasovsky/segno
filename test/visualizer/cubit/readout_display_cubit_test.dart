import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:screen_link_client/screen_link_client.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/looper/model/record_length.dart';
import 'package:segno/visualizer/application/readout_commands.dart';
import 'package:segno/visualizer/application/waveform_display_controller.dart';
import 'package:segno/visualizer/cubit/readout_display_cubit.dart';

import '../../helpers/link_streams.dart';
import '../../helpers/test_log.dart';

class _MockLooper extends Mock implements LooperRepository;

class _MockTempo extends Mock implements TempoSettings;

class _MockRecord extends Mock implements RecordSettings;

class _MockTiming extends Mock implements RecordTimingSettings;

/// A Track display whose window never opens, and which records what it was
/// told to say.
class _UnopenableWindow extends NoopMainScreenLink with LinkStreams {
  int opens = 0;
  bool failClose = false;
  final refusals = <ReadoutRefusal>[];

  @override
  Future<bool> open() async {
    opens++;
    return false;
  }

  @override
  Future<void> close() async {
    if (failClose) throw StateError('window enumeration failed');
  }

  @override
  void showRefusal(String refusal) =>
      refusals.add(ReadoutRefusal.fromName(refusal)!);
}

const _context = WaveformDisplayContext(
  cursor: 0,
  name: 'Track 1',
  defaultName: true,
  mode: 'record',
  bank: 0,
  goodbye: ReadoutGoodbye.none,
);

const _dimmedContext = WaveformDisplayContext(
  cursor: 0,
  name: 'Track 1',
  defaultName: true,
  mode: 'record',
  bank: 0,
  goodbye: ReadoutGoodbye.none,
  dimmed: true,
);

void main() {
  late _MockLooper looper;
  late _UnopenableWindow window;
  late _MockRecord record;
  late _MockTempo tempo;

  setUp(() {
    looper = _MockLooper();
    window = _UnopenableWindow();
    record = _MockRecord();
    tempo = _MockTempo();
    when(() => record.setDefaultLengthBars(any())).thenAnswer(
      (_) async => const RecordLengthOutcome(RecordLengthStatus.applied),
    );
    when(() => looper.looperState)
        .thenAnswer((_) => const Stream<LooperState>.empty());
    when(() => looper.playheads).thenAnswer((_) => const Stream.empty());
    when(() => looper.playhead).thenReturn(const Playhead());
    when(() => looper.lastState).thenReturn(const LooperState());
  });

  ReadoutDisplayCubit build({LogSink log = silentLog}) => ReadoutDisplayCubit(
    log: log,
    repository: looper,
    tempo: tempo,
    record: record,
    timing: _MockTiming(),
    readout: ReadoutRepository(link: window),
    displayContext: _context,
  );

  group('ReadoutDisplayCubit', () {
    test('applies a command the readout sends', () async {
      final cubit = build();
      window.commands.add(const LengthSet(8).toMap());
      verify(() => record.setDefaultLengthBars(8)).called(1);
      await cubit.close();
    });

    test('drops a command while the context says the console is dimmed', () {
      final cubit = build()..updateContext(_dimmedContext);
      window.commands.add(const LengthSet(8).toMap());
      verifyNever(() => record.setDefaultLengthBars(any()));
      return cubit.close();
    });

    test('close releases the readout commands', () async {
      await build().close();
      expect(window.commands.hasListener, isFalse);
    });

    test('drops a command inside the waking touch, not after it', () {
      fakeAsync((async) {
        final cubit = build()..woke();
        async.elapse(
          ReadoutCommands.wakeGesture - const Duration(milliseconds: 1),
        );
        window.commands.add(const LengthSet(8).toMap());
        verifyNever(() => record.setDefaultLengthBars(any()));
        async.elapse(const Duration(milliseconds: 1));
        window.commands.add(const LengthSet(8).toMap());
        verify(() => record.setDefaultLengthBars(8)).called(1);
        unawaited(cubit.close());
        async.flushMicrotasks();
      });
    });

    test('says a refused Clear tempo back to the readout', () async {
      when(() => tempo.clearTempo())
          .thenAnswer((_) async => EngineResult.notReady);
      final cubit = build();
      window.commands.add(const TempoClear().toMap());
      await pumpEventQueue();
      expect(window.refusals, [ReadoutRefusal.tempoClearLocked]);
      await cubit.close();
    });

    test('a display that fails to close still closes the cubit', () async {
      window.failClose = true;
      final log = RecordingLog();
      final cubit = build(log: log.sink);
      await cubit.close();
      expect(cubit.isClosed, isTrue);
      expect(log.lines, ['E waveform display teardown failed']);
    });

    blocTest<ReadoutDisplayCubit, ReadoutDisplayState>(
      'counts each touch on the readout, two in a row included',
      build: build,
      act: (_) => window
        ..activity.add(null)
        ..activity.add(null),
      expect: () => const [
        ReadoutDisplayState(touches: 1),
        ReadoutDisplayState(touches: 2),
      ],
    );

    blocTest<ReadoutDisplayCubit, ReadoutDisplayState>(
      'a touch and a failed open each keep the other count',
      build: build,
      act: (cubit) async {
        cubit.start(enabled: true);
        await pumpEventQueue();
        window.activity.add(null);
      },
      expect: () => const [
        ReadoutDisplayState(openFailures: 1),
        ReadoutDisplayState(openFailures: 1, touches: 1),
      ],
    );

    blocTest<ReadoutDisplayCubit, ReadoutDisplayState>(
      'a failed open after a touch keeps the touch',
      build: build,
      act: (cubit) async {
        window.activity.add(null);
        cubit.start(enabled: true);
        await pumpEventQueue();
      },
      expect: () => const [
        ReadoutDisplayState(touches: 1),
        ReadoutDisplayState(openFailures: 1, touches: 1),
      ],
    );

    test('close stops counting touches', () async {
      await build().close();
      expect(window.activity.hasListener, isFalse);
    });

    blocTest<ReadoutDisplayCubit, ReadoutDisplayState>(
      'counts each failed open, the first and a retry',
      build: build,
      act: (cubit) async {
        cubit.start(enabled: true);
        await pumpEventQueue();
        cubit.setEnabled(enabled: true);
      },
      expect: () => const [
        ReadoutDisplayState(openFailures: 1),
        ReadoutDisplayState(openFailures: 2),
      ],
      verify: (_) => expect(window.opens, 2),
    );

    blocTest<ReadoutDisplayCubit, ReadoutDisplayState>(
      'a disabled display never tries to open',
      build: build,
      act: (cubit) => cubit.start(enabled: false),
      expect: () => <ReadoutDisplayState>[],
      verify: (_) => expect(window.opens, 0),
    );
  });
}
