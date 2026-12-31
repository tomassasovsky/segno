import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:daw_export/src/event_log_reader.dart';
import 'package:daw_export/src/manifest_json.dart';
import 'package:daw_export/src/take_timeline.dart';

/// Reads a finished take's `performance.json` and `events.log` as a
/// [TakeTimeline].
///
/// The loops come from the effects' beat (`LE_PLOG_FX_TEMPO`): it goes back to
/// 0 at every top of the shared loop, and the engine logs it each time it
/// leaves its line.
abstract final class TakeTimelineReader {
  /// The version of `events.log` whose codes this reader knows. A newer one may
  /// mean something else by them.
  static const int newestLogVersion = 31;

  /// `LE_PLOG_INPUT_HEARD`, and the flag in it that says that it is open.
  static const int _inputHeard = 338;
  static const int _inputOpen = 4;

  /// `LE_PERF_RAW_STREAM_BASE`: the stream of input 0's clean recording.
  static const int _firstCleanStream = 100;

  /// The first instrument (`LE_MAX_DEVICE_INPUTS`): its clean recording is one
  /// sum of both sides, so it cannot be heard again as it was.
  static const int _firstInstrument = 32;

  /// The version that brought `LE_PLOG_FX_TEMPO`.
  static const int _firstTempoVersion = 14;

  /// The take in [captureDir], or `null` when its manifest is missing,
  /// unreadable or without audio.
  static TakeTimeline? read(String captureDir) {
    final file = File('$captureDir/performance.json');
    if (!file.existsSync()) return null;
    final Object? manifest;
    try {
      manifest = jsonDecode(file.readAsStringSync());
    } on FormatException {
      return null;
    }
    if (manifest is! Map<String, dynamic>) return null;
    final sampleRate = (manifest['sample_rate'] as num?)?.toInt() ?? 0;
    final frames = (manifest['capture_frames'] as num?)?.toInt() ?? 0;
    if (sampleRate <= 0 || frames <= 0) return null;

    final log = EventLogReader.read(captureDir);
    final readable = log != null && log.version <= newestLogVersion;
    final entries = [
      if (readable)
        for (final e in EventLogReader.sortedByFrame(log.entries))
          if (e.frame < frames) e,
    ];
    final tracks = _TrackReplay(manifest, entries, log?.version ?? 0, frames);
    final loops = readable && log.version >= _firstTempoVersion
        ? _loops(manifest, entries, sampleRate, frames)
        : const <TakeLoop>[];
    return TakeTimeline(
      sampleRate: sampleRate,
      frames: frames,
      logVersion: log?.version,
      loops: loops,
      noLoops: loops.isNotEmpty
          ? null
          : switch (log?.version) {
              null => NoLoopsReason.noLog,
              < _firstTempoVersion => NoLoopsReason.logTooOld,
              > newestLogVersion => NoLoopsReason.logTooNew,
              _ when tracks.anyPlayed && !_armedOnLoop(entries) =>
                NoLoopsReason.ownLengths,
              _ => NoLoopsReason.noLoop,
            },
      tracks: tracks.tracks,
      inputs: [
        for (final input in capturedInputsOf(manifest))
          if (_heard(input, entries, frames) case final sounding)
            TakeInput(
              input: input,
              name: inputNameOf(manifest, input),
              sounding: sounding,
              hasPedals:
                  sounding.isNotEmpty &&
                  input < _firstInstrument &&
                  manifest['log_overruns'] == null &&
                  _hasStream(manifest, _firstCleanStream + input),
            ),
      ],
    );
  }

  /// When [input] was heard. A log from before version 31 does not say.
  static List<FrameRange> _heard(
    int input,
    List<RawLogEntry> entries,
    int frames,
  ) {
    final heard = <FrameRange>[];
    int? from;
    for (final RawLogEntry(:frame, :code, :payload) in entries) {
      if (code != _inputHeard || payload.getUint8(0) != input) continue;
      final isOpen = payload.getUint8(1) & _inputOpen != 0;
      if (isOpen == (from != null)) continue;
      if (from != null) heard.add((from: from, to: frame));
      from = isOpen ? frame : null;
    }
    if (from != null) heard.add((from: from, to: frames));
    return heard;
  }

