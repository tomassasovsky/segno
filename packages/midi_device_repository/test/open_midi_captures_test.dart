import 'package:flutter_test/flutter_test.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:midi_device_repository/system.dart';
import 'package:segno_engine/segno_engine.dart'
    show MidiCaptureHandle, MidiClient, MidiInputPort;
import 'package:segno_engine/testing.dart';

/// The registry's native captures record themselves in [OpenMidiCaptures],
/// which the instrument repository attaches to the engine (#1197 D8): one
/// capture per device serves both the controls and the instruments.
void main() {
  const a = (id: 'A', name: 'FCB1010', isDefault: false);
  const b = (id: 'B', name: 'Keystep', isDefault: false);

  late OpenMidiCaptures captures;
  late List<FakeMidiBindings> bindings;
  late MidiDeviceRepository repository;

  /// What the host lists: the scanner (the first client left) enumerates.
  void plugged(List<MidiInputPort> ports) => bindings.first.devices = ports;

  FakeMidiBindings bindingsOf(String id) =>
      bindings.skip(1).firstWhere((b) => b.lastOpenedId == id);

  int opensOf(String id) => bindings
      .where((b) => b.lastOpenedId == id)
      .expand((b) => b.calls)
      .where((call) => call == 'open')
      .length;

  setUp(() {
    captures = OpenMidiCaptures();
    bindings = [];
    final factory = nativeMidiCaptures(
      client: () {
        final next = FakeMidiBindings(devices: const [a, b]);
        bindings.add(next);
        return MidiClient(bindings: next, captures: captures);
      },
    );
    // The factory's probe was disposed; the scanner is the next client.
    bindings.removeAt(0);
    repository = MidiDeviceRepository(
      captures: factory,
      loadSavedDevice: () async => null,
      saveSavedDevice: ({required id, required name}) async {},
      pollInterval: Duration.zero,
    );
  });

  tearDown(() => repository.dispose());

  test('every plugged-in device is captured once and listed', () {
    expect(captures.byDevice.keys, unorderedEquals(['A', 'B']));
    expect(
      captures.byDevice['B']!.handle,
      MidiCaptureHandle(bindingsOf('B').handle),
    );
    expect(opensOf('A'), 1);
    expect(opensOf('B'), 1);
  });

  test('unplugging B unlists only B; B back is a new generation', () {
    final aBefore = captures.byDevice['A'];
    final bBefore = captures.byDevice['B']!.generation;

    plugged(const [a]);
    repository.refresh();
    expect(captures.byDevice.keys, ['A']);
    expect(captures.byDevice['A'], aBefore);

    plugged(const [a, b]);
    repository.refresh();
    expect(captures.byDevice['B']!.generation, greaterThan(bBefore));
    expect(captures.byDevice['A'], aBefore);
    // The same capture reopened: still one per device.
    expect(opensOf('B'), 2);
  });

  test('selecting B for control opens no second capture', () async {
    final before = captures.byDevice;
    await repository.select('B');
    expect(repository.connection.selectedId, 'B');
    expect(captures.byDevice, before);
    expect(opensOf('B'), 1);
  });

  test('disposing the repository unlists every capture', () async {
    await repository.dispose();
    expect(captures.byDevice, isEmpty);
  });
}
