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
            OpenSongCommand(:final id, :final setlist, :final savedLoops) =>
              'song $id of $setlist, loops: $savedLoops',
            RefreshSessionsCommand() => 'refresh',
          }),
        )
        ..releaseHeld()
        ..sessionLoaded()
        ..newSessionStarted()
        ..command(const NewSessionCommand())
        ..command(const SaveSessionCommand())
        ..command(const OpenSessionCommand('a'))
        ..command(const OpenSongCommand('b', setlist: 'Gig', savedLoops: false))
        ..command(const RefreshSessionsCommand());

      expect(heard, [
        'release',
        'loaded',
        'new session',
        'new',
        'save',
        'open a',
        'song b of Gig, loops: false',
        'refresh',
      ]);
    });

    test('a follower of the setlist commands can answer one with a session '
        'command', () {
      final controls = SessionControls();
      final heard = <String>[];
      controls
        ..commands.listen((command) {
          if (command is OpenSongCommand) heard.add('song ${command.id}');
        })
        ..setlistCommands.listen((command) {
          switch (command) {
            case NextSongCommand():
              heard.add('next');
            case PreviousSongCommand():
              heard.add('previous');
            case GoToSongCommand(:final id):
              controls.command(
                OpenSongCommand(id, setlist: 'Gig', savedLoops: true),
              );
          }
        })
        ..setlistCommand(const NextSongCommand())
        ..setlistCommand(const PreviousSongCommand())
        ..setlistCommand(const GoToSongCommand('a'));

      expect(heard, ['next', 'previous', 'song a']);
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
