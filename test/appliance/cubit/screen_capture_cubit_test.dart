import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:segno/appliance/cubit/screen_capture_cubit.dart';
import 'package:segno/visualizer/segno_screen.dart';

import '../../helpers/helpers.dart';
import '../../helpers/test_log.dart';

void main() {
  group(ScreenCaptureCubit, () {
    late StreamController<void> requests;

    setUp(() => requests = StreamController<void>.broadcast());
    tearDown(() => requests.close());

    blocTest<ScreenCaptureCubit, int>(
      'counts each request, two in a row included',
      build: () => ScreenCaptureCubit(
        log: silentLog,
        repository: testConsoleServices(captureRequests: requests.stream),
        screen: SegnoScreen.main,
      ),
      act: (_) async {
        requests
          ..add(null)
          ..add(null);
        await pumpEventQueue();
      },
      expect: () => [1, 2],
    );

    test('writes under the screen it captures', () async {
      final screens = <String>[];
      final cubit = ScreenCaptureCubit(
        log: silentLog,
        repository: testConsoleServices(
          saveCapture:
              ({
                required screen,
                required at,
                required png,
                required kept,
              }) async {
                screens.add(screen);
                return '';
              },
        ),
        screen: SegnoScreen.readout,
      )..save(at: DateTime.utc(2026, 12), png: [1]);
      await pumpEventQueue();
      expect(screens, ['readout']);
      await cubit.close();
    });

    test('a write that fails leaves the next one to write', () async {
      final written = <List<int>>[];
      final log = RecordingLog();
      final cubit =
          ScreenCaptureCubit(
              log: log.sink,
              repository: testConsoleServices(
                saveCapture:
                    ({
                      required screen,
                      required at,
                      required png,
                      required kept,
                    }) async {
                      if (png.first == 1) throw StateError('disk full');
                      written.add(png);
                      return '/data/capture/x.png';
                    },
              ),
              screen: SegnoScreen.main,
            )
            ..save(at: DateTime.utc(2026, 12), png: [1])
            ..save(at: DateTime.utc(2026, 12), png: [2]);
      await pumpEventQueue();
      expect(written, [
        [2],
      ]);
      expect(log.lines, [
        'E capture: main failed',
        'I capture: main wrote /data/capture/x.png',
      ]);
      expect(log.errors.single, isA<StateError>());
      await cubit.close();
    });

    test('writes one capture at a time, in the order handed over', () async {
      final first = Completer<String>();
      final started = <int>[];
      var writing = 0;
      var overlapped = false;
      final cubit =
          ScreenCaptureCubit(
              log: silentLog,
              repository: testConsoleServices(
                saveCapture:
                    ({
                      required screen,
                      required at,
                      required png,
                      required kept,
                    }) async {
                      if (writing > 0) overlapped = true;
                      writing++;
                      started.add(png.first);
                      try {
                        return png.first == 1 ? await first.future : '';
                      } finally {
                        writing--;
                      }
                    },
              ),
              screen: SegnoScreen.main,
            )
            ..save(at: DateTime.utc(2026, 12), png: [1])
            ..save(at: DateTime.utc(2026, 12), png: [2]);
      await pumpEventQueue();
      expect(started, [1]);
      first.complete('/data/capture/a.png');
      await pumpEventQueue();
      expect(started, [1, 2]);
      expect(overlapped, isFalse);
      await cubit.close();
    });

    test('close stops following requests', () async {
      final cubit = ScreenCaptureCubit(
        log: silentLog,
        repository: testConsoleServices(captureRequests: requests.stream),
        screen: SegnoScreen.main,
      );
      await cubit.close();
      expect(requests.hasListener, isFalse);
    });
  });
}
