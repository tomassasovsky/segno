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
      console = TakesConsole([item('a'), item('b'), item('c')]);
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
        unawaited(cubit.getTracks('a'));
        expect(takes.calls, ['get a everyTrack Take a']);

        console.link(ConsoleLinkStatus.quiet);
        time.flushMicrotasks();
        unawaited(cubit.getTracks('b'));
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

    group('the tracks of a take', () {
      TakeDownload tracks(String id, {DownloadHalt? halt}) =>
          comingTake(id, files: TakeFiles.everyTrack, halt: halt);

      test('are finished once all of them are here', () {
        run((time, cubit) {
          takes.come(tracks('a'));
          time.flushMicrotasks();
          expect(cubit.state.finished, isNull);

          takes
            ..keep([localTake('a', files: TakeFiles.everyTrack)])
            ..come(null);
          time.flushMicrotasks();
          expect(cubit.state.finished, 'a');
          expect(takes.calls, isEmpty);
        });
      });

      test('are not finished when they are stopped, nor begun again', () {
        run((time, cubit) {
          takes.come(tracks('a'));
          time.flushMicrotasks();
          unawaited(cubit.stop('a'));
          time.flushMicrotasks();
          expect(cubit.state, const DownloadState());
          expect(takes.calls, ['stopDownload']);
        });
      });

      test('go on after a take that came before them', () {
        run((time, cubit) {
          takes.come(tracks('a'));
          time.flushMicrotasks();
          takes.come(comingTake('b'));
          time.flushMicrotasks();
          expect(cubit.state.next, ['a']);
          expect(cubit.state.isComing('a'), isTrue);

          takes.come(null);
          time.flushMicrotasks();
          expect(takes.calls, ['get a everyTrack Take a']);
        });
      });

      test('do not go on when they were stopped meanwhile', () {
        run((time, cubit) {
          takes.come(tracks('a'));
          time.flushMicrotasks();
          takes.come(comingTake('b'));
          time.flushMicrotasks();
          unawaited(cubit.stop('a'));
          expect(cubit.state.isComing('a'), isFalse);
          expect(cubit.state.of('b'), isNotNull);

          takes.come(null);
          time.flushMicrotasks();
          expect(takes.calls, isEmpty);
        });
      });

      test('go on at the next link when the console went away meanwhile', () {
        run((time, cubit) {
          takes.come(tracks('a'));
          time.flushMicrotasks();
          takes.come(comingTake('b'));
          console.link(ConsoleLinkStatus.lost);
          time.flushMicrotasks();
          takes.come(null);
          time.flushMicrotasks();
          expect(takes.calls, isEmpty);

          console.link(ConsoleLinkStatus.online);
          time.flushMicrotasks();
          expect(takes.calls, ['get a everyTrack Take a']);
        });
      });

      for (final halt in [DownloadHalt.space, DownloadHalt.gone]) {
        test('go on after a take that ended by ${halt.name}, which still says '
            'so', () {
          run((time, cubit) {
            takes.come(tracks('a'));
            time.flushMicrotasks();
            takes.come(tracks('b', halt: halt));
            time.flushMicrotasks();
            expect(takes.calls, ['get a everyTrack Take a']);

            takes.come(tracks('a'));
            time.flushMicrotasks();
            expect(cubit.state.tracksOf('a')?.halt, isNull);
            expect(cubit.state.tracksOf('b')?.halt, halt);
            expect(cubit.state.areComing('b'), isFalse);
          });
        });
      }

      test('do not take turns when none of them has room', () {
        run((time, cubit) {
          takes.come(tracks('a'));
          time.flushMicrotasks();
          takes.come(tracks('b', halt: DownloadHalt.space));
          time.flushMicrotasks();
          takes.come(tracks('a', halt: DownloadHalt.space));
          time.flushMicrotasks();
          expect(takes.calls, ['get a everyTrack Take a']);
        });
      });

      test('do not go on when the console deleted the take', () {
        run((time, cubit) {
          takes.come(tracks('a'));
          time.flushMicrotasks();
          takes.come(comingTake('b'));
          console.list([item('b')]);
          time.flushMicrotasks();
          takes.come(null);
          time.flushMicrotasks();
          expect(takes.calls, isEmpty);
          expect(cubit.state, const DownloadState());
        });
      });

      test('go on when the take before them is gone or has no room', () {
        for (final halt in [DownloadHalt.space, DownloadHalt.gone]) {
          takes = ScriptedTakes();
          run((time, cubit) {
            takes.come(tracks('a'));
            time.flushMicrotasks();
            takes.come(comingTake('b', halt: halt));
            time.flushMicrotasks();
            expect(takes.calls, ['get a everyTrack Take a']);
          });
        }
      });

      test('go on after the mix of the same take', () {
        run((time, cubit) {
          takes.come(tracks('a'));
          time.flushMicrotasks();
          takes.come(comingTake('a'));
          time.flushMicrotasks();
          expect(cubit.state.areComing('a'), isTrue);

          takes.come(null);
          time.flushMicrotasks();
          expect(takes.calls, ['get a everyTrack Take a']);
        });
      });

      test('are asked for once the console tells its takes', () {
        console = TakesConsole();
        run((time, cubit) {
          takes.come(tracks('a'));
          time.flushMicrotasks();
          takes
            ..come(comingTake('b'))
            ..come(null);
          time.flushMicrotasks();
          expect(cubit.state.areComing('a'), isTrue);
          expect(takes.calls, isEmpty);

          console.list([item('a')]);
          time.flushMicrotasks();
          expect(takes.calls, ['get a everyTrack Take a']);
        });
      });

      test('each say that they had no room, and come at the next link', () {
        run((time, cubit) {
          for (final id in ['a', 'b', 'c']) {
            takes.come(tracks(id));
          }
          time.flushMicrotasks();
          for (final id in ['c', 'b', 'a']) {
            takes.come(tracks(id, halt: DownloadHalt.space));
            time.flushMicrotasks();
          }
          for (final id in ['a', 'b', 'c']) {
            expect(cubit.state.tracksOf(id)?.halt, DownloadHalt.space);
            expect(cubit.state.isComing(id), isFalse);
          }

          // The player looks at none of them, and makes room.
          takes.come(null);
          time.flushMicrotasks();
          takes.calls.clear();
          console
            ..link(ConsoleLinkStatus.lost)
            ..link(ConsoleLinkStatus.online);
          time.flushMicrotasks();
          expect(cubit.state.failed, isEmpty);
          expect(cubit.state.next, hasLength(3));
          expect(takes.calls, hasLength(1));
        });
      });

      test('that were gone say so until the next link', () {
        run((time, cubit) {
          takes.come(tracks('a', halt: DownloadHalt.gone));
          time.flushMicrotasks();
          takes
            ..come(comingTake('b'))
            ..come(null);
          time.flushMicrotasks();
          expect(cubit.state.tracksOf('a')?.halt, DownloadHalt.gone);

          console
            ..link(ConsoleLinkStatus.lost)
            ..link(ConsoleLinkStatus.online);
          time.flushMicrotasks();
          expect(cubit.state, const DownloadState());
          expect(takes.calls, isEmpty);
        });
      });

      test('nothing is said here of what Edit gets for one track', () {
        run((time, cubit) {
          takes.come(
            const TakeDownload(
              takeId: 'a',
              files: null,
              bytes: 0,
              total: 1,
              halt: DownloadHalt.space,
            ),
          );
          time.flushMicrotasks();
          takes.come(null);
          time.flushMicrotasks();
          expect(cubit.state, const DownloadState());
        });
      });
    });
  });
}
