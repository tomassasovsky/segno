import 'dart:io';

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

    // The binding resolves and fills its buffer; what it lists depends on the
    // host, so only the call is checked.
    client.enumerate();
    expect(
      client.open('segno-no-such-port', (_, _, _, _) {}),
      isNot(0),
      reason: 'no port has this id',
    );
    expect(client.close(), 0);
    client.dispose();
    expect(client.isDisposed, isTrue);
  });

  test('a serial port is listed first, only while it is named', () {
    // Any file stands in for the port: listing it only looks that it is there.
    final file = File('pubspec.yaml').absolute.path;
    final client = openNativeMidiClient(serialPort: file);
    addTearDown(() => openNativeMidiClient(serialPort: '').dispose());
    addTearDown(client.dispose);

    final first = client.enumerate().first;
    expect(first.id, 'din:$file');
    expect(first.name, 'MIDI In');
    expect(client.open(first.id, (_, _, _, _) {}), isNot(0));

    openNativeMidiClient(serialPort: '').dispose();
    expect(
      client.enumerate().map((port) => port.id),
      isNot(contains(startsWith('din:'))),
    );
  });
}