  static bool _hasStream(Map<String, dynamic> manifest, int stream) =>
      switch (manifest['parts']) {
        final List<dynamic> parts => parts.any(
          (part) => part is Map<String, dynamic> && part['stream'] == stream,
        ),
        _ => false,
      };

  static bool _armedOnLoop(List<RawLogEntry> entries) =>
      entries.any((e) => e.code == _perfArmed && _i32(e, 4) > 0);

  static List<TakeLoop> _loops(
    Map<String, dynamic> manifest,
    List<RawLogEntry> entries,
    int sampleRate,
    int frames,
  ) {
    final armTempo = _tempoOf(manifest['armSnapshot']);
    final disarmTempo = _tempoOf(manifest['disarmSnapshot']);
    // With no tempo set the beat runs at 120, so 120 is a tempo only when a
    // snapshot says one was set.
    bool isSet(double bpm) =>
        armTempo > 0 ||
        (bpm - _unsetTempo).abs() > _tempoSlack ||
        (disarmTempo - _unsetTempo).abs() <= _tempoSlack;

    final loops = <TakeLoop>[];
    // The shared clock's length, 0 while no loop is known.
    var clock = 0;
    TakeLoop? open;
    // Where the open loop ends if nothing changes.
    var end = 0;
    var heldAt = -1;
    var takeEndedAt = -1;
    var lockedAt = -1;
    var lockedPosition = 0;

    void close(int at) {
      final loop = open;
      open = null;
      if (loop == null || at <= loop.start) return;
      loops.add(
        TakeLoop(
          start: loop.start,
          length: at - loop.start,
          fullLength: loop.fullLength,
          num: loop.num,
          den: loop.den,
          bpm: loop.bpm,
          bars: loop.bars,
        ),
      );
    }

    void clockAt(int frame, {required int length, required int position}) {
      clock = length;
      end = frame + length - position;
    }

    for (final e in entries) {
      if (open != null && e.frame > end) close(end);
      switch (e.code) {
        case _perfArmed:
          clock = _i32(e, 4);
        case _loopLocked:
          lockedAt = e.frame;
          lockedPosition = _i32(e, 4);
          clockAt(e.frame, length: _i32(e, 0), position: lockedPosition);
        case _retime:
          clockAt(e.frame, length: _i32(e, 4), position: _i32(e, 8));
        case _clockSlip:
          clockAt(e.frame, length: _i32(e, 8), position: _i32(e, 4));
        case _recordEnd:
          takeEndedAt = e.frame;
        case _transportHeld:
          heldAt = e.frame;
          close(e.frame);
        case _fxTempo:
          final perFrame = e.payload.getFloat32(8, Endian.little);
          final beat = e.payload.getFloat64(0, Endian.little);
          if (clock <= 0 || perFrame <= 0 || beat < 0) continue;
          final position = (beat / perFrame).round();
          final start = e.frame - position;
          // A first take that closed late on its own beat plays on from past
          // the top: its loop began that much before the lock.
          final closedLate =
              lockedAt == takeEndedAt &&
              e.frame - lockedAt <= _topSlack &&
              (start - (lockedAt - lockedPosition)).abs() <= _topSlack;
          if (position > _topSlack && !closedLate) continue;
          // The beat runs on from a stop at the top, and a change just after
          // a top logs it again: neither is another loop.
          final last = open?.start;
          if (start < 0 ||
              start <= heldAt ||
              (last != null && start - last < sampleRate ~/ 100)) {
            continue;
          }
          close(start);
          final num = e.payload.getUint8(12);
          final den = e.payload.getUint8(13);
          final bpm = perFrame * sampleRate * 60 * den / 4;
          final bars = perFrame * clock * den / 4 / num;
          open = TakeLoop(
            start: start,
            length: 0,
            fullLength: clock,
            num: num,
            den: den,
            bpm: isSet(bpm) ? bpm : null,
            bars: isSet(bpm) && (bars - bars.round()).abs() < _barSlack
                ? bars.round()
                : null,
          );
          end = start + clock;
      }
    }
    close(end < frames ? end : frames);
    return loops;
  }

  /// The tempo of an arm or disarm snapshot, 0 for none.
  static double _tempoOf(Object? snapshot) => snapshot is Map<String, dynamic>
      ? (snapshot['tempoBpm'] as num?)?.toDouble() ?? 0
      : 0;

  static const double _unsetTempo = 120;

