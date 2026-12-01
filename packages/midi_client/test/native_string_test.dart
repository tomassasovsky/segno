import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:midi_client/midi_client.dart';
import 'package:midi_client/src/midi_types.dart';
import 'package:midi_client/src/native_string.dart';
import 'package:midi_client/testing.dart';
import 'package:test/test.dart';

void main() {
  group('readNativeString', () {
    late Pointer<le_midi_info> info;

    setUp(() => info = calloc<le_midi_info>());
    tearDown(() => calloc.free(info));

    void fill(List<int> bytes) {
      for (var i = 0; i < bytes.length; i++) {
        info.ref.id[i] = bytes[i];
      }
    }

    test('stops at the NUL terminator', () {
      fill([...utf8.encode('uid-1'), 0, ...utf8.encode('stale')]);
      expect(readNativeString(info.ref.id), 'uid-1');
    });

    test('reads an empty field as an empty string', () {
      expect(readNativeString(info.ref.id), '');
    });

    test('decodes UTF-8', () {
      fill([...utf8.encode('Teclado ñ ♪'), 0]);
      expect(readNativeString(info.ref.id), 'Teclado ñ ♪');
    });

    test('reads malformed bytes as U+FFFD', () {
      fill([0x41, 0xff, 0x42, 0]);
      expect(readNativeString(info.ref.id), 'A\u{FFFD}B');
    });

    test('reads no further than the field', () {
      fill(List.filled(kNativeStringCapacity, 0x61));
      expect(readNativeString(info.ref.id), 'a' * kNativeStringCapacity);
    });
  });

  group('a port name the fake writes', () {
    MidiDevice roundTrip(String name) {
      final client = MidiClient(
        bindings: FakeMidiBindings(
          devices: [MidiDevice(id: 'uid', name: name)],
        ),
      );
      addTearDown(client.dispose);
      return client.enumerate().single;
    }

    test('keeps a name that fits', () {
      expect(roundTrip('Keystep ♪').name, 'Keystep ♪');
    });

    test('drops a code point that would cross the terminator', () {
      // 254 one-byte characters, then a three-byte one: only 255 bytes fit
      // before the NUL, so the whole note is dropped, not split.
      final name = '${'a' * 254}♪';
      expect(roundTrip(name).name, 'a' * 254);
    });
  });
}
