import 'package:midi_client/midi_client.dart';
import 'package:midi_client/testing.dart';
import 'package:test/test.dart';

void _ignore(int status, int data1, int data2, int timestampMicros) {}

void main() {
  group('MidiClient', () {
    test('throws when the native handle cannot be allocated', () {
      final bindings = FakeMidiBindings(createReturnsNull: true);
      expect(
        () => MidiClient(bindings: bindings),
        throwsA(isA<MidiException>()),
      );
    });

    test('allocates a handle on construction', () {
      final bindings = FakeMidiBindings();
      final client = MidiClient(bindings: bindings)..dispose();
      expect(bindings.calls, ['create', 'destroy']);
      expect(client.isDisposed, isTrue);
    });

    group('enumerate', () {
      test('projects native ports into MidiDevices', () {
        final bindings = FakeMidiBindings(
          devices: const [
            MidiDevice(id: 'uid-1', name: 'Foot Controller', isDefault: true),
            MidiDevice(id: 'uid-2', name: 'Keystep'),
          ],
        );
        final client = MidiClient(bindings: bindings);
        addTearDown(client.dispose);

        expect(client.enumerate(), const [
          MidiDevice(id: 'uid-1', name: 'Foot Controller', isDefault: true),
          MidiDevice(id: 'uid-2', name: 'Keystep'),
        ]);
      });

      test('returns an empty list when there are no ports', () {
        final client = MidiClient(bindings: FakeMidiBindings());
        addTearDown(client.dispose);
        expect(client.enumerate(), isEmpty);
      });
    });

    group('open', () {
      test('passes the id through and returns the code', () {
        final bindings = FakeMidiBindings();
        final client = MidiClient(bindings: bindings);
        addTearDown(client.dispose);

        final result = client.open('uid-2', _ignore);

        expect(result, 0);
        expect(bindings.lastOpenedId, 'uid-2');
        expect(bindings.calls, ['create', 'open']);
      });

      test('delivers what the native callback receives', () async {
        final bindings = FakeMidiBindings();
        final client = MidiClient(bindings: bindings);
        addTearDown(client.dispose);
        final received = <List<int>>[];

        client.open(
          'uid-2',
          (status, data1, data2, timestampMicros) =>
              received.add([status, data1, data2, timestampMicros]),
        );
        bindings.lastOpenedCallback!(0x93, 60, 100, 4242);
        await pumpEventQueue();

        expect(received, [
          [0x93, 60, 100, 4242],
        ]);
      });

      test('drops messages queued before a close', () async {
        final bindings = FakeMidiBindings();
        final client = MidiClient(bindings: bindings);
        addTearDown(client.dispose);
        final received = <int>[];

        client.open('uid-2', (status, data1, data2, _) => received.add(data1));
        bindings.lastOpenedCallback!(0x90, 60, 100, 1);
        client.close();
        await pumpEventQueue();

        expect(received, isEmpty);
      });

      test('a re-open drops what the previous port queued', () async {
        final bindings = FakeMidiBindings();
        final client = MidiClient(bindings: bindings);
        addTearDown(client.dispose);
        final received = <String>[];

        client.open('uid-1', (_, data1, _, _) => received.add('uid-1 $data1'));
        bindings.lastOpenedCallback!(0x90, 60, 100, 1);
        client.open('uid-2', (_, data1, _, _) => received.add('uid-2 $data1'));
        bindings.lastOpenedCallback!(0x90, 62, 100, 2);
        await pumpEventQueue();

        expect(received, ['uid-2 62']);
      });

      test('surfaces a non-zero failure code (e.g. device in use)', () {
        final bindings = FakeMidiBindings(openResult: 3);
        final client = MidiClient(bindings: bindings);
        addTearDown(client.dispose);

        expect(client.open('missing', _ignore), 3);
      });
    });

    test('close delegates to the native handle', () {
      final bindings = FakeMidiBindings();
      final client = MidiClient(bindings: bindings);
      addTearDown(client.dispose);

      expect(client.close(), 0);
      expect(bindings.calls, ['create', 'close']);
    });

    test('dispose is idempotent', () {
      final bindings = FakeMidiBindings();
      MidiClient(bindings: bindings)
        ..dispose()
        ..dispose();
      expect(bindings.calls.where((c) => c == 'destroy').length, 1);
    });

    test('throws after dispose', () {
      final client = MidiClient(bindings: FakeMidiBindings())..dispose();
      expect(client.enumerate, throwsA(isA<MidiException>()));
      expect(client.close, throwsA(isA<MidiException>()));
    });
  });

  group('MidiException', () {
    test('toString carries the message', () {
      expect(const MidiException('boom').toString(), 'MidiException: boom');
    });
  });
}
