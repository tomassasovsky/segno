import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/looper/application/record_settings.dart';
import 'package:segno/looper/application/record_timing_settings.dart';
import 'package:segno/looper/application/tempo_settings.dart';
import 'package:segno/visualizer/application/waveform_display_controller.dart';
import 'package:segno/visualizer/cubit/readout_display_cubit.dart';
import 'package:segno/visualizer/performance_readout.dart';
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

void main() {
  late _MockLooper looper;
  late _UnopenableWindow window;

  setUp(() {
    looper = _MockLooper();
    window = _UnopenableWindow();
    when(() => looper.looperState)
        .thenAnswer((_) => const Stream<LooperState>.empty());
    when(() => looper.playheads).thenAnswer((_) => const Stream.empty());
    when(() => looper.playhead).thenReturn(const Playhead());
    when(() => looper.lastState).thenReturn(const LooperState());
  });

  ReadoutDisplayCubit build() => ReadoutDisplayCubit(
    repository: looper,
    tempo: _MockTempo(),
    record: _MockRecord(),
    timing: _MockTiming(),
    window: window,
    displayContext: _context,
    dimmed: () => false,
  );

  group('ReadoutDisplayCubit', () {
    test('takes the readout commands from the window', () async {
      final cubit = build();
      expect(window.onReadoutCommand, isNotNull);
      await cubit.close();
    });

    blocTest<ReadoutDisplayCubit, int>(
      'counts each failed open, the first and a retry',
      build: build,
      act: (cubit) async {
        cubit.start(enabled: true);
        await pumpEventQueue();
        cubit.setEnabled(enabled: true);
      },
      expect: () => [1, 2],
      verify: (_) => expect(window.opens, 2),
    );

    blocTest<ReadoutDisplayCubit, int>(
      'a disabled display never tries to open',
      build: build,
      act: (cubit) => cubit.start(enabled: false),
      expect: () => <int>[],
      verify: (_) => expect(window.opens, 0),
    );
  });
}
