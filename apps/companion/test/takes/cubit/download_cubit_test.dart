import 'dart:async';

import 'package:companion/takes/takes.dart';
import 'package:console_repository/console_repository.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:takes_repository/takes_repository.dart';

import '../scripted_takes.dart';

void main() {
  group(DownloadCubit, () {
    late TakesConsole console;
    late ScriptedTakes takes;

    setUp(() {
      console = TakesConsole();
      takes = ScriptedTakes();
    });

    /// Runs [act] in fake time on a cubit that has heard how things are.
    void run(void Function(FakeAsync time, DownloadCubit cubit) act) =>
        fakeAsync((time) {
          final cubit = DownloadCubit(console: console, takes: takes);
          time.flushMicrotasks();
          act(time, cubit);
          unawaited(cubit.close());
          time.flushMicrotasks();
          expect(time.pendingTimers, isEmpty);
        });

    test('tells the download of the take that comes, and of no other', () {
      takes.come(comingTake('a'));
      run((time, cubit) {
        expect(cubit.state.of('a'), comingTake('a'));
        expect(cubit.state.of('b'), isNull);
      });
    });

    for (final (halt, isComing) in [
      (null, true),
      (DownloadHalt.recording, true),
      (DownloadHalt.console, true),
      (DownloadHalt.space, false),
      (DownloadHalt.gone, false),
    ]) {
      test('${isComing ? 'still' : 'no longer'} counts on a take that is '
          '${halt == null ? 'on its way' : 'halted by ${halt.name}'}', () {
        takes.come(comingTake('a', halt: halt));
        run((time, cubit) => expect(cubit.state.isComing('a'), isComing));
      });
    }

    test('gets every track of a take, and only from a console that is on', () {
      run((time, cubit) {
        unawaited(cubit.getTracks('a', name: 'Take a', at: null));
        expect(takes.calls, ['get a everyTrack Take a']);

        console.link(ConsoleLinkStatus.quiet);
        time.flushMicrotasks();
        unawaited(cubit.getTracks('b', name: 'Take b', at: null));
        expect(takes.calls, hasLength(1));
      });
    });

    for (final halt in [DownloadHalt.console, DownloadHalt.space]) {
      test('goes on from ${halt.name} with the access of a new link', () {
        console.state = const ConsoleState(link: ConsoleLinkStatus.lost);
        takes.come(comingTake('a', halt: halt));
        run((time, _) {
          time.elapse(const Duration(minutes: 1));
          expect(takes.calls, isEmpty);

          console.link(ConsoleLinkStatus.online);
          time.flushMicrotasks();
          expect(takes.calls, ['resume 192.168.1.20']);
        });
      });
    }

    test('does not start one over that runs while the link comes back', () {
      takes.come(comingTake('a'));
      run((time, _) {
        console
          ..link(ConsoleLinkStatus.quiet)
          ..link(ConsoleLinkStatus.online);
        time.elapse(const Duration(minutes: 1));
        expect(takes.calls, isEmpty);
      });
    });

    test('tries a file again that failed while the link stayed', () {
      run((time, _) {
        takes.come(comingTake('a', halt: DownloadHalt.console));
        time.elapse(const Duration(seconds: 4));
        expect(takes.calls, isEmpty);

        time.elapse(const Duration(seconds: 1));
        expect(takes.calls, ['resume 192.168.1.20']);
      });
    });

    test('drops a take that the console did not have, at the next link', () {
      console.state = const ConsoleState(link: ConsoleLinkStatus.lost);
      takes.come(comingTake('a', halt: DownloadHalt.gone));
      run((time, cubit) {
        console.link(ConsoleLinkStatus.online);
        time.flushMicrotasks();
        expect(takes.calls, ['stopDownload']);
        expect(cubit.state.download, isNull);
      });
    });
  });
}
