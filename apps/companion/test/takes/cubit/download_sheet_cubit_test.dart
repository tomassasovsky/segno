import 'dart:async';

import 'package:companion/takes/cubit/download_sheet_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:screen_client/testing.dart';
import 'package:screen_repository/screen_repository.dart';

import '../scripted_takes.dart';

void main() {
  group(DownloadSheetCubit, () {
    late TakesConsole console;
    late ScriptedTakes takes;
    late FakeScreenClient screen;

    setUp(() {
      console = TakesConsole([item('a')]);
      takes = ScriptedTakes()..bytes = 415000000;
      screen = FakeScreenClient();
    });

    void run(void Function(FakeAsync time, DownloadSheetCubit cubit) act) =>
        fakeAsync((time) {
          final cubit = DownloadSheetCubit(
            takeId: 'a',
            console: console,
            takes: takes,
            screen: ScreenRepository(screen: screen),
          );
          time.flushMicrotasks();
          act(time, cubit);
          unawaited(cubit.close());
          time.flushMicrotasks();
          expect(time.pendingTimers, isEmpty);
        });

    test('knows how much comes, and keeps the screen on until it closes', () {
      run((time, cubit) {
        expect(cubit.state.bytes, 415000000);
        expect(screen.calls, [true]);
      });
      expect(screen.calls, [true, false]);
    });

    test('asks a console that did not say it again', () {
      takes.bytes = null;
      run((time, cubit) {
        expect(cubit.state.bytes, isNull);
        takes.bytes = 1000;
        time.elapse(const Duration(seconds: 5));
        expect(cubit.state.bytes, 1000);
      });
    });

    test('asks for the size once the tracks are ready', () {
      console.list([item('a', stems: StemsStatus.coming)]);
      run((time, cubit) {
        expect(
          cubit.state,
          const DownloadSheetState(isOnline: true, stems: StemsStatus.coming),
        );
        console.list([item('a')]);
        time.flushMicrotasks();
        expect(cubit.state.bytes, 415000000);
      });
    });

    test('asks once the console is there', () {
      console.link(ConsoleLinkStatus.lost);
      run((time, cubit) {
        expect(cubit.state, const DownloadSheetState(isOnline: false));
        console.link(ConsoleLinkStatus.online);
        time.flushMicrotasks();
        expect(
          cubit.state,
          const DownloadSheetState(isOnline: true, bytes: 415000000),
        );
      });
    });
  });
}
