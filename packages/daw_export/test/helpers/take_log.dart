import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:daw_export/daw_export.dart';

/// `events.log` entries of the transport and the mix, as the engine logs them
/// (`docs/formats/performance-event-log-format.md`).
abstract final class TakeLog {
  /// `LE_PLOG_PERF_ARMED`.
  static RawLogEntry armed({int position = 0, int length = 0}) =>
      _ints(0, 315, [position, length]);

  /// `LE_PLOG_FX_TEMPO` at loop position [position]: a rate of [bpm] over a
  /// [num]/[den] signature at 48 kHz.
  static RawLogEntry tempo(
    int frame, {
    int position = 0,
    double bpm = 120,
    int num = 4,
    int den = 4,
  }) {
    final perFrame = bpm / 60 / 48000 * 4 / den;
    return RawLogEntry(
      frame: frame,
      code: 332,
      payload: ByteData(16)
        ..setFloat64(0, position * perFrame, Endian.little)
        ..setFloat32(8, perFrame, Endian.little)
        ..setUint8(12, num)
        ..setUint8(13, den),
    );
  }

  /// `LE_PLOG_LOOP_LENGTH_LOCKED`.
  static RawLogEntry locked(int frame, int length, {int position = 0}) =>
      _ints(frame, 302, [length, position]);

  /// `LE_PLOG_RECORD_START`.
  static RawLogEntry recordStart(int frame, int channel) =>
      _ints(frame, 300, [channel]);

  /// `LE_PLOG_RECORD_END`.
  static RawLogEntry recordEnd(int frame, int channel) =>
      _ints(frame, 301, [channel, 1]);

  /// `LE_PLOG_TRANSPORT_HELD`.
  static RawLogEntry held(int frame, int position) =>
      _ints(frame, 316, [position]);

  /// `LE_PLOG_RETIME`.
  static RawLogEntry retime(
    int frame, {
    required double bpm,
    required int length,
    required int position,
  }) => RawLogEntry(
    frame: frame,
    code: 330,
    payload: ByteData(16)
      ..setFloat32(0, bpm, Endian.little)
      ..setInt32(4, length, Endian.little)
      ..setInt32(8, position, Endian.little)
      ..setInt32(12, 1, Endian.little),
  );

  /// `LE_PLOG_CLOCK_SLIP`.
  static RawLogEntry slip(
    int frame, {
    required int position,
    required int length,
  }) => _ints(frame, 349, [0, position, length]);

  /// `LE_PLOG_SOURCE_TRANSPORT`: [channel] starts or stops playing.
  static RawLogEntry edge(int frame, int channel, {required bool playing}) =>
      _ints(frame, 323, [channel, 0, if (playing) 3 else 4]);

  /// `LE_PLOG_SOURCE_APPLIED`: an image became what [channel] plays, as
  /// after the Undo of a Clear.
  static RawLogEntry applied(int frame, int channel, {required bool playing}) =>
      _ints(frame, 322, [channel, 1, if (playing) 3 else 4]);

  /// `LE_CMD_STOP`.
  static RawLogEntry stop(int frame, int channel) => _ints(frame, 3, [channel]);

  /// `LE_CMD_PLAY`.
  static RawLogEntry play(int frame, int channel) => _ints(frame, 4, [channel]);

  /// `LE_CMD_CLEAR`.
  static RawLogEntry clear(int frame, int channel) =>
      _ints(frame, 5, [channel]);

  /// `LE_CMD_UNDO_TO_EMPTY`: Undo took the first take of [channel] back.
  static RawLogEntry undoToEmpty(int frame, int channel) =>
      _ints(frame, 39, [channel]);

  /// `LE_CMD_SET_LANE_MUTE`.
  static RawLogEntry laneMute(
    int frame,
    int channel,
    int lane, {
    required bool on,
  }) => _lane(frame, 29, channel, lane, on ? 1 : 0);

