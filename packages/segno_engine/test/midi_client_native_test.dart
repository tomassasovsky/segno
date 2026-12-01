import 'package:flutter_test/flutter_test.dart';
import 'package:segno_engine/segno_engine.dart';

/// [openNativeMidiClient] against the engine library this suite's build hook
/// links: every `le_midi_*` binding resolves and takes the arguments it is
/// given. A misspelled symbol or a wrong parameter type throws here (a
/// lookup or argument error) instead of on the appliance.
void main() {
  test('the native MIDI capture enumerates, refuses an unknown port, closes '
      'and disposes', () {
    final client = openNativeMidiClient();
    addTearDown(client.dispose);

    // The host's ports read the same twice in a row, and none of them is
    // the id opened below.
    final ports = client.enumerate();
    expect(client.enumerate(), ports);
    expect(ports.map((p) => p.id), isNot(contains('segno-no-such-port')));
    expect(
      client.open('segno-no-such-port', (_, _, _, _) {}),
      isNot(0),
      reason: 'no port has this id',
    );
    expect(client.close(), 0);
    client.dispose();
    expect(client.isDisposed, isTrue);
  });
}
