import 'package:flutter_test/flutter_test.dart';
import 'package:segno_engine/segno_engine.dart';
import 'package:segno_engine/testing.dart';

void main() {
  late OpenMidiOutputs outputs;
  setUp(() => outputs = OpenMidiOutputs());

  test('throws where the platform has no MIDI output', () {
    expect(
      () => MidiOutputClient(
        bindings: FakeMidiOutputBindings(createReturnsNull: true),
        outputs: outputs,
      ),
      throwsA(isA<MidiException>()),
    );
  });

  test('lists the ports', () {
    const ports = <MidiOutputPort>[
      (id: 'din:/dev/ttyAMA0', name: 'MIDI Out'),
      (id: 'b', name: 'Drum machine'),
    ];
    final client = MidiOutputClient(
      bindings: FakeMidiOutputBindings(devices: ports),
      outputs: outputs,
    );
    addTearDown(client.dispose);
    expect(client.enumerate(), ports);
  });

  test('an open port is listed until just before it closes', () {
    final bindings = FakeMidiOutputBindings();
    final client = MidiOutputClient(bindings: bindings, outputs: outputs);
    final seen = <String>[];
    final subscription = outputs.changes.listen(
      (_) => seen.add('${outputs.byDevice.keys} after ${bindings.calls.last}'),
    );
    addTearDown(subscription.cancel);

    expect(client.open('a'), 0);
    expect(client.open('b'), 0);
    client
      ..close()
      ..open('a')
      ..dispose()
      ..dispose();

    expect(seen, [
      '(a) after open a',
      '() after open a',
      '(b) after open b',
      '() after open b',
      '(a) after open a',
      '() after open a',
    ]);
    expect(bindings.calls, [
      'create',
      'open a',
      'open b',
      'close',
      'open a',
      'destroy',
    ]);
    expect(() => client.open('a'), throwsA(isA<MidiException>()));
  });

  test('a port that does not open is not listed', () {
    final client = MidiOutputClient(
      bindings: FakeMidiOutputBindings()..openResult = 3,
      outputs: outputs,
    );
    addTearDown(client.dispose);
    expect(client.open('a'), 3);
    expect(outputs.byDevice, isEmpty);
  });

  test('a port whose device was unplugged is no longer connected', () {
    final bindings = FakeMidiOutputBindings(
      devices: const [(id: 'a', name: 'A')],
    );
    final client = MidiOutputClient(
      bindings: bindings,
      outputs: OpenMidiOutputs(),
    );
    addTearDown(client.dispose);
    expect(client.isConnected, isFalse);
    client.open('a');
    expect(client.isConnected, isTrue);
    bindings.disconnect();
    expect(client.isConnected, isFalse);
    client.open('a');
    expect(client.isConnected, isTrue);
  });
}
