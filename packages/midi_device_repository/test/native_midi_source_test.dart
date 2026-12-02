import 'package:flutter_test/flutter_test.dart';
import 'package:midi_device_repository/system.dart';
import 'package:segno_engine/segno_engine.dart' show MidiClient, MidiException;
import 'package:segno_engine/testing.dart';

/// `nativeMidiCaptures`: losing MIDI never aborts launch, so a platform
/// whose MIDI handle cannot be built gets no factory instead of a throw.
void main() {
  test('a client that cannot be built gives no factory and reports the '
      'failure once', () {
    final failures = <Object>[];

    final captures = nativeMidiCaptures(
      client: () =>
          MidiClient(bindings: FakeMidiBindings(createReturnsNull: true)),
      onFailure: (error, _) => failures.add(error),
    );

    expect(captures, isNull);
    expect(failures, [isA<MidiException>()]);
  });

  test('a failure with no handler still gives no factory', () {
    expect(
      nativeMidiCaptures(
        client: () =>
            MidiClient(bindings: FakeMidiBindings(createReturnsNull: true)),
      ),
      isNull,
    );
  });

  test('a working client gives a factory of separate captures, after a '
      'probe it disposed', () async {
    final bindings = <FakeMidiBindings>[];
    final failures = <Object>[];

    final captures = nativeMidiCaptures(
      client: () {
        final next = FakeMidiBindings();
        bindings.add(next);
        return MidiClient(bindings: next);
      },
      onFailure: (error, _) => failures.add(error),
    );
    await pumpEventQueue();

    expect(failures, isEmpty);
    expect(bindings.single.calls, ['create', 'close', 'destroy']);
    final first = captures!();
    final second = captures();
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    expect(first, isNot(same(second)));
    expect(bindings, hasLength(3));
    first.open('uid-1');
    expect(bindings[1].lastOpenedId, 'uid-1');
    expect(bindings[2].lastOpenedId, isNull);
  });
}
