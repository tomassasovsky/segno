import 'package:flutter_test/flutter_test.dart';
import 'package:segno_engine/segno_engine.dart';
import 'package:segno_engine/testing.dart';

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

    test('names the serial port, when given one, before the handle', () {
      final bindings = FakeMidiBindings();
      addTearDown(
        MidiClient(bindings: bindings, serialPort: '/dev/ttyAMA0').dispose,
      );
      expect(bindings.calls, ['serial port', 'create']);
      expect(bindings.serialPort, '/dev/ttyAMA0');

      final desktop = FakeMidiBindings();
      addTearDown(MidiClient(bindings: desktop).dispose);
      expect(desktop.calls, ['create']);
    });

    test('allocates a handle on construction', () {
      final bindings = FakeMidiBindings();
      final client = MidiClient(bindings: bindings)..dispose();
      expect(bindings.calls, ['create', 'destroy']);
      expect(client.isDisposed, isTrue);
    });

    test('a port whose device was unplugged is no longer connected', () {
      final bindings = FakeMidiBindings();
      final client = MidiClient(bindings: bindings);
      addTearDown(client.dispose);
      expect(client.isConnected, isFalse);
      client.open('a', _ignore);
      expect(client.isConnected, isTrue);
      bindings.connected = false;
      expect(client.isConnected, isFalse);
      client.open('a', _ignore);
      expect(client.isConnected, isTrue);
    });

    group('enumerate', () {
      test('projects native ports into MidiInputPorts', () {
        const ports = <MidiInputPort>[
          (id: 'uid-1', name: 'Foot Controller', isDefault: true),
          (id: 'uid-2', name: 'Keystep ♪', isDefault: false),
        ];
        final client = MidiClient(bindings: FakeMidiBindings(devices: ports));
        addTearDown(client.dispose);

        expect(client.enumerate(), ports);
      });

      test('reads a name cut at the field without splitting a character', () {
        // 254 one-byte characters, then a three-byte one: only 255 bytes fit
        // before the NUL, so the whole note is dropped, not split.
        final client = MidiClient(
          bindings: FakeMidiBindings(
            devices: [(id: 'uid', name: '${'a' * 254}♪', isDefault: false)],
          ),
        );
        addTearDown(client.dispose);

        expect(client.enumerate().single.name, 'a' * 254);
      });

      test('returns an empty list when the native call fails', () {
        final client = MidiClient(
          bindings: FakeMidiBindings(
            devices: const [(id: 'uid-1', name: 'Pedal', isDefault: false)],
            enumerateResult: 3,
          ),
        );
        addTearDown(client.dispose);
        expect(client.enumerate(), isEmpty);
      });

      test('reports at most 64 ports', () {
        final client = MidiClient(
          bindings: FakeMidiBindings(
            devices: [
              for (var i = 0; i < 65; i++)
                (id: 'uid-$i', name: 'Port $i', isDefault: false),
            ],
          ),
        );
        addTearDown(client.dispose);
        final ports = client.enumerate();
        expect(ports, hasLength(64));
        expect(ports.last.id, 'uid-63');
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

      test(
        'after a failed open, a close still drops what was queued',
        () async {
          final bindings = FakeMidiBindings(openResult: 3);
          final client = MidiClient(bindings: bindings);
          addTearDown(client.dispose);
          final received = <int>[];

          expect(
            client.open('busy', (_, data1, _, _) => received.add(data1)),
            3,
          );
          bindings.lastOpenedCallback!(0x90, 60, 100, 1);
          client.close();
          await pumpEventQueue();

          expect(received, isEmpty);
        },
      );

      test('a dispose with the port open drops what was queued', () async {
        final bindings = FakeMidiBindings();
        final client = MidiClient(bindings: bindings);
        final received = <int>[];

        client.open('uid-1', (_, data1, _, _) => received.add(data1));
        bindings.lastOpenedCallback!(0x90, 60, 100, 1);
        client.dispose();
        await pumpEventQueue();

        expect(received, isEmpty);
        expect(bindings.calls, ['create', 'open', 'destroy']);
      });
    });

    test('close delegates to the native handle', () {
      final bindings = FakeMidiBindings();
      final client = MidiClient(bindings: bindings);
      addTearDown(client.dispose);

      expect(client.close(), 0);
      expect(bindings.calls, ['create', 'close']);
    });

    test('close returns the native code', () {
      final client = MidiClient(bindings: FakeMidiBindings(closeResult: 2));
      addTearDown(client.dispose);
      expect(client.close(), 2);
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
      expect(
        () => client.open('uid-1', (_, _, _, _) {}),
        throwsA(isA<MidiException>()),
      );
    });
  });

  group('OpenMidiCaptures', () {
    late OpenMidiCaptures captures;
    late List<Map<String, OpenMidiCapture>> seen;

    setUp(() {
      captures = OpenMidiCaptures();
      seen = [];
      // Synchronous: what a listener reads is the list at that moment.
      captures.changes.listen((_) => seen.add(captures.byDevice));
    });

    MidiCaptureHandle handleOf(FakeMidiBindings bindings) =>
        MidiCaptureHandle(bindings.handle);

    test('lists a port from its open until its close', () {
      final bindings = FakeMidiBindings();
      final client = MidiClient(bindings: bindings, captures: captures);
      addTearDown(client.dispose);

      client.open('uid-1', _ignore);
      expect(seen, [
        {'uid-1': OpenMidiCapture(handle: handleOf(bindings), generation: 1)},
      ]);
      client.close();
      expect(seen.last, isEmpty);
      // Unlisted before the native close detaches it.
      expect(bindings.calls.last, 'close');
      expect(seen, hasLength(2));
    });

    test('a reopen is a new generation; a failed open lists nothing', () {
      final bindings = FakeMidiBindings();
      final client = MidiClient(bindings: bindings, captures: captures);
      addTearDown(client.dispose);

      client
        ..open('uid-1', _ignore)
        ..open('uid-1', _ignore);
      expect(captures.byDevice['uid-1']!.generation, 2);
      expect(seen.map((s) => s.length), [1, 0, 1]);

      bindings.openResult = 3;
      client.open('uid-1', _ignore);
      expect(captures.byDevice, isEmpty);
    });

    test('a dispose unlists the port; each client has its own handle', () {
      final first = FakeMidiBindings();
      final second = FakeMidiBindings();
      final a = MidiClient(bindings: first, captures: captures)
        ..open('uid-1', _ignore);
      final b = MidiClient(bindings: second, captures: captures)
        ..open('uid-2', _ignore);
      addTearDown(b.dispose);
      expect(handleOf(first), isNot(handleOf(second)));
      expect(captures.byDevice['uid-2']!.handle, handleOf(second));

      a.dispose();
      expect(captures.byDevice.keys, ['uid-2']);
      expect(a.isDisposed, isTrue);
    });

    test('a client closing does not unlist another that opened the same '
        'device since', () {
      final a = MidiClient(bindings: FakeMidiBindings(), captures: captures)
        ..open('uid-1', _ignore);
      final second = FakeMidiBindings();
      final b = MidiClient(bindings: second, captures: captures)
        ..open('uid-1', _ignore);
      addTearDown(b.dispose);

      a.dispose();
      expect(captures.byDevice['uid-1']!.handle, handleOf(second));
    });
  });

  group('MidiException', () {
    test('toString carries the message', () {
      expect(const MidiException('boom').toString(), 'MidiException: boom');
    });
  });
}
