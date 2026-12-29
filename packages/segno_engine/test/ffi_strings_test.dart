import 'dart:convert';
import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:segno_engine/src/ffi_strings.dart';
import 'package:segno_engine/src/generated/segno_engine_bindings.dart';

void main() {
  test('readNativeText reads a name cut inside a character (SEG-316)', () {
    final ptr = calloc<Char>(8);
    try {
      for (final (i, byte) in [0x43, 0x61, 0x66, 0xC3].indexed) {
        ptr[i] = byte;
      }
      expect(readNativeText(ptr), 'Caf\u{FFFD}');
      ptr[4] = 0xA9;
      expect(readNativeText(ptr), 'Café');
    } finally {
      calloc.free(ptr);
    }
  });

  group('writeNativeString / readNativeString round trip', () {
    test('a multi-byte character straddling the capacity boundary is dropped '
        'whole, not split into a replacement character', () {
      // 254 ASCII bytes + a 2-byte 'é' (0xC3 0xA9) = 256 encoded bytes,
      // one more than the 255 bytes available (kNativeStringCapacity of
      // 256, minus 1 for the NUL terminator). The raw byte-count cut used
      // before this fix would keep the 'é' lead byte (0xC3) without its
      // continuation byte, and readNativeString's
      // utf8.decode(allowMalformed: true) would then substitute a U+FFFD
      // replacement character for that dangling lead byte.
      final value = '${'a' * 254}é';
      final ptr = calloc<le_config>();
      try {
        writeNativeString(ptr.ref.playback_device_id, value);
        final written = readNativeString(ptr.ref.playback_device_id);
        expect(written.contains('\u{FFFD}'), isFalse);
        expect(written, 'a' * 254);
      } finally {
        calloc.free(ptr);
      }
    });

    test('pure-ASCII truncation still cuts at capacity - 1 bytes', () {
      final value = 'x' * 400;
      final ptr = calloc<le_config>();
      try {
        writeNativeString(ptr.ref.playback_device_id, value);
        final written = readNativeString(ptr.ref.playback_device_id);
        expect(written.length, kNativeStringCapacity - 1);
        expect(written, 'x' * (kNativeStringCapacity - 1));
      } finally {
        calloc.free(ptr);
      }
    });

    test('a string shorter than capacity round-trips unchanged', () {
      const value = 'short-value';
      final ptr = calloc<le_config>();
      try {
        writeNativeString(ptr.ref.playback_device_id, value);
        final written = readNativeString(ptr.ref.playback_device_id);
        expect(written, value);
      } finally {
        calloc.free(ptr);
      }
    });

    test('a multi-byte character that fits exactly at the boundary is kept '
        'whole', () {
      // 253 ASCII bytes + a 2-byte 'é' = 255 encoded bytes, exactly the
      // available capacity (no truncation needed at all).
      final value = '${'a' * 253}é';
      final ptr = calloc<le_config>();
      try {
        writeNativeString(ptr.ref.playback_device_id, value);
        final written = readNativeString(ptr.ref.playback_device_id);
        expect(written.contains('\u{FFFD}'), isFalse);
        expect(written, value);
      } finally {
        calloc.free(ptr);
      }
    });

    test('a 4-byte surrogate-pair character straddling the capacity boundary '
        'is dropped whole, not split into a replacement character', () {
      // 253 ASCII bytes + a 4-byte '😀' (U+1F600, backed by a UTF-16
      // surrogate pair in the Dart string) = 257 encoded bytes, two more
      // than the 255 bytes available. This exercises the surrogate-pair
      // path of String.runes, distinct from the 2-byte 'é' cases above: an
      // implementation that iterated codeUnits instead of runes would
      // split the surrogate pair itself and could still pass the 2-byte
      // cases while failing here.
      final value = '${'a' * 253}😀';
      final ptr = calloc<le_config>();
      try {
        writeNativeString(ptr.ref.playback_device_id, value);
        final written = readNativeString(ptr.ref.playback_device_id);
        expect(written.contains('\u{FFFD}'), isFalse);
        expect(written, 'a' * 253);
      } finally {
        calloc.free(ptr);
      }
    });

    test('a 4-byte surrogate-pair character that fits exactly at the boundary '
        'is kept whole', () {
      // 251 ASCII bytes + a 4-byte '😀' = 255 encoded bytes, exactly the
      // available capacity (no truncation needed at all).
      final value = '${'a' * 251}😀';
      final ptr = calloc<le_config>();
      try {
        writeNativeString(ptr.ref.playback_device_id, value);
        final written = readNativeString(ptr.ref.playback_device_id);
        expect(written.contains('\u{FFFD}'), isFalse);
        expect(written, value);
      } finally {
        calloc.free(ptr);
      }
    });
  });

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
}
