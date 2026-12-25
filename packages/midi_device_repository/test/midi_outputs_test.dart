import 'package:flutter_test/flutter_test.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:midi_device_repository/system.dart';
import 'package:segno_engine/segno_engine.dart' show MidiOutputClient;
import 'package:segno_engine/testing.dart';

void main() {
  const din = (id: 'din:/dev/ttyAMA0', name: 'MIDI Out');
  const synth = (id: 'synth', name: 'Synth');

  late FakeMidiOutputBindings bindings;
  late OpenMidiOutputs open;
  late MidiDeviceRepository repository;

  setUp(() {
    bindings = FakeMidiOutputBindings(devices: const [din, synth]);
    open = OpenMidiOutputs();
    repository = MidiDeviceRepository(
      captures: null,
      outputs: nativeMidiOutputs(
        client: () => MidiOutputClient(bindings: bindings, outputs: open),
      ),
      loadSavedDevice: () async => null,
      saveSavedDevice: ({required id, required name}) async {},
      pollInterval: Duration.zero,
    );
    addTearDown(repository.dispose);
  });

  test('lists the outputs and opens only those in use', () {
    expect(repository.outputs, const [
      MidiOutputDevice(id: 'din:/dev/ttyAMA0', name: 'MIDI Out'),
      MidiOutputDevice(id: 'synth', name: 'Synth'),
    ]);
    expect(repository.outputs.first.isDin, isTrue);
    expect(repository.outputs.last.isDin, isFalse);
    expect(open.byDevice, isEmpty);

    repository.useOutputs({'synth'});
    expect(open.byDevice.keys, ['synth']);
    expect(repository.outputs.last.open, isTrue);
    repository
      ..useOutputs({'synth'})
      ..refresh();
    expect(bindings.calls.where((c) => c == 'open synth'), hasLength(1));

    repository.useOutputs(const {});
    expect(open.byDevice, isEmpty);
  });

  test('an output in use opens when it is plugged in, and again after a '
      'replug', () async {
    final seen = <List<MidiOutputDevice>>[];
    final subscription = repository.outputChanges.listen(seen.add);
    addTearDown(subscription.cancel);
    repository.useOutputs({'late'});
    bindings.devices = const [(id: 'late', name: 'Late')];
    repository
      ..refresh()
      ..refresh();
    expect(open.byDevice.keys, ['late']);
    bindings.devices = const [];
    repository.refresh();
    expect(open.byDevice, isEmpty);
    await pumpEventQueue();
    expect(seen, const [
      [MidiOutputDevice(id: 'late', name: 'Late', open: true)],
      <MidiOutputDevice>[],
    ]);
  });

  test('an output unplugged and plugged in between two polls is opened '
      'again', () {
    repository.useOutputs({'synth'});
    final before = open.byDevice['synth'];
    bindings.disconnect();
    repository.refresh();
    expect(open.byDevice['synth'], isNotNull);
    expect(open.byDevice['synth'], isNot(before));
  });

  test('an output that does not open is tried again', () {
    bindings.openResult = 3;
    repository.useOutputs({'synth'});
    expect(repository.outputs.last.open, isFalse);
    bindings.openResult = 0;
    repository.refresh();
    expect(open.byDevice.keys, ['synth']);
  });

  test('a platform with no MIDI output is reported and lists none', () {
    Object? failure;
    final outputs = nativeMidiOutputs(
      client: () => MidiOutputClient(
        bindings: FakeMidiOutputBindings(createReturnsNull: true),
        outputs: open,
      ),
      onFailure: (error, _) => failure = error,
    );
    expect(outputs, isNull);
    expect(failure, isNotNull);
  });
}
