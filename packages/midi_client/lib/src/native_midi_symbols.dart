// The names are the C functions of the MIDI capture seam.
// ignore_for_file: non_constant_identifier_names, public_member_api_docs

@ffi.DefaultAsset('package:segno_engine/segno_engine')
library;

import 'dart:ffi' as ffi;

import 'package:midi_client/src/midi_types.dart';

@ffi.Native<ffi.Int32 Function(ffi.Pointer<le_midi>)>()
external int le_midi_close(ffi.Pointer<le_midi> m);

@ffi.Native<ffi.Pointer<le_midi> Function()>()
external ffi.Pointer<le_midi> le_midi_create();

@ffi.Native<ffi.Void Function(ffi.Pointer<le_midi>)>()
external void le_midi_destroy(ffi.Pointer<le_midi> m);

@ffi.Native<
  ffi.Int32 Function(
    ffi.Pointer<le_midi_info>,
    ffi.Int32,
    ffi.Pointer<ffi.Int32>,
  )
>()
external int le_midi_enumerate(
  ffi.Pointer<le_midi_info> out,
  int max,
  ffi.Pointer<ffi.Int32> count,
);

@ffi.Native<
  ffi.Int32 Function(
    ffi.Pointer<le_midi>,
    ffi.Pointer<ffi.Char>,
    le_midi_event_cb,
  )
>()
external int le_midi_open(
  ffi.Pointer<le_midi> m,
  ffi.Pointer<ffi.Char> id,
  le_midi_event_cb cb,
);

@ffi.Native<ffi.Int32 Function(ffi.Pointer<le_midi_out>)>()
external int le_midi_out_close(ffi.Pointer<le_midi_out> m);

@ffi.Native<ffi.Pointer<le_midi_out> Function()>()
external ffi.Pointer<le_midi_out> le_midi_out_create();

@ffi.Native<ffi.Void Function(ffi.Pointer<le_midi_out>)>()
external void le_midi_out_destroy(ffi.Pointer<le_midi_out> m);

@ffi.Native<
  ffi.Int32 Function(
    ffi.Pointer<le_midi_info>,
    ffi.Int32,
    ffi.Pointer<ffi.Int32>,
  )
>()
external int le_midi_out_enumerate(
  ffi.Pointer<le_midi_info> out,
  int max,
  ffi.Pointer<ffi.Int32> count,
);

@ffi.Native<
  ffi.Int32 Function(ffi.Pointer<le_midi_out>, ffi.Pointer<ffi.Char>)
>()
external int le_midi_out_open(
  ffi.Pointer<le_midi_out> m,
  ffi.Pointer<ffi.Char> id,
);

@ffi.Native<
  ffi.Int32 Function(
    ffi.Pointer<le_midi_out>,
    ffi.Pointer<ffi.Uint8>,
    ffi.Int32,
  )
>()
external int le_midi_out_send(
  ffi.Pointer<le_midi_out> m,
  ffi.Pointer<ffi.Uint8> data,
  int len,
);
