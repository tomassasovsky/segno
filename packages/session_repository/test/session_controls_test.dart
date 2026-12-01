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
        ..releases.listen((_) => heard.add('release'))
        ..loadedBindings.listen((encoded) => heard.add('bindings $encoded'))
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
        ..releases.listen(heard.add)
        ..loadedBindings.listen(heard.add)
        ..commands.listen(heard.add);
      await pumpEventQueue();
      expect(heard, isEmpty);
    });

    test('a cancelled follower hears nothing more', () async {
      final controls = SessionControls();
      final heard = <String>[];
      final subscription = controls.loadedBindings.listen(heard.add);
      controls.loadBindings('first');
      await subscription.cancel();
      controls.loadBindings('second');
      expect(heard, ['first']);
    });
  });
}
