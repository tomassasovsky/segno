import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/notices/notices.dart';

Notice _notice(
  String id, {
  NoticeTone tone = NoticeTone.neutral,
  NoticeAction? action,
  bool explains = false,
}) => Notice(
  id: id,
  title: (_) => id,
  tone: tone,
  action: action,
  explains: explains,
);

void main() {
  group(NoticesCubit, () {
    test('starts with nothing on screen', () async {
      final cubit = NoticesCubit();
      expect(cubit.state, const NoticesState());
      expect(cubit.state.banner, isNull);
      expect(cubit.state.passing(), isNull);
      await cubit.close();
    });

    group('durations', () {
      test('four seconds for a neutral or success message', () {
        expect(_notice('a').duration, const Duration(seconds: 4));
        expect(
          _notice('a', tone: NoticeTone.success).duration,
          const Duration(seconds: 4),
        );
      });

      test('six for a warning, eight with an action, ten to explain or for '
          'detail', () {
        expect(
          _notice('a', tone: NoticeTone.warning).duration,
          const Duration(seconds: 6),
        );
        expect(
          _notice(
            'a',
            tone: NoticeTone.warning,
            action: NoticeAction(label: (_) => 'Undo', onPressed: () {}),
          ).duration,
          const Duration(seconds: 8),
        );
        expect(
          _notice('a', explains: true).duration,
          const Duration(seconds: 10),
        );
        expect(
          Notice(id: 'a', title: (_) => 'a', detailed: true).duration,
          const Duration(seconds: 10),
        );
        expect(
          Notice(id: 'a', title: (_) => 'a', brief: true).duration,
          const Duration(seconds: 4),
        );
        expect(
          Notice(id: 'a', title: (_) => 'a', brief: true).onScreen,
          const Duration(milliseconds: 4500),
        );
      });

      test('a brief confirmation holds, then counts down from its last '
          'change', () {
        fakeAsync((async) {
          final cubit = NoticesCubit()
            ..show(Notice(id: 'pedal', title: (_) => 'Volume', brief: true));
          async.elapse(const Duration(milliseconds: 500));
          expect(cubit.state.message!.left, 1);
          async.elapse(const Duration(seconds: 2));
          expect(cubit.state.message!.left, closeTo(0.5, 0.02));
          cubit.show(Notice(id: 'pedal', title: (_) => 'Volume', brief: true));
          async.elapse(const Duration(seconds: 4));
          expect(cubit.state.message, isNotNull);
          expect(cubit.state.message!.left, closeTo(1 / 8, 0.02));
          async.elapse(const Duration(milliseconds: 500));
          expect(cubit.state.message, isNull);
          unawaited(cubit.close());
        });
      });

      test(
        'a detailed message cut short by a press is said again after it',
        () {
          fakeAsync((async) {
            final cubit = NoticesCubit()
              ..show(Notice(id: 'session', title: (_) => 'a', detailed: true))
              ..show(_notice('refused', tone: NoticeTone.warning));
            expect(cubit.state.message?.notice.id, 'refused');
            async.elapse(const Duration(seconds: 6));
            expect(cubit.state.message?.notice.id, 'session');
            unawaited(cubit.close());
          });
        },
      );

      test('a detailed message does not wait in the explanations queue', () {
        fakeAsync((async) {
          final cubit = NoticesCubit()
            ..show(_notice('bluetooth', explains: true))
            ..show(Notice(id: 'session', title: (_) => 'a', detailed: true));
          expect(cubit.state.message?.notice.id, 'session');
          unawaited(cubit.close());
        });
      });
    });

    group('show', () {
      test('a message goes by itself after its duration', () {
        fakeAsync((async) {
          final cubit = NoticesCubit()
            ..show(_notice('saved', tone: NoticeTone.success));
          expect(cubit.state.message?.notice.id, 'saved');
          async.elapse(const Duration(milliseconds: 3999));
          expect(cubit.state.message, isNotNull);
          async.elapse(const Duration(milliseconds: 1));
          expect(cubit.state.message, isNull);
          unawaited(cubit.close());
        });
      });

      test('the newest message replaces the last, with no queue', () {
        fakeAsync((async) {
          final cubit = NoticesCubit()
            ..show(_notice('first'))
            ..show(_notice('second', tone: NoticeTone.warning));
          expect(cubit.state.message?.notice.id, 'second');
          async.elapse(const Duration(seconds: 6));
          // The first never comes back.
          expect(cubit.state.message, isNull);
          unawaited(cubit.close());
        });
      });

      test('the same id again restarts its time', () {
        fakeAsync((async) {
          final cubit = NoticesCubit()..show(_notice('saved'));
          final first = cubit.state.message!;
          async.elapse(const Duration(seconds: 3));
          cubit.show(_notice('saved'));
          final second = cubit.state.message!;
          expect(second.serial, greaterThan(first.serial));
          expect(second.notice.id, first.notice.id);
          async.elapse(const Duration(seconds: 3));
          expect(cubit.state.message, isNotNull);
          async.elapse(const Duration(seconds: 1));
          expect(cubit.state.message, isNull);
          unawaited(cubit.close());
        });
      });

      test('one-time explanations wait for each other, so none is lost', () {
        fakeAsync((async) {
          final cubit = NoticesCubit()
            ..show(_notice('bluetooth', explains: true))
            ..show(_notice('boot mode', explains: true))
            ..show(_notice('tuner', explains: true));
          expect(cubit.state.message?.notice.id, 'bluetooth');
          async.elapse(const Duration(seconds: 10));
          expect(cubit.state.message?.notice.id, 'boot mode');
          async.elapse(const Duration(seconds: 10));
          expect(cubit.state.message?.notice.id, 'tuner');
          async.elapse(const Duration(seconds: 10));
          expect(cubit.state.message, isNull);
          unawaited(cubit.close());
        });
      });

      test('a press replaces an explanation, which is said again after '
          'it, before the waiting ones', () {
        fakeAsync((async) {
          final cubit = NoticesCubit()
            ..show(_notice('bluetooth', explains: true))
            ..show(_notice('tuner', explains: true))
            ..show(_notice('refused', tone: NoticeTone.warning));
          expect(cubit.state.message?.notice.id, 'refused');
          async.elapse(const Duration(seconds: 6));
          expect(cubit.state.message?.notice.id, 'bluetooth');
          async.elapse(const Duration(seconds: 10));
          expect(cubit.state.message?.notice.id, 'tuner');
          unawaited(cubit.close());
        });
      });

      test('a newer word on a waiting cause replaces its queued copy', () {
        fakeAsync((async) {
          final cubit = NoticesCubit()
            ..show(_notice('bluetooth', explains: true))
            ..show(_notice('refused', tone: NoticeTone.warning))
            ..show(_notice('bluetooth', explains: true));
          expect(cubit.state.message?.notice.id, 'bluetooth');
          async.elapse(const Duration(seconds: 10));
          expect(cubit.state.message, isNull);
          unawaited(cubit.close());
        });
      });

      test('clearing the explanation on screen brings up the next', () {
        fakeAsync((async) {
          final cubit = NoticesCubit()
            ..show(_notice('update', explains: true))
            ..show(_notice('bluetooth', explains: true))
            ..clear('update');
          expect(cubit.state.message?.notice.id, 'bluetooth');
          unawaited(cubit.close());
        });
      });

      test('raising its id ends the explanation and brings up the next', () {
        fakeAsync((async) {
          final cubit = NoticesCubit()
            ..show(_notice('update', explains: true))
            ..show(_notice('bluetooth', explains: true))
            ..raise(_notice('update', tone: NoticeTone.warning));
          expect(cubit.state.message?.notice.id, 'bluetooth');
          unawaited(cubit.close());
        });
      });

      test('a message with the id of a must-act message is dropped', () {
        final cubit = NoticesCubit()
          ..raise(_notice('mix', tone: NoticeTone.critical))
          ..show(_notice('mix', tone: NoticeTone.warning));
        expect(cubit.state.message, isNull);
        expect(cubit.state.banner?.notice.id, 'mix');
        addTearDown(cubit.close);
      });
    });

    group('showOnTrack', () {
      test('routes the message to its track and leaves the bar alone', () {
        fakeAsync((async) {
          final cubit = NoticesCubit()
            ..showOnTrack(1, _notice('rec', tone: NoticeTone.warning));
          expect(cubit.state.message, isNull);
          expect(cubit.state.trackMessage(1)?.notice.id, 'rec');
          expect(cubit.state.trackMessage(0), isNull);
          async.elapse(const Duration(seconds: 6));
          expect(cubit.state.trackMessage(1), isNull);
          unawaited(cubit.close());
        });
      });

      test('each track keeps its own message and its own time', () {
        fakeAsync((async) {
          final cubit = NoticesCubit()
            ..showOnTrack(0, _notice('a', tone: NoticeTone.warning));
          async.elapse(const Duration(seconds: 3));
          cubit.showOnTrack(2, _notice('b', tone: NoticeTone.warning));
          expect(cubit.state.passing()?.channel, 2);
          async.elapse(const Duration(seconds: 3));
          expect(cubit.state.trackMessage(0), isNull);
          expect(cubit.state.trackMessage(2)?.notice.id, 'b');
          async.elapse(const Duration(seconds: 3));
          expect(cubit.state.trackMessage(2), isNull);
          unawaited(cubit.close());
        });
      });

      test('a newer message on the same track replaces the older', () {
        fakeAsync((async) {
          final cubit = NoticesCubit()
            ..showOnTrack(0, _notice('a', tone: NoticeTone.warning));
          async.elapse(const Duration(seconds: 5));
          cubit.showOnTrack(0, _notice('b', tone: NoticeTone.warning));
          async.elapse(const Duration(seconds: 2));
          // The first's timer must not end the second.
          expect(cubit.state.trackMessage(0)?.notice.id, 'b');
          async.elapse(const Duration(seconds: 4));
          expect(cubit.state.trackMessage(0), isNull);
          unawaited(cubit.close());
        });
      });
    });

    group('passing', () {
      test("is the newest of the bar's message and the tracks'", () {
        fakeAsync((async) {
          final cubit = NoticesCubit()
            ..show(_notice('saved'))
            ..showOnTrack(1, _notice('rec', tone: NoticeTone.warning));
          expect(cubit.state.passing()?.channel, 1);
          cubit.show(_notice('loaded'));
          expect(cubit.state.passing()?.channel, isNull);
          expect(cubit.state.passing()?.shown.notice.id, 'loaded');
          unawaited(cubit.close());
        });
      });

      test('leaves out a track whose card says it', () {
        fakeAsync((async) {
          final cubit = NoticesCubit()
            ..show(_notice('saved'))
            ..showOnTrack(1, _notice('rec', tone: NoticeTone.warning));
          final onCard = cubit.state.passing(onCard: (channel) => channel < 4);
          expect(onCard?.shown.notice.id, 'saved');
          final offCard = cubit.state.passing(onCard: (channel) => channel > 3);
          expect(offCard?.channel, 1);
          unawaited(cubit.close());
        });
      });

      test("leaves out the bar's message its screen already says, not a "
          "track's", () {
        fakeAsync((async) {
          final cubit = NoticesCubit()
            ..showOnTrack(1, _notice('rec', tone: NoticeTone.warning))
            ..show(_notice('saved'));
          expect(cubit.state.passing(leaves: {'saved'})?.channel, 1);
          expect(
            cubit.state.passing(leaves: {'other'})?.shown.notice.id,
            'saved',
          );
          unawaited(cubit.close());
        });
      });

      test('is nothing while held', () {
        fakeAsync((async) {
          final cubit = NoticesCubit()
            ..show(_notice('saved'))
            ..setHeld(held: true);
          expect(cubit.state.passing(), isNull);
          unawaited(cubit.close());
        });
      });
    });

    group('raise and clear', () {
      test('a must-act message stays until it is cleared', () {
        fakeAsync((async) {
          final cubit = NoticesCubit()
            ..raise(_notice('lost', tone: NoticeTone.critical));
          async.elapse(const Duration(minutes: 5));
          expect(cubit.state.banner?.notice.id, 'lost');
          cubit.clear('lost');
          expect(cubit.state.banner, isNull);
          unawaited(cubit.close());
        });
      });

      test('critical outranks warning, then the newest wins', () {
        final cubit = NoticesCubit()
          ..raise(_notice('fx', tone: NoticeTone.warning))
          ..raise(_notice('lost', tone: NoticeTone.critical))
          ..raise(_notice('monitor', tone: NoticeTone.warning));
        expect(cubit.state.banner?.notice.id, 'lost');
        cubit.clear('lost');
        expect(cubit.state.banner?.notice.id, 'monitor');
        cubit.clear('monitor');
        expect(cubit.state.banner?.notice.id, 'fx');
        addTearDown(cubit.close);
      });

      test('success and neutral rank alike: the newest wins', () {
        final cubit = NoticesCubit()
          ..raise(_notice('saved', tone: NoticeTone.success))
          ..raise(_notice('starting'));
        expect(cubit.state.banner?.notice.id, 'starting');
        addTearDown(cubit.close);
      });

      test('raising a standing id again keeps its place (SEG-230)', () {
        // A backup's progress raised again must not hide a message that
        // came up after the backup started.
        final progress = Notice(id: 'backup', title: (_) => '62%');
        final cubit = NoticesCubit()
          ..raise(_notice('backup'))
          ..raise(_notice('update'))
          ..raise(progress);
        expect(cubit.state.banner?.notice.id, 'update');
        expect(
          cubit.state.banners.map((banner) => banner.notice),
          contains(progress),
        );
        addTearDown(cubit.close);
      });

      test('raising ends the passing message with its id', () {
        final cubit = NoticesCubit()
          ..show(_notice('mix', tone: NoticeTone.warning))
          ..showOnTrack(1, _notice('mix', tone: NoticeTone.warning))
          ..raise(_notice('mix', tone: NoticeTone.critical));
        expect(cubit.state.message, isNull);
        expect(cubit.state.trackMessage(1), isNull);
        addTearDown(cubit.close);
      });

      test('raising again replaces the standing one', () {
        final cubit = NoticesCubit()
          ..raise(_notice('lost', tone: NoticeTone.critical))
          ..raise(
            Notice(
              id: 'lost',
              title: (_) => 'again',
              tone: NoticeTone.critical,
            ),
          );
        expect(cubit.state.banners, hasLength(1));
        expect(
          cubit.state.banner?.notice.title(
            lookupAppLocalizations(const Locale('en')),
          ),
          'again',
        );
        addTearDown(cubit.close);
      });

      test('clear ends a passing message too, and emits nothing when '
          'nothing has the id', () async {
        final cubit = NoticesCubit()..show(_notice('saved'));
        final emitted = <NoticesState>[];
        final sub = cubit.stream.listen(emitted.add);
        cubit
          ..clear('other')
          ..clear('saved');
        await Future<void>.delayed(Duration.zero);
        expect(emitted, hasLength(1));
        expect(cubit.state.message, isNull);
        await sub.cancel();
        await cubit.close();
      });
    });

    group('setHeld', () {
      test('drops passing messages and keeps must-act ones behind it', () {
        final cubit = NoticesCubit()
          ..show(_notice('saved'))
          ..showOnTrack(0, _notice('rec', tone: NoticeTone.warning))
          ..raise(_notice('lost', tone: NoticeTone.critical))
          ..setHeld(held: true);
        expect(cubit.state.message, isNull);
        expect(cubit.state.trackMessage(0), isNull);
        expect(cubit.state.banner, isNull);
        cubit
          ..show(_notice('later'))
          ..showOnTrack(1, _notice('later', tone: NoticeTone.warning));
        expect(cubit.state.message, isNull);
        expect(cubit.state.tracks, isEmpty);
        cubit.setHeld(held: false);
        expect(cubit.state.banner?.notice.id, 'lost');
        expect(cubit.state.message, isNull);
        addTearDown(cubit.close);
      });

      test('keeps the explanations for after it, the one cut short first', () {
        fakeAsync((async) {
          final cubit = NoticesCubit()
            ..show(_notice('update', explains: true))
            ..setHeld(held: true)
            ..show(_notice('bluetooth', explains: true));
          expect(cubit.state.message, isNull);
          cubit.setHeld(held: false);
          expect(cubit.state.message?.notice.id, 'update');
          async.elapse(const Duration(seconds: 10));
          expect(cubit.state.message?.notice.id, 'bluetooth');
          unawaited(cubit.close());
        });
      });
    });
  });
}
