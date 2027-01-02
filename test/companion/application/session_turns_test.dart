import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/companion/application/session_turns.dart';

class _MockLooperRepository extends Mock implements LooperRepository;

void main() {
  group(SessionTurns, () {
    const done = CommandAnswer.ok();
    late LooperRepository looper;
    late SessionTurns turns;
    late List<String> ran;

    setUp(() {
      looper = _MockLooperRepository();
      when(() => looper.sessionRevision).thenReturn(1);
      turns = SessionTurns(looper);
      ran = [];
    });

    Future<CommandAnswer> run(
      Object thing,
      String name, {
      Future<void>? until,
    }) => turns.run(thing, () async {
      await until;
      ran.add(name);
      return done;
    });

    test('runs the changes of one thing in order, and those of another '
        'meanwhile', () async {
      final held = Completer<void>();
      final first = run('a', 'first', until: held.future);
      final second = run('a', 'second');

      expect(await run('b', 'other'), done);
      expect(ran, ['other']);

      held.complete();
      expect(await Future.wait([first, second]), everyElement(done));
      expect(ran, ['other', 'first', 'second']);
    });

    test(
      'refuses a change whose session is over when it has its turn',
      () async {
        final held = Completer<void>();
        final first = run('a', 'first', until: held.future);
        final second = run('a', 'second');
        // The first one runs already.
        await pumpEventQueue();

        when(() => looper.sessionRevision).thenReturn(2);
        held.complete();

        expect(await first, done);
        expect(
          await second,
          const CommandAnswer.refused(CommandReason.sessionBusy),
        );
        expect(ran, ['first']);
        expect(await run('a', 'third'), done);
      },
    );

    test('goes on after a change that throws', () async {
      final broken = turns.run('a', () => throw StateError('broken'));
      final next = run('a', 'next');

      await expectLater(broken, throwsStateError);
      expect(await next, done);
    });
  });
}
