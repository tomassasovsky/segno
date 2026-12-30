import 'dart:io';
import 'dart:typed_data';

import 'package:daw_export/src/daw_project.dart';

/// Reads `events.log`
/// (`docs/formats/performance-event-log-format.md`) directly — a
/// fixed-width binary format, parsed here with no dependency on
/// `segno_engine` (own-input-model rule, same as `DawManifestReader`'s
/// `performance.json` reading). Every field offset below mirrors that
/// document's entry layout exactly.
abstract final class EventLogReader {
  static const int _headerBytes = 12;
  static const int _entryBytes = 28;

  // Values from perf_log_ring.h / segno_engine_api.h's audited command
  // table — never imported (this package has no segno_engine dependency),
  // reproduced verbatim as this reader's own constants.
  static const int _codeSetVolume = 7;
  static const int _codeSetMute = 8;
  static const int _codeSetLaneVolume = 28;
  static const int _codeSetLaneMute = 29;
  static const int _codeSetTrackSolo = 63;
  static const int _codePerfArmed = 315;
  static const int _codeFxTempo = 332;
  static const int _codeLiveTrack = 337;

  /// Reads `<captureDir>/events.log` and returns every entry in file order
  /// (already frame-monotonic *within* each of the two producer streams,
  /// per the format doc — not globally sorted; callers that need one merged
  /// timeline, like [readChannelAutomation], sort themselves), or `null` if
  /// the file is missing, too short for even a header, or the header's
  /// magic doesn't match (a graceful no-op, same convention as
  /// `DawManifestReader.read`'s missing/corrupt manifest handling).
  static List<RawLogEntry>? readAll(String captureDir) =>
      read(captureDir)?.entries;

  /// [readAll], with the header's version: for a caller that has to tell a
  /// fact the log does not hold from one its writer never knew.
  static EventLog? read(String captureDir) {
    final file = File('$captureDir/events.log');
    if (!file.existsSync()) return null;
    final bytes = file.readAsBytesSync();
    if (bytes.length < _headerBytes) return null;

    final header = ByteData.sublistView(bytes, 0, _headerBytes);
    final magic = String.fromCharCodes(bytes.sublist(0, 4));
    if (magic != 'PLEV') return null;
    final sampleRate = header.getInt32(8, Endian.little);
    if (sampleRate <= 0) return null;

    final entries = <RawLogEntry>[];
    var offset = _headerBytes;
    while (offset + _entryBytes <= bytes.length) {
      final entry = ByteData.sublistView(bytes, offset, offset + _entryBytes);
      entries.add(
        RawLogEntry(
          frame: entry.getUint64(0, Endian.little),
          code: entry.getInt32(8, Endian.little),
          payload: ByteData.sublistView(bytes, offset + 12, offset + 28),
        ),
      );
      offset += _entryBytes;
    }
    return (version: header.getUint32(4, Endian.little), entries: entries);
  }

  /// [entries] in frame order, entries at one frame kept in file order: the
  /// one merged timeline of the two producer streams, as the offline render
  /// sorts it (`le_pr_load_log`).
  static List<RawLogEntry> sortedByFrame(List<RawLogEntry> entries) {
    final indexed = [for (var i = 0; i < entries.length; i++) (i, entries[i])]
      ..sort((a, b) {
        final byFrame = a.$2.frame.compareTo(b.$2.frame);
        return byFrame != 0 ? byFrame : a.$1.compareTo(b.$1);
      });
    return [for (final (_, e) in indexed) e];
  }

  /// Where the take starts in the engine's time: the engine frame of its
  /// first frame (`LE_PLOG_PERF_ARMED`'s FX clock) and the beat the effects
  /// were on there (the arm's `LE_PLOG_FX_TEMPO` anchor at frame 0). 0 for
  /// either when [entries] does not carry it (a capture logged before
  /// version 13 or 14), as the offline render reads them.
  static ({int clock, double beat}) readArmTime(List<RawLogEntry> entries) {
    int? clock;
    double? beat;
    for (final e in entries) {
      if (e.code == _codePerfArmed && clock == null) {
        clock = e.payload.getUint32(12, Endian.little);
      } else if (e.code == _codeFxTempo && e.frame == 0) {
        beat = e.payload.getFloat64(0, Endian.little);
      }
    }
    return (clock: clock ?? 0, beat: beat ?? 0);
  }

  /// When the player heard [input] through a looper track's effects
  /// (`LE_PLOG_LIVE_TRACK`, SEG-125): the track's channel and the frames, in
  /// order, the last one ending with the capture at [captureFrames]. Empty
  /// for a log from before version 28, which had no such sound.
  static List<({int channel, int from, int to})> readHeardThrough(
    List<RawLogEntry> entries,
    int input,
    int captureFrames,
  ) {
    final spans = <({int channel, int from, int to})>[];
    int? channel;
    var from = 0;
    void change(int? to, int frame) {
      if (to == channel) return;
      final was = channel;
      if (was != null && frame > from) {
        spans.add((channel: was, from: from, to: frame));
      }
      channel = to;
      from = frame;
    }

    for (final e in sortedByFrame(entries)) {
      if (e.code != _codeLiveTrack || e.frame >= captureFrames) continue;
      final word = e.payload.getUint32(input < 32 ? 8 : 12, Endian.little);
      final through = word & (1 << (input % 32)) != 0;
      change(through ? e.payload.getInt32(0, Endian.little) : null, e.frame);
    }
    change(null, captureFrames);
    return spans;
  }

