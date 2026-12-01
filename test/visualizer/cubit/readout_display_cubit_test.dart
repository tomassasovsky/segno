import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/looper/model/record_length.dart';
import 'package:segno/visualizer/application/waveform_display_controller.dart';
import 'package:segno/visualizer/cubit/readout_display_cubit.dart';
import 'package:segno/visualizer/performance_readout.dart';
import 'package:segno/visualizer/readout_command.dart';
import 'package:segno/visualizer/waveform_window_service.dart';

class _MockLooper extends Mock implements LooperRepository;

class _MockTempo extends Mock implements TempoSettings;

class _MockRecord extends Mock implements RecordSettings;

class _MockTiming extends Mock implements RecordTimingSettings;

/// A Track display whose window never opens.
class _UnopenableWindow extends NoopWaveformWindowService {
  int opens = 0;

  @override
  Future<bool> open() async {
    opens++;
    return false;
  }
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

  setUp(() {
    looper = _MockLooper();
    window = _UnopenableWindow();
    record = _MockRecord();
    when(() => record.setDefaultLengthBars(any())).thenAnswer(
      (_) async => const RecordLengthOutcome(RecordLengthStatus.applied),
    );
    when(() => looper.looperState)
        .thenAnswer((_) => const Stream<LooperState>.empty());
    when(() => looper.playheads).thenAnswer((_) => const Stream.empty());
    when(() => looper.playhead).thenReturn(const Playhead());
    when(() => looper.lastState).thenReturn(const LooperState());
  });

  ReadoutDisplayCubit build() => ReadoutDisplayCubit(
    repository: looper,
    tempo: _MockTempo(),
    record: record,
    timing: _MockTiming(),
    window: window,
    displayContext: _context,
  );

  group('ReadoutDisplayCubit', () {
    test('applies a command the readout sends', () async {
      final cubit = build();
      window.onReadoutCommand!(const LengthSet(8));
      verify(() => record.setDefaultLengthBars(8)).called(1);
      await cubit.close();
    });

    test('drops a command while the context says the console is dimmed', () {
      final cubit = build()..updateContext(_dimmedContext);
      window.onReadoutCommand!(const LengthSet(8));
      verifyNever(() => record.setDefaultLengthBars(any()));
      return cubit.close();
    });

    test('close releases the readout commands', () async {
      await build().close();
      expect(window.onReadoutCommand, isNull);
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
