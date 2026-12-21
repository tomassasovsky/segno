import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:screen_link_client/screen_link_client.dart';
import 'package:segno/logging/log_sink.dart';
import 'package:segno/visualizer/application/waveform_display_controller.dart';
import 'package:segno/visualizer/cubit/readout_display_cubit.dart';

import '../../helpers/link_streams.dart';
import '../../helpers/test_log.dart';

class _MockLooper extends Mock implements LooperRepository;

/// A Track display whose window never opens.
class _UnopenableWindow extends NoopMainScreenLink with LinkStreams {
  int opens = 0;
  bool failClose = false;

  @override
  Future<bool> open() async {
    opens++;
    return false;
  }

  @override
  Future<void> close() async {
    if (failClose) throw StateError('window enumeration failed');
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

  ReadoutDisplayCubit build({LogSink log = silentLog}) => ReadoutDisplayCubit(
    log: log,
    repository: looper,
    readout: ReadoutRepository(link: window),
    displayContext: _context,
  );

  group('ReadoutDisplayCubit', () {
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