  /// Extracts lane [lane] of channel [channel]'s volume and audibility from
  /// [entries], as breakpoints in beats at [tempoBpm], with their values at
  /// arm.
  ///
  /// Volume follows what the offline renderer applies to the lane
  /// (`perf_render.c`): the track gain (`LE_CMD_SET_VOLUME`) times the
  /// lane's level (`LE_CMD_SET_LANE_VOLUME` for [lane]), each starting from
  /// [initialTrackGain] and [initialLaneVolume]. A change to either emits
  /// their product.
  ///
  /// Audibility is Live's track activator (1 == audible): `!muted && (no
  /// track soloed || this track soloed)`, from the lane's mute
  /// (`LE_CMD_SET_LANE_MUTE` for [lane], and for lane 0 the track mute
  /// `LE_CMD_SET_MUTE`, which mutes lane 0) and every track's solo
  /// (`LE_CMD_SET_TRACK_SOLO`), since a solo elsewhere silences this track.
  /// [initiallyMuted] and [initiallySoloed] seed it from the arm snapshot. A
  /// breakpoint is emitted only when audibility changes.
  ///
  /// Entries are sorted by frame first: `events.log`'s two producer
  /// streams are not merged in frame order.
  static ({
    double initialVolume,
    List<AutomationBreakpoint> volume,
    double initialAudible,
    List<AutomationBreakpoint> mute,
  })
  readChannelAutomation(
    List<RawLogEntry> entries,
    int channel,
    int sampleRate,
    double tempoBpm, {
    int lane = 0,
    double initialTrackGain = 1,
    double initialLaneVolume = 1,
    bool initiallyMuted = false,
    Set<int> initiallySoloed = const {},
  }) {
    final sorted = sortedByFrame(entries);
    final volume = <AutomationBreakpoint>[];
    final mute = <AutomationBreakpoint>[];

    double beatOf(int frame) => (frame / sampleRate) * (tempoBpm / 60.0);

    var trackGain = initialTrackGain;
    var laneVolume = initialLaneVolume;
    var muted = initiallyMuted;
    final soloed = {...initiallySoloed};
    bool audible() => !muted && (soloed.isEmpty || soloed.contains(channel));
    final initiallyAudible = audible();
    var lastAudible = initiallyAudible;

    for (final e in sorted) {
      switch (e.code) {
        case _codeSetVolume:
          if (e.payload.getInt32(0, Endian.little) != channel) continue;
          trackGain = e.payload.getFloat32(4, Endian.little);
          volume.add(
            AutomationBreakpoint(
              beat: beatOf(e.frame),
              value: trackGain * laneVolume,
            ),
          );
          continue;
        case _codeSetLaneVolume:
          if (e.payload.getInt32(0, Endian.little) != channel ||
              e.payload.getInt32(4, Endian.little) != lane) {
            continue;
          }
          laneVolume = e.payload.getFloat32(8, Endian.little);
          volume.add(
            AutomationBreakpoint(
              beat: beatOf(e.frame),
              value: trackGain * laneVolume,
            ),
          );
          continue;
        case _codeSetMute:
          if (lane == 0 && e.payload.getInt32(0, Endian.little) == channel) {
            muted = e.payload.getFloat32(4, Endian.little) != 0.0;
          }
        case _codeSetLaneMute:
          if (e.payload.getInt32(0, Endian.little) == channel &&
              e.payload.getInt32(4, Endian.little) == lane) {
            muted = e.payload.getFloat32(8, Endian.little) != 0.0;
          }
        case _codeSetTrackSolo:
          final soloChannel = e.payload.getInt32(0, Endian.little);
          if (e.payload.getFloat32(4, Endian.little) != 0.0) {
            soloed.add(soloChannel);
          } else {
            soloed.remove(soloChannel);
          }
        default:
          continue;
      }
      final nowAudible = audible();
      if (nowAudible == lastAudible) continue;
      lastAudible = nowAudible;
      mute.add(
        AutomationBreakpoint(
          beat: beatOf(e.frame),
          value: nowAudible ? 1.0 : 0.0,
        ),
      );
    }

    return (
      initialVolume: initialTrackGain * initialLaneVolume,
      volume: volume,
      initialAudible: initiallyAudible ? 1.0 : 0.0,
      mute: mute,
    );
  }
}

/// An `events.log` as read: the version its header carries, and its entries in
/// file order.
typedef EventLog = ({int version, List<RawLogEntry> entries});

/// One raw `events.log` entry: the frame it was logged at, its
/// `le_command_code`/`le_perf_log_code` value, and its 16-byte union
/// payload (interpretation keyed on [code], see
/// `docs/formats/performance-event-log-format.md`).
class RawLogEntry {
  /// Creates a [RawLogEntry].
  const new({required this.frame, required this.code, required this.payload});

  /// Frames elapsed since arm.
  final int frame;

  /// One of `le_command_code`'s audited values, or an `le_perf_log_code`.
  final int code;

  /// The raw 16-byte union payload.
  final ByteData payload;
}
