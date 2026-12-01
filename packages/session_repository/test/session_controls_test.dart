import 'package:flutter_test/flutter_test.dart';
import 'package:session_repository/session_repository.dart';

void main() {
  group(SessionControls, () {
    test('holds the bindings in force, empty until set', () {
      final controls = SessionControls();
      expect(controls.bindingsInForce, isEmpty);
      controls.setBindingsInForce('remap');
      expect(controls.bindingsInForce, 'remap');
    });

    test('delivers inside the send, in the order sent', () {
      final controls = SessionControls();
      final heard = <String>[];
      controls
        ..follow(
          loadedBindings: (encoded) => heard.add('bindings $encoded'),
          release: () => heard.add('release'),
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
        ..loadBindings('remap')
        ..command(const NewSessionCommand())
        ..command(const SaveSessionCommand())
        ..command(const OpenSessionCommand('a'))
        ..command(const RefreshSessionsCommand());

      expect(heard, [
        'release',
        'bindings remap',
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
          ..loadBindings('remap')
          ..command(const SaveSessionCommand()),
        returnsNormally,
      );
      final heard = <Object?>[];
      controls
        ..follow(loadedBindings: heard.add, release: () => heard.add(null))
        ..commands.listen(heard.add);
      await pumpEventQueue();
      expect(heard, isEmpty);
    });

    test('a follower that stopped hears nothing more', () {
      final controls = SessionControls();
      final heard = <String>[];
      final unfollow = controls.follow(
        loadedBindings: heard.add,
        release: () => heard.add('release'),
      );
      controls.loadBindings('first');
      unfollow();
      controls
        ..loadBindings('second')
        ..releaseHeld();
      expect(heard, ['first']);
    });

    test("a follower's throw reaches the sender", () {
      final controls = SessionControls()
        ..follow(
          loadedBindings: (_) => throw StateError('bindings'),
          release: () => throw StateError('release'),
        );
      expect(
        () => controls.loadBindings('remap'),
        throwsA(
          isA<StateError>().having((e) => e.message, 'message', 'bindings'),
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
