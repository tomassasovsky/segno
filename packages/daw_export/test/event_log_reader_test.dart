import 'dart:io';
import 'dart:typed_data';

import 'package:daw_export/daw_export.dart';
import 'package:test/test.dart';

/// Writes a minimal `events.log` fixture: the 12-byte header (`PLEV`,
/// version, sample rate) followed by [entries], each a `(frame, code,
/// payload)` triple where `payload` is exactly 16 bytes — mirroring
/// `perf_drain.c`'s own on-disk layout (`docs/formats/performance-event-log-
/// format.md`).
void _writeLog(
  String path,
  int sampleRate,
  List<(int frame, int code, List<int> payload)> entries,
) {
  final out = BytesBuilder()..add('PLEV'.codeUnits);
  final version = ByteData(4)..setUint32(0, 1, Endian.little);
  out.add(version.buffer.asUint8List());
  final sr = ByteData(4)..setInt32(0, sampleRate, Endian.little);
  out.add(sr.buffer.asUint8List());

  for (final (frame, code, payload) in entries) {
    final header = ByteData(12)
      ..setUint64(0, frame, Endian.little)
      ..setInt32(8, code, Endian.little);
    out.add(header.buffer.asUint8List());
    final padded = List<int>.filled(16, 0);
    for (var i = 0; i < payload.length && i < 16; i++) {
      padded[i] = payload[i];
    }
    out.add(padded);
  }

  File(path).writeAsBytesSync(out.toBytes());
}

/// Packs a generic `{arg_i, arg_f}` payload (`LE_CMD_SET_VOLUME`/`_MUTE`).
List<int> _generic(int argI, double argF) {
  final b = ByteData(16)
    ..setInt32(0, argI, Endian.little)
    ..setFloat32(4, argF, Endian.little);
  return b.buffer.asUint8List();
}

/// Packs a `live_log` payload (`LE_PLOG_LIVE_TRACK`): the track and the
/// inputs heard through it.
List<int> _live(int track, Set<int> inputs) {
  var low = 0;
  var high = 0;
  for (final input in inputs) {
    if (input < 32) low |= 1 << input;
    if (input >= 32) high |= 1 << (input - 32);
  }
  final b = ByteData(16)
    ..setInt32(0, track, Endian.little)
    ..setUint32(8, low, Endian.little)
    ..setUint32(12, high, Endian.little);
  return b.buffer.asUint8List();
}

/// Packs a `lanef` payload (`LE_CMD_SET_LANE_VOLUME`/`_MUTE`):
/// `{channel, lane, value}`.
List<int> _lanef(int channel, int lane, double value) {
  final b = ByteData(16)
    ..setInt32(0, channel, Endian.little)
    ..setInt32(4, lane, Endian.little)
    ..setFloat32(8, value, Endian.little);
  return b.buffer.asUint8List();
}

