import 'dart:async';
import 'dart:typed_data';

import 'package:companion/takes/takes.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:takes_repository/takes_repository.dart';

import '../scripted_takes.dart';

class _MockEditRepository extends Mock implements EditRepository;

void main() {
  group(ListeningCubit, () {
    late TakesConsole console;
    late ScriptedTakes takes;
    late EditRepository edits;

    setUp(() {
      console = TakesConsole();
      takes = ScriptedTakes()
        ..picture = Uint8List(kPeakCount)
        ..bytes = 92000000;
      edits = _MockEditRepository();
      when(edits.stop).thenAnswer((_) async {});
    });

    /// Runs [act] in fake time on a cubit that has heard how things are.
    void run(void Function(FakeAsync time, ListeningCubit cubit) act) =>
        fakeAsync((time) {
          final cubit = ListeningCubit(
            console: console,
            takes: takes,
            edits: edits,
            takeId: 'a',
          );
          time.flushMicrotasks();
          act(time, cubit);
          unawaited(cubit.close());
          time.flushMicrotasks();
          expect(time.pendingTimers, isEmpty);
        });

    void listen(
      FakeAsync time,
      ListeningCubit cubit, {
      Duration from = Duration.zero,
    }) {
      takes.calls.clear();
      unawaited(cubit.listen(name: 'Take a', at: null, from: from));
      time.flushMicrotasks();
    }

    test('begins anew when the take is trimmed', () {
      takes.keep([localTake('a')]);
      run((time, cubit) {
        listen(time, cubit);
        takes.hear(const Duration(seconds: 47));
        unawaited(cubit.stop());
        time.flushMicrotasks();
        expect(cubit.state.position, const Duration(seconds: 47));

        takes.keep([
          localTake('a', trim: const TakeStretch(from: 480000, to: 960000)),
        ]);
        time.flushMicrotasks();
        expect(cubit.state.position, Duration.zero);
      });
    });

    group('listen', () {
      test('plays a take that is here, after an edit has stopped', () {
        takes.keep([localTake('a')]);
        run((time, cubit) {
          listen(time, cubit, from: const Duration(seconds: 5));
          verify(edits.stop).called(1);
          expect(takes.calls, ['listen a 5']);
          expect(cubit.state.isPlaying, isTrue);

          takes.hear(const Duration(seconds: 6));
          expect(cubit.state.position, const Duration(seconds: 6));
        });
      });

      test('brings the mix of one that is not here, and then plays it', () {
        run((time, cubit) {
          expect(cubit.state.bytes, 92000000);
          listen(time, cubit, from: const Duration(seconds: 5));
          expect(takes.calls, ['get a mix Take a']);
          expect(cubit.state.isAwaited, isTrue);
          expect(cubit.state.isPlaying, isFalse);

          takes
            ..come(comingTake('a'))
            ..keep([localTake('a')])
            ..come(null);
          time.flushMicrotasks();
          expect(takes.calls.last, 'listen a 5');
          expect(cubit.state.isAwaited, isFalse);
          expect(cubit.state.isPlaying, isTrue);
        });
      });

      test('waits for one that comes with every track already', () {
        takes.come(comingTake('a', files: TakeFiles.everyTrack));
        run((time, cubit) {
          listen(time, cubit);
          expect(takes.calls, isEmpty);
          expect(cubit.state.isAwaited, isTrue);
        });
      });

      test('asks again for one that did not fit', () {
        takes.come(comingTake('a', halt: DownloadHalt.space));
        run((time, cubit) {
          listen(time, cubit);
          expect(takes.calls, ['get a mix Take a']);
        });
      });

      for (final (why, download) in [
        ('it does not fit', comingTake('a', halt: DownloadHalt.space)),
        ('it is deleted', comingTake('a', halt: DownloadHalt.gone)),
        ('another take comes', comingTake('b')),
      ]) {
        test('waits no longer when $why', () {
          run((time, cubit) {
            listen(time, cubit);
            takes
              ..come(comingTake('a'))
              ..come(download);
            time.flushMicrotasks();
            expect(cubit.state.isOn, isFalse);
          });
        });
      }

      test('goes on waiting while Segno records or is off', () {
        run((time, cubit) {
          listen(time, cubit);
          takes
            ..come(comingTake('a', halt: DownloadHalt.recording))
            ..come(comingTake('a', halt: DownloadHalt.console));
          time.flushMicrotasks();
          expect(cubit.state.isAwaited, isTrue);
        });
      });

      test('does nothing without the take and without the console', () {
        console.link(ConsoleLinkStatus.lost);
        run((time, cubit) {
          listen(time, cubit);
          expect(takes.calls, isEmpty);
          expect(cubit.state.isOn, isFalse);
        });
      });

      test('shows the picture that was here before, without any console', () {
        console
          ..access = null
          ..link(ConsoleLinkStatus.none);
        takes
          ..picture = Uint8List(kPeakCount)
          ..keep([localTake('a')]);
        run((time, cubit) {
          time.flushMicrotasks();
          expect(cubit.state.picture, isNotNull);
        });
      });

      test('moves to another place while it plays', () {
        takes.keep([localTake('a')]);
        run((time, cubit) {
          listen(time, cubit);
          listen(time, cubit, from: const Duration(seconds: 60));
          expect(takes.calls, ['pause', 'listen a 60']);
          expect(cubit.state.isPlaying, isTrue);
          expect(cubit.state.position, const Duration(seconds: 60));
        });
      });

      test('starts from the front again after its end', () {
        takes.keep([localTake('a')]);
        run((time, cubit) {
          listen(time, cubit, from: const Duration(seconds: 60));
          takes.hear(null);
          expect(cubit.state.isPlaying, isFalse);
          expect(cubit.state.position, Duration.zero);
        });
      });

      test('says that this device cannot play it, until the next try', () {
        takes
          ..keep([localTake('a')])
          ..unplayable = const TakePlayerException('/takes/a/master.wav');
        run((time, cubit) {
          listen(time, cubit);
          expect(cubit.state.isPlaying, isFalse);
          expect(cubit.state.isUnplayable, isTrue);

          takes.unplayable = null;
          listen(time, cubit);
          expect(cubit.state.isPlaying, isTrue);
          expect(cubit.state.isUnplayable, isFalse);
        });
      });
    });

    group('stop', () {
      test('keeps the place', () {
        takes.keep([localTake('a')]);
        run((time, cubit) {
          listen(time, cubit);
          takes.hear(const Duration(seconds: 9));
          unawaited(cubit.stop());
          time.flushMicrotasks();
          expect(takes.calls.last, 'pause');
          expect(cubit.state.isPlaying, isFalse);
          expect(cubit.state.position, const Duration(seconds: 9));
        });
      });

      test('ends the download that it waited for', () {
        run((time, cubit) {
          listen(time, cubit);
          takes.come(comingTake('a'));
          time.flushMicrotasks();
          unawaited(cubit.stop());
          time.flushMicrotasks();
          expect(takes.calls.last, 'stopDownload');
          expect(cubit.state.isOn, isFalse);
        });
      });

      test('lets a download of every track go on', () {
        takes.come(comingTake('a', files: TakeFiles.everyTrack));
        run((time, cubit) {
          listen(time, cubit);
          unawaited(cubit.stop());
          time.flushMicrotasks();
          expect(takes.calls, isEmpty);
        });
      });
    });

    test('leaving does not play what comes later, and lets it come', () {
      run((time, cubit) {
        listen(time, cubit);
        takes.come(comingTake('a'));
        unawaited(cubit.leave());
        time.flushMicrotasks();
        takes.keep([localTake('a')]);
        time.flushMicrotasks();
        expect(takes.calls, ['get a mix Take a']);
      });
    });

    test('closing stops the sound', () async {
      takes.keep([localTake('a')]);
      final cubit = ListeningCubit(
        console: console,
        takes: takes,
        edits: edits,
        takeId: 'a',
      );
      await pumpEventQueue();
      await cubit.listen(name: 'Take a', at: null);
      await cubit.close();
      expect(takes.calls.last, 'pause');
    });

    group('the picture', () {
      setUp(() => takes.picture = null);

      test('is there at once when the console has it, even while it plays', () {
        takes.picture = Uint8List(kPeakCount);
        console.transport();
        run(
          (time, cubit) => expect(cubit.state.picture, hasLength(kPeakCount)),
        );
      });

      test('does not hold the size up while the console makes it', () {
        late Completer<void> made;
        takes
          ..picture = Uint8List(kPeakCount)
          ..onPeaks = () => (made = Completer()).future;
        run((time, cubit) {
          expect(cubit.state.picture, isNull);
          expect(cubit.state.bytes, 92000000);

          made.complete();
          time.flushMicrotasks();
          expect(cubit.state.picture, isNotNull);
        });
      });

      for (final (wait, start, end) in [
        (
          PictureWait.playing,
          (TakesConsole console) => console.transport(),
          (TakesConsole console) => console.transport(playing: false),
        ),
        (
          PictureWait.recording,
          (TakesConsole console) => console.rig(takeArmed: true),
          (TakesConsole console) => console.rig(),
        ),
        (
          PictureWait.console,
          (TakesConsole console) => console.link(ConsoleLinkStatus.lost),
          (TakesConsole console) => console.link(ConsoleLinkStatus.online),
        ),
      ]) {
        test('waits for ${wait.name}, and comes after it', () {
          start(console);
          run((time, cubit) {
            expect(cubit.state.pictureWait, wait);
            time.elapse(const Duration(minutes: 1));
            expect(takes.calls, ['peaks a']);

            takes.picture = Uint8List(kPeakCount);
            end(console);
            time.flushMicrotasks();
            expect(cubit.state.picture, isNotNull);
          });
        });
      }

      test('is asked for again when the console gave no reason', () {
        run((time, cubit) {
          expect(cubit.state.pictureWait, isNull);
          takes.picture = Uint8List(kPeakCount);
          time.elapse(const Duration(seconds: 5));
          expect(cubit.state.picture, isNotNull);
          time.elapse(const Duration(minutes: 1));
          expect(takes.calls, ['peaks a', 'peaks a']);
        });
      });
    });
  });
}