  /// `LE_CMD_SET_LANE_COUNT`.
  static RawLogEntry laneCount(int frame, int channel, int count) =>
      _ints(frame, 74, [channel, 0, count]);

  /// `LE_CMD_SET_LANE_PAN`.
  static RawLogEntry lanePan(int frame, int channel, int lane, double pan) =>
      _lane(frame, 62, channel, lane, pan);

  /// `LE_CMD_SET_MUTE`, which mutes lane 0.
  static RawLogEntry mute(int frame, int channel, {required bool on}) =>
      _switch(frame, 8, channel, on: on);

  /// `LE_CMD_SET_TRACK_SOLO`.
  static RawLogEntry solo(int frame, int channel, {required bool on}) =>
      _switch(frame, 63, channel, on: on);

  static RawLogEntry _switch(
    int frame,
    int code,
    int channel, {
    required bool on,
  }) => RawLogEntry(
    frame: frame,
    code: code,
    payload: ByteData(16)
      ..setInt32(0, channel, Endian.little)
      ..setFloat32(4, on ? 1 : 0, Endian.little),
  );

  /// Writes [entries] as `<dir>/events.log`, at 48 kHz.
  static void write(String dir, List<RawLogEntry> entries, {int version = 31}) {
    final header = ByteData(8)
      ..setUint32(0, version, Endian.little)
      ..setInt32(4, 48000, Endian.little);
    final out = BytesBuilder()
      ..add('PLEV'.codeUnits)
      ..add(header.buffer.asUint8List());
    for (final e in entries) {
      final head = ByteData(12)
        ..setUint64(0, e.frame, Endian.little)
        ..setInt32(8, e.code, Endian.little);
      out
        ..add(head.buffer.asUint8List())
        ..add(Uint8List.sublistView(e.payload));
    }
    File('$dir/events.log').writeAsBytesSync(out.toBytes());
  }

  /// Writes `<dir>/performance.json` for a take of [frames] frames at 48 kHz.
  static void writeManifest(
    String dir, {
    required int frames,
    double armTempo = 120,
    double disarmTempo = 0,
    List<Map<String, Object?>> armTracks = const [],
    List<Map<String, Object?>> disarmTracks = const [],
    List<int> inputs = const [],
    List<Map<String, Object?>> inputNames = const [],
  }) => File('$dir/performance.json').writeAsStringSync(
    jsonEncode({
      'sample_rate': 48000,
      'capture_frames': frames,
      'channel_layout': {'captured_inputs': inputs},
      'armSnapshot': {
        'tempoBpm': armTempo,
        'tracks': armTracks,
        'inputs': inputNames,
      },
      'disarmSnapshot': {'tempoBpm': disarmTempo, 'tracks': disarmTracks},
    }),
  );

  /// A snapshot's track with one lane per entry of [pans].
  static Map<String, Object?> track(
    int channel,
    String state, {
    String? name,
    bool solo = false,
    List<double> pans = const [0],
    Set<int> muted = const {},
  }) => {
    'channel': channel,
    'name': ?name,
    'state': state,
    'solo': solo,
    'lanes': [
      for (final (lane, pan) in pans.indexed)
        {'lane': lane, 'pan': pan, 'muted': muted.contains(lane)},
    ],
  };

  static RawLogEntry _ints(int frame, int code, List<int> values) {
    final payload = ByteData(16);
    for (final (i, value) in values.indexed) {
      payload.setInt32(i * 4, value, Endian.little);
    }
    return RawLogEntry(frame: frame, code: code, payload: payload);
  }

  static RawLogEntry _lane(
    int frame,
    int code,
    int channel,
    int lane,
    double value,
  ) => RawLogEntry(
    frame: frame,
    code: code,
    payload: ByteData(16)
      ..setInt32(0, channel, Endian.little)
      ..setInt32(4, lane, Endian.little)
      ..setFloat32(8, value, Endian.little),
  );
}