  /// The log's float rate gives a tempo back within this.
  static const double _tempoSlack = 0.0001;

  static const double _barSlack = 0.001;

  /// The beat of a loop that starts from a stop, or that a take defines, is
  /// logged on the loop's second frame.
  static const int _topSlack = 2;
}

/// Replays when each track ran, and when it could be heard.
class _TrackReplay {
  new(
    Map<String, dynamic> manifest,
    List<RawLogEntry> entries,
    int version,
    int frames,
  ) {
    // From here the log names the edges of what a track plays. Before it, only
    // the presses.
    final logsEdges = version >= 18;
    for (final (index, snapshot) in [
      manifest['armSnapshot'],
      manifest['disarmSnapshot'],
    ].indexed) {
      for (final t in tracksOf(snapshot)) {
        final channel = (t['channel'] as num?)?.toInt();
        if (channel == null) continue;
        final track = _tracks.putIfAbsent(channel, _Track.new);
        final state = t['state'];
        if (state != 'empty') track.held = true;
        final arm = index == 0;
        if (arm) {
          track.filled = state != 'empty' && state != 'recording';
          // A stopped one logs that edge at frame 0.
          track.running = track.filled && (logsEdges || state != 'stopped');
          if (t['solo'] as bool? ?? false) _soloed.add(channel);
        }
        for (final lane in t['lanes'] as List<dynamic>? ?? const []) {
          if (lane is! Map<String, dynamic>) continue;
          final l = (lane['lane'] as num?)?.toInt();
          if (l == null || !track.listed.add(l)) continue;
          track.pans[l] = (lane['pan'] as num?)?.toDouble() ?? 0;
          if (arm && (lane['muted'] as bool? ?? false)) track.muted.add(l);
        }
      }
    }
    if (version > 0 && entries.isNotEmpty) {
      _mark(0);
      for (final e in entries) {
        _apply(e, logsEdges: logsEdges);
        _mark(e.frame);
      }
      for (final t in _tracks.values) {
        t.playing.end(frames);
        t.sounding.end(frames);
      }
    }
    final channels = _tracks.keys.toList()..sort();
    tracks = [
      for (final channel in channels)
        if (_tracks[channel]! case final t
            when t.held || t.playing.ranges.isNotEmpty)
          TakeTrack(
            channel: channel,
            name: trackNameOf(manifest, channel),
            lanes: [
              for (final lane in t.lanes.toList()..sort())
                TakeLane(lane: lane, pan: t.pans[lane] ?? 0),
            ],
            playing: t.playing.ranges,
            sounding: t.sounding.ranges,
          ),
    ];
  }

  final Map<int, _Track> _tracks = {};
  final Set<int> _soloed = {};

  late final List<TakeTrack> tracks;

  bool get anyPlayed => tracks.any((t) => t.playing.isNotEmpty);

  void _apply(RawLogEntry e, {required bool logsEdges}) {
    final channel = _i32(e, 0);
    switch (e.code) {
      case _setTrackSolo:
        if (_f32(e, 4) != 0) {
          _soloed.add(channel);
        } else {
          _soloed.remove(channel);
        }
      case _setMute:
        _tracks[channel]?.mute(0, on: _f32(e, 4) != 0);
      case _setLaneMute:
        _tracks[channel]?.mute(_i32(e, 4), on: _f32(e, 8) != 0);
      case _setLaneCount:
        _tracks[channel]?.count = _i32(e, 8);
      case _setLanePan:
        // A track's pan is logged for every lane it could have.
        final track = _tracks[channel];
        final lane = _i32(e, 4);
        if (track != null && !track.placed.contains(lane)) {
          track.pans[lane] = _f32(e, 8);
          // One added while the track plays gets its own after the count.
          if (track.playing.begun && lane < track.count) track.placed.add(lane);
        }
      case _recordStart:
        // A take starts unmuted, and only a lane still muted logs that.
        _tracks[channel]
          ?..muted.clear()
          ..ending = null;
      case _recordEnd:
        // The Clear that ended the take came first, and without edges the
        // Stop too.
        final track = _tracks[channel];
        final ending = track?.ending;
        track
          ?..filled = ending != _clear
          ..running = ending == null
          ..discardedAt = ending == _clear ? e.frame : null;
      case _clear:
        // It unmutes every lane, which is not logged.
        _tracks[channel]
          ?..filled = false
          ..running = false
          ..muted.clear()
          ..ending = _clear;
      case _undoToEmpty:
        _tracks[channel]
          ?..filled = false
          ..running = false;
      case _sourceApplied || _sourceTransport:
        // Any other state is no edge: the log lost what the track plays.
        switch (_i32(e, 8)) {
          case _statePlaying:
            _tracks[channel]
              ?..filled = true
              ..running = true;
          case _stateStopped:
            // A take that a Clear ended logs this edge too.
            final track = _tracks[channel];
            if (track?.discardedAt == e.frame) return;
            track
              ?..filled = true
              ..running = false;
        }
      case _stop when !logsEdges:
        _tracks[channel]
          ?..running = false
          ..ending = _stop;
      case _play when !logsEdges:
        final track = _tracks[channel];
        if (track != null && track.filled) track.running = true;
    }
  }

