import 'package:flutter_test/flutter_test.dart';
import 'package:session_repository/session_repository.dart';

void main() {
  group(SessionControls, () {
    test('delivers inside the send, in the order sent', () {
      final controls = SessionControls();
      final heard = <String>[];
      controls
        ..follow(
          loaded: () => heard.add('loaded'),
          release: () => heard.add('release'),
          newSession: () => heard.add('new session'),
        )
        ..commands.listen(
          (command) => heard.add(switch (command) {
            NewSessionCommand() => 'new',
            SaveSessionCommand() => 'save',
            OpenSessionCommand(:final id) => 'open $id',
            RefreshSessionsCommand() => 'refresh',
          }),
        )
        ..releaseHeld()
        ..sessionLoaded()
        ..newSessionStarted()
        ..command(const NewSessionCommand())
        ..command(const SaveSessionCommand())
        ..command(const OpenSessionCommand('a'))
        ..command(const RefreshSessionsCommand());

      expect(heard, [
        'release',
        'loaded',
        'new session',
        'new',
        'save',
        'open a',
        'refresh',
      ]);
    });

    test('a send with no follower does nothing, and is not kept for a '
        'later one', () async {
      final controls = SessionControls();
      expect(
        () => controls
          ..releaseHeld()
          ..sessionLoaded()
          ..command(const SaveSessionCommand()),
        returnsNormally,
      );
      final heard = <Object?>[];
      controls
        ..follow(
          loaded: () => heard.add('loaded'),
          release: () => heard.add('release'),
        )
        ..commands.listen(heard.add);
      await pumpEventQueue();
      expect(heard, isEmpty);
    });

    test('a follower that stopped hears nothing more', () {
      final controls = SessionControls();
      final heard = <String>[];
      final unfollow = controls.follow(
        loaded: () => heard.add('loaded'),
        release: () => heard.add('release'),
      );
      controls.sessionLoaded();
      unfollow();
      controls
        ..sessionLoaded()
        ..releaseHeld();
      expect(heard, ['loaded']);
    });

    test("a follower's throw reaches the sender", () {
      final controls = SessionControls()
        ..follow(
          loaded: () => throw StateError('loaded'),
          release: () => throw StateError('release'),
        );
      expect(
        controls.sessionLoaded,
        throwsA(
          isA<StateError>().having((e) => e.message, 'message', 'loaded'),
        ),
      );
      expect(
        controls.releaseHeld,
        throwsA(
          isA<StateError>().having((e) => e.message, 'message', 'release'),
        ),
      );
    });
  });
}