void main() {
  group('EventLogReader', () {
    late Directory dir;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('daw_export_log_test_');
    });

    tearDown(() {
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    test('returns null when events.log is missing', () {
      expect(EventLogReader.readAll(dir.path), isNull);
    });

    test('returns null when the magic header does not match', () {
      File('${dir.path}/events.log').writeAsBytesSync([1, 2, 3, 4, 5, 6, 7]);
      expect(EventLogReader.readAll(dir.path), isNull);
    });

    test('reads every entry back with its frame, code, and payload', () {
      const codeSetVolume = 7;
      _writeLog('${dir.path}/events.log', 48000, [
        (0, codeSetVolume, _generic(0, 0.8)),
      ]);
      final entries = EventLogReader.readAll(dir.path);
      expect(entries, hasLength(1));
      expect(entries!.single.frame, 0);
      expect(entries.single.code, codeSetVolume);
      expect(entries.single.payload.getInt32(0, Endian.little), 0);
      expect(
        entries.single.payload.getFloat32(4, Endian.little),
        closeTo(0.8, 1e-6),
      );
    });

    test("volume is the track gain times lane 0's level, from both the "
        'generic (track-level) and lane commands, ignoring other lanes', () {
      const codeSetVolume = 7;
      const codeSetLaneVolume = 28;
      _writeLog('${dir.path}/events.log', 48000, [
        (0, codeSetVolume, _generic(0, 0.5)),
        (100, codeSetLaneVolume, _lanef(0, 0, 0.7)),
        (200, codeSetLaneVolume, _lanef(0, 1, 0.9)), // lane 1: ignored
        (300, codeSetVolume, _generic(1, 0.3)), // channel 1: ignored
      ]);
      final entries = EventLogReader.readAll(dir.path)!;
      final result = EventLogReader.readChannelAutomation(
        entries,
        0,
        48000,
        120,
      );
      // The renderer applies track gain times lane 0's level.
      expect(result.volume, hasLength(2));
      expect(result.volume[0].value, closeTo(0.5, 1e-6));
      expect(result.volume[1].value, closeTo(0.5 * 0.7, 1e-6));
      expect(result.initialVolume, 1);
    });

    test('extracts mute events inverted to Ableton activator semantics '
        '(muted -> 0, unmuted -> 1)', () {
      const codeSetMute = 8;
      const codeSetLaneMute = 29;
      _writeLog('${dir.path}/events.log', 48000, [
        (0, codeSetMute, _generic(0, 1)), // muted
        (100, codeSetLaneMute, _lanef(0, 0, 0)), // unmuted
      ]);
      final entries = EventLogReader.readAll(dir.path)!;
      final result = EventLogReader.readChannelAutomation(
        entries,
        0,
        48000,
        120,
      );
      expect(result.mute, hasLength(2));
      expect(result.mute[0].value, 0.0); // muted -> activator off
      expect(result.mute[1].value, 1.0); // unmuted -> activator on
    });

    test("another lane's volume and mute are its own (#1824): the track "
        "gain times its level, its lane mute, and never the track's mute, "
        "which is lane 0's", () {
      const codeSetVolume = 7;
      const codeSetMute = 8;
      const codeSetLaneVolume = 28;
      const codeSetLaneMute = 29;
      _writeLog('${dir.path}/events.log', 48000, [
        (0, codeSetVolume, _generic(0, 0.5)),
        (100, codeSetLaneVolume, _lanef(0, 0, 0.7)), // lane 0: ignored
        (200, codeSetLaneVolume, _lanef(0, 1, 0.9)),
        (300, codeSetMute, _generic(0, 1)), // the track's: lane 0's
        (400, codeSetLaneMute, _lanef(0, 0, 1)), // lane 0: ignored
        (500, codeSetLaneMute, _lanef(0, 1, 1)),
      ]);
      final result = EventLogReader.readChannelAutomation(
        EventLogReader.readAll(dir.path)!,
        0,
        48000,
        120,
        lane: 1,
        initialLaneVolume: 0.4,
      );
      expect(result.initialVolume, closeTo(0.4, 1e-6));
      expect(
        [for (final b in result.volume) b.value],
        [closeTo(0.5 * 0.4, 1e-6), closeTo(0.5 * 0.9, 1e-6)],
      );
      expect(
        [for (final b in result.mute) (b.beat, b.value)],
        [(500 / 48000 * 2, 0.0)],
      );
    });

    group('solo', () {
      const codeSetMute = 8;
      const codeSetLaneMute = 29;
      const codeSetTrackSolo = 63;

      test('a solo on another track drops this activator to 0 at that beat '
          'and restores it to 1 when the solo clears', () {
        _writeLog('${dir.path}/events.log', 48000, [
          (48000, codeSetTrackSolo, _generic(1, 1)), // track 1 soloed
          (96000, codeSetTrackSolo, _generic(1, 0)), // solo cleared
        ]);
        final entries = EventLogReader.readAll(dir.path)!;
        final result = EventLogReader.readChannelAutomation(
          entries,
          0,
          48000,
          120,
        );
        expect(result.mute, hasLength(2));
        expect(result.mute[0].beat, closeTo(2.0, 1e-9));
        expect(result.mute[0].value, 0.0);
        expect(result.mute[1].beat, closeTo(4.0, 1e-9));
        expect(result.mute[1].value, 1.0);
      });

      test('a muted track stays 0 through a solo on another track', () {
        _writeLog('${dir.path}/events.log', 48000, [
          (0, codeSetMute, _generic(0, 1)), // track 0 muted
          (100, codeSetTrackSolo, _generic(1, 1)),
          (200, codeSetTrackSolo, _generic(1, 0)),
        ]);
        final entries = EventLogReader.readAll(dir.path)!;
        final result = EventLogReader.readChannelAutomation(
          entries,
          0,
          48000,
          120,
        );
        expect(result.mute, hasLength(1));
        expect(result.mute.single.value, 0.0);
      });

      test('a track muted at arm stays 0 through a solo clear', () {
        _writeLog('${dir.path}/events.log', 48000, [
          (100, codeSetTrackSolo, _generic(1, 1)),
          (200, codeSetTrackSolo, _generic(1, 0)),
          (300, codeSetLaneMute, _lanef(0, 0, 0)), // unmuted -> audible
        ]);
        final entries = EventLogReader.readAll(dir.path)!;
        final result = EventLogReader.readChannelAutomation(
          entries,
          0,
          48000,
          120,
          initiallyMuted: true,
        );
        // Silent from arm: the activator starts off.
        expect(result.initialAudible, 0);
        expect(result.mute.single.value, 1.0);
      });

      test('the soloed track itself stays 1', () {
        _writeLog('${dir.path}/events.log', 48000, [
          (100, codeSetTrackSolo, _generic(1, 1)),
          (200, codeSetTrackSolo, _generic(1, 0)),
        ]);
        final entries = EventLogReader.readAll(dir.path)!;
        final result = EventLogReader.readChannelAutomation(
          entries,
          1,
          48000,
          120,
        );
        expect(result.mute, isEmpty);
      });

      test('a solo seeded from the arm snapshot silences this track until '
          'the last solo clears', () {
        _writeLog('${dir.path}/events.log', 48000, [
          (100, codeSetTrackSolo, _generic(2, 1)), // second solo
          (200, codeSetTrackSolo, _generic(1, 0)), // first cleared
          (300, codeSetTrackSolo, _generic(2, 0)), // last cleared
        ]);
        final entries = EventLogReader.readAll(dir.path)!;
        final result = EventLogReader.readChannelAutomation(
          entries,
          0,
          48000,
          120,
          initiallySoloed: {1},
        );
        // Silenced from arm: off at the start, on when the last solo clears.
        expect(result.initialAudible, 0);
        expect(result.mute.single.beat, closeTo(300 / 48000 * 2, 1e-9));
        expect(result.mute.single.value, 1.0);
      });

      test('does not emit duplicate breakpoints for redundant gestures', () {
        _writeLog('${dir.path}/events.log', 48000, [
          (0, codeSetMute, _generic(0, 1)), // muted
          (100, codeSetMute, _generic(0, 1)), // muted again: no change
          (200, codeSetTrackSolo, _generic(1, 1)), // still inaudible
          (300, codeSetLaneMute, _lanef(0, 0, 0)), // unmuted under solo
          (400, codeSetTrackSolo, _generic(1, 0)), // audible now
          (500, codeSetTrackSolo, _generic(1, 0)), // clear again: no change
        ]);
        final entries = EventLogReader.readAll(dir.path)!;
        final result = EventLogReader.readChannelAutomation(
          entries,
          0,
          48000,
          120,
        );
        expect(result.mute.map((b) => b.value).toList(), [0.0, 1.0]);
        expect(result.mute[1].beat, closeTo(400 / 48000 * 2, 1e-9));
      });
    });

    test('starts from the arm-time gains and multiplies each change into '
        'them', () {
      const codeSetVolume = 7;
      const codeSetLaneVolume = 28;
      _writeLog('${dir.path}/events.log', 48000, [
        (100, codeSetLaneVolume, _lanef(0, 0, 0.5)),
        (200, codeSetVolume, _generic(0, 1.5)),
      ]);
      final result = EventLogReader.readChannelAutomation(
        EventLogReader.readAll(dir.path)!,
        0,
        48000,
        120,
        initialTrackGain: 0.8,
        initialLaneVolume: 0.25,
      );
      expect(result.initialVolume, closeTo(0.2, 1e-9));
      expect(result.volume.map((b) => b.value), [
        closeTo(0.8 * 0.5, 1e-6),
        closeTo(1.5 * 0.5, 1e-6),
      ]);
      expect(result.initialAudible, 1);
      expect(result.mute, isEmpty);
    });

    test('converts frame to beat correctly at a given tempo', () {
      const codeSetVolume = 7;
      const sampleRate = 48000;
      // 1 second in -> at 120 BPM, 1 second == 2 beats.
      _writeLog('${dir.path}/events.log', sampleRate, [
        (sampleRate, codeSetVolume, _generic(0, 0.6)),
      ]);
      final entries = EventLogReader.readAll(dir.path)!;
      final result = EventLogReader.readChannelAutomation(
        entries,
        0,
        sampleRate,
        120,
      );
      expect(result.volume.single.beat, closeTo(2.0, 1e-9));
    });

    test('sorts entries by frame before conversion', () {
      const codeSetVolume = 7;
      _writeLog('${dir.path}/events.log', 48000, [
        (200, codeSetVolume, _generic(0, 0.9)),
        (0, codeSetVolume, _generic(0, 0.1)),
        (100, codeSetVolume, _generic(0, 0.5)),
      ]);
      final entries = EventLogReader.readAll(dir.path)!;
      final result = EventLogReader.readChannelAutomation(
        entries,
        0,
        48000,
        120,
      );
      final values = result.volume.map((b) => b.value).toList();
      expect(values[0], closeTo(0.1, 1e-6));
      expect(values[1], closeTo(0.5, 1e-6));
      expect(values[2], closeTo(0.9, 1e-6));
    });

    test('readHeardThrough gives each input the tracks it was heard through, '
        'to the end of the capture', () {
      _writeLog('${dir.path}/events.log', 48000, [
        (0, 337, _live(1, {0, 31, 33})),
        (100, 337, _live(2, {0})),
        (200, 337, _live(2, {0, 31})),
        (300, 337, _live(-1, {})),
        (400, 337, _live(1, {31})),
        // Not in the capture: it ends at 500.
        (500, 337, _live(3, {0})),
      ]);
      final entries = EventLogReader.readAll(dir.path)!;
      expect(EventLogReader.readHeardThrough(entries, 0, 500), [
        (channel: 1, from: 0, to: 100),
        (channel: 2, from: 100, to: 300),
      ]);
      expect(EventLogReader.readHeardThrough(entries, 31, 500), [
        (channel: 1, from: 0, to: 100),
        (channel: 2, from: 200, to: 300),
        (channel: 1, from: 400, to: 500),
      ]);
      expect(EventLogReader.readHeardThrough(entries, 33, 500), [
        (channel: 1, from: 0, to: 100),
      ]);
      expect(EventLogReader.readHeardThrough(entries, 1, 500), isEmpty);
    });

    test('readHeardThrough is empty for a log from before it', () {
      _writeLog('${dir.path}/events.log', 48000, [(0, 7, _generic(0, 1))]);
      final entries = EventLogReader.readAll(dir.path)!;
      expect(EventLogReader.readHeardThrough(entries, 0, 500), isEmpty);
    });
  });
}