  void _mark(int frame) {
    _tracks.forEach((channel, t) {
      if (t.filled && t.count > t.mostLanes) t.mostLanes = t.count;
      if (t.running && !t.playing.begun) t.placed.addAll(t.mixed);
      t.playing.mark(frame, on: t.running);
      t.sounding.mark(
        frame,
        on:
            t.running &&
            (_soloed.isEmpty || _soloed.contains(channel)) &&
            !t.mixed.every(t.muted.contains),
      );
    });
  }
}

class _Track {
  /// Whether a snapshot found a loop in it.
  bool held = false;

  /// Whether it holds a loop now.
  bool filled = false;
  bool running = false;

  /// The Stop or Clear logged since its last take began, if any.
  int? ending;

  /// The frame of the end of the last take, when a Clear ended it.
  int? discardedAt;

  /// The lanes a snapshot lists: some it may not have had all the time.
  final Set<int> listed = {};

  /// The lanes it mixes now, 0 in a log from before their count was in it.
  int count = 0;

  /// The most lanes it mixed while it held a loop.
  int mostLanes = 0;
  final Map<int, double> pans = {};

  /// The lanes that keep the pan they have: a later one is a move in the mix.
  final Set<int> placed = {};
  final Set<int> muted = {};
  final _Ranges playing = _Ranges();
  final _Ranges sounding = _Ranges();

  Iterable<int> get mixed => count > 0 ? Iterable.generate(count) : listed;

  Iterable<int> get lanes =>
      mostLanes > 0 ? Iterable.generate(mostLanes) : mixed;

  void mute(int lane, {required bool on}) =>
      on ? muted.add(lane) : muted.remove(lane);
}

/// Collects the ranges something is on.
class _Ranges {
  final List<FrameRange> ranges = [];
  int? _from;

  /// Whether it was ever on.
  bool get begun => _from != null || ranges.isNotEmpty;

  void mark(int frame, {required bool on}) {
    if (on) {
      // Off and on again at one frame is one range.
      if (_from == null && ranges.isNotEmpty && ranges.last.to == frame) {
        _from = ranges.removeLast().from;
      }
      _from ??= frame;
    } else {
      end(frame);
    }
  }

  void end(int frame) {
    final from = _from;
    _from = null;
    if (from != null && frame > from) ranges.add((from: from, to: frame));
  }
}

int _i32(RawLogEntry e, int at) => e.payload.getInt32(at, Endian.little);

double _f32(RawLogEntry e, int at) => e.payload.getFloat32(at, Endian.little);

// Codes of perf_log_ring.h and segno_engine_api.h's command table, reproduced
// as EventLogReader's are.
const int _stop = 3;
const int _play = 4;
const int _clear = 5;
const int _setMute = 8;
const int _setLaneMute = 29;
const int _undoToEmpty = 39;
const int _setLanePan = 62;
const int _setTrackSolo = 63;
const int _setLaneCount = 74;
const int _recordStart = 300;
const int _recordEnd = 301;
const int _loopLocked = 302;
const int _perfArmed = 315;
const int _transportHeld = 316;
const int _sourceApplied = 322;
const int _sourceTransport = 323;
const int _retime = 330;
const int _fxTempo = 332;
const int _clockSlip = 349;

/// `le_track_state` values, as 322 and 323 carry them.
const int _statePlaying = 3;
const int _stateStopped = 4;
