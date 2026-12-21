import 'package:flutter_test/flutter_test.dart';
import 'package:session_repository/session_repository.dart';

void main() {
  group(SessionControls, () {
    test('delivers inside the send, in the order sent', () async {
      final controls = SessionControls();
      final heard = <String>[];
      controls
        ..follow(
          loaded: () => heard.add('loaded'),
          release: () async => heard.add('release'),
        )
        ..commands.listen(
          (command) => heard.add(switch (command) {
            NewSessionCommand() => 'new',
            SaveSessionCommand() => 'save',
            OpenSessionCommand(:final id) => 'open $id',
            RefreshSessionsCommand() => 'refresh',
          }),
        );
      await controls.releaseHeld();
      controls
        ..sessionLoaded()
        ..command(const NewSessionCommand())
        ..command(const SaveSessionCommand())
        ..command(const OpenSessionCommand('a'))
        ..command(const RefreshSessionsCommand());

      expect(heard, ['release', 'loaded', 'new', 'save', 'open a', 'refresh']);
    });

    test('a send with no follower does nothing, and is not kept for a '
        'later one', () async {
      final controls = SessionControls();
      await controls.releaseHeld();
      expect(
        () => controls
          ..sessionLoaded()
          ..command(const SaveSessionCommand()),
        returnsNormally,
      );
      final heard = <Object?>[];
      controls
        ..follow(
          loaded: () => heard.add('loaded'),
          release: () async => heard.add('release'),
        )
        ..commands.listen(heard.add);
      await pumpEventQueue();
      expect(heard, isEmpty);
    });

    test('a follower that stopped hears nothing more', () async {
      final controls = SessionControls();
      final heard = <String>[];
      final unfollow = controls.follow(
        loaded: () => heard.add('loaded'),
        release: () async => heard.add('release'),
      );
      controls.sessionLoaded();
      unfollow();
      controls.sessionLoaded();
      await controls.releaseHeld();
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
