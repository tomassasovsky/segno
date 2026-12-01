import 'dart:ffi';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
// midi_client keeps its copy of the MIDI types private; this test is what
// ties that copy to the header.
import 'package:midi_client/src/midi_types.dart' as client;
import 'package:segno_engine/src/generated/segno_engine_bindings.dart'
    as engine;

Type _typeOf<T>() => T;

/// midi_client binds the engine's MIDI symbols with hand-written types. These
/// check them against the bindings ffigen generates from the header, so a
/// header change that regenerates one copy fails here instead of reading the
/// wrong bytes at runtime.
void main() {
  group("midi_client's copy of the MIDI bindings", () {
    test('le_midi_info has the size the header gives it', () {
      expect(sizeOf<client.le_midi_info>(), sizeOf<engine.le_midi_info>());
    });

    test('le_midi_info has each field where the header has it', () {
      final info = calloc<engine.le_midi_info>();
      addTearDown(() => calloc.free(info));
      // A different value in every field, so a field at the wrong offset
      // reads another field's bytes.
      final written = info.ref;
      for (var i = 0; i < 256; i++) {
        written.id[i] = 1 + i % 60;
        written.name[i] = 64 + i % 60;
      }
      written.is_default = 0x12345678;

      final read = info.cast<client.le_midi_info>().ref;
      expect(
        [for (var i = 0; i < 256; i++) read.id[i]],
        [for (var i = 0; i < 256; i++) written.id[i]],
      );
      expect(
        [for (var i = 0; i < 256; i++) read.name[i]],
        [for (var i = 0; i < 256; i++) written.name[i]],
      );
      expect(read.is_default, 0x12345678);
    });

    test('the event callback has the header signature', () {
      expect(
        _typeOf<client.le_midi_event_cbFunction>(),
        _typeOf<engine.le_midi_event_cbFunction>(),
      );
    });
  });
}
