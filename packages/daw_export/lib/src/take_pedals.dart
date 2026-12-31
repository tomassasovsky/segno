import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:daw_export/src/chain_state.dart';
import 'package:daw_export/src/event_log_reader.dart';
import 'package:daw_export/src/segno_vst3_plugins.dart';
import 'package:daw_export/src/take_timeline.dart';
import 'package:daw_export/src/take_timeline_reader.dart';
import 'package:meta/meta.dart';

/// The pedals that one track of a take was heard through.
@immutable
sealed class TakeSourcePedals {
  const new();
}

/// The pedals of an input that was recorded as it was heard, live.
final class TakeInputPedals extends TakeSourcePedals {
  /// Creates a [TakeInputPedals].
  const new({required this.input, required this.pedals});

  /// The input, zero based.
  final int input;

  /// Its pedals, in order.
  final List<RecordedPedal> pedals;
}

/// The pedals of one looper track in a take.
final class TakeTrackPedals extends TakeSourcePedals {
  /// Creates a [TakeTrackPedals].
  const new({
    required this.channel,
    required this.lanes,
    required this.own,
    required this.ownLogged,
    this.isTogether = false,
  });

  /// The track, zero based.
  final int channel;

  /// Its lanes, each with the pedals that its sound alone runs through.
  final List<TakeLanePedals> lanes;

  /// The pedals that all of it runs through, after those of its lanes.
  final List<RecordedPedal> own;

  /// Whether what the player did to [own] is in the take. A take from before
  /// SEG-362 has them as they were when it began, and no stem goes through
  /// them.
  final bool ownLogged;

  /// Whether all of its lanes are at one place: it has a [TakeTrack.pan].
  final bool isTogether;
}

/// The pedals of one lane of a looper track in a take.
@immutable
class TakeLanePedals {
  /// Creates a [TakeLanePedals].
  const new({required this.lane, required this.input, required this.pedals});

  /// The lane, zero based.
  final int lane;

  /// The input that it was recorded from, or null when the take does not say.
  final int? input;

  /// Its pedals, in order.
  final List<RecordedPedal> pedals;
}

/// A pedal in a take, and what was done to it.
@immutable
class RecordedPedal {
  /// Creates a [RecordedPedal].
  const new({
    required this.entry,
    this.switches = const [],
    this.settings = const [],
  });

  /// The pedal as the take begins, an entry of `performance.json`'s own shape:
  /// it is on when it is heard, whatever the switch of its chain or its rack
  /// says.
  final Map<String, dynamic> entry;

  /// When it was switched, in order: the frame, and whether it is heard from
  /// then on.
  final List<({int frame, bool on})> switches;

  /// When its settings moved, in order, each from 0 to 1.
  final List<({int frame, int param, double value})> settings;
}

/// Reads which pedals the tracks and the inputs of a take had.
///
/// A chain can have other pedals later in the take. The ones that are read are
/// those that sounded longest, and what was done to them.
abstract final class TakePedalsReader {
  /// The version of `events.log` that brought what was done to the pedals of a
  /// whole track.
  static const int _firstOwnVersion = 30;

  /// The version that brought all that was done to those of an input, and when
  /// it was heard.
  static const int _firstInputVersion = 31;

  /// `LE_PLOG_INPUT_HEARD`, and the flag in it that says that it opens.
  static const int _inputHeard = 338;
  static const int _open = 4;

  /// The first instrument (`LE_MAX_DEVICE_INPUTS`): its clean recording is one
  /// sum of both sides, so it cannot be heard again as it was.
  static const int _firstInstrument = 32;

  /// `LE_PERF_RAW_STREAM_BASE`: the stream of input 0's clean recording.
  static const int _firstCleanStream = 100;

  /// The tracks of the take in [captureDir] that held a loop, and the inputs
  /// that can be heard again through other pedals. None when it does not read
  /// or its log is from a newer Segno.
  static List<TakeSourcePedals> read(String captureDir) {
    final timeline = TakeTimelineReader.read(captureDir);
    if (timeline == null || timeline.noLoops == NoLoopsReason.logTooNew) {
      return const [];
    }
    final manifest = _Snapshots(
      jsonDecode(File('$captureDir/performance.json').readAsStringSync())
          as Map<String, dynamic>,
    );
    final version = timeline.logVersion;
    final entries = version == null
        ? const <RawLogEntry>[]
        : [
            for (final e in EventLogReader.sortedByFrame(
              EventLogReader.read(captureDir)!.entries,
            ))
              if (e.frame < timeline.frames) e,
          ];
    return [
      for (final track in timeline.tracks)
        TakeTrackPedals(
          channel: track.channel,
          lanes: [
            for (final TakeLane(:lane) in track.lanes)
              TakeLanePedals(
                lane: lane,
                input: manifest.inputOf(track.channel, lane),
                pedals: _pedalsOf(
                  LaneCodes(track.channel, lane),
                  entries,
                  timeline.frames,
                  track.sounding,
                  atArm: manifest.atArm(track.channel, lane),
                  atEnd: manifest.atEnd(track.channel, lane),
                ),
              ),
          ],
          own: _pedalsOf(
            LaneCodes(track.channel, -1),
            entries,
            timeline.frames,
            track.sounding,
            atArm: manifest.atArm(track.channel, null),
            atEnd: manifest.atEnd(track.channel, null),
          ),
          ownLogged: version != null && version >= _firstOwnVersion,
          isTogether: track.pan != null,
        ),
      if (version != null && version >= _firstInputVersion && manifest.isWhole)
        for (final TakeInput(:input) in timeline.inputs)
          if (input < _firstInstrument &&
              manifest.hasStream(_firstCleanStream + input))
            if (_heard(input, entries, timeline.frames) case final heard
                when heard.isNotEmpty)
              TakeInputPedals(
                input: input,
                pedals: _pedalsOf(
                  LaneCodes(input, -2),
                  entries,
                  timeline.frames,
                  heard,
                  atArm: manifest.ofInput(input),
                ),
              ),
    ];
  }

  /// When [input] was heard.
  static List<FrameRange> _heard(
    int input,
    List<RawLogEntry> entries,
    int frames,
  ) {
    final heard = <FrameRange>[];
    int? from;
    for (final RawLogEntry(:frame, :code, :payload) in entries) {
      if (code != _inputHeard || payload.getUint8(0) != input) continue;
      final isOpen = payload.getUint8(1) & _open != 0;
      if (isOpen == (from != null)) continue;
      if (from != null) heard.add((from: from, to: frame));
      from = isOpen ? frame : null;
    }
    if (from != null) heard.add((from: from, to: frames));
    return heard;
  }

  static List<RecordedPedal> _pedalsOf(
    LaneCodes codes,
    List<RawLogEntry> entries,
    int frames,
    List<FrameRange> sounding, {
    required Map<String, dynamic>? atArm,
    Map<String, dynamic>? atEnd,
  }) {
    final replay = _Replay(
      ChainState.atArm(
        atArm?['effects'],
        chainEnabled: atArm?['chainEnabled'] != false,
      ),
      _entriesOf(atArm),
      sounding,
    );
    var i = 0;
    // What is logged at one frame all applies before that frame plays.
    bool applyAt(int frame) {
      var moved = false;
      for (; i < entries.length && entries[i].frame == frame; i++) {
        if (codes.apply(entries[i], replay.chain) != null) moved = true;
      }
      return moved;
    }

    applyAt(0);
    replay.observe(0);
    while (i < entries.length) {
      final frame = entries[i].frame;
      if (applyAt(frame)) replay.observe(frame);
    }
    replay.end(frames, _entriesOf(atEnd));
    return replay.pedals(rackPrefix: '${codes.lane}');
  }

  static List<Map<String, dynamic>> _entriesOf(Map<String, dynamic>? chain) =>
      switch (chain?['effects']) {
        final List<dynamic> effects => [
          for (final e in effects)
            if (e is Map<String, dynamic>) e,
        ],
        _ => const [],
      };
}

/// The chains that `performance.json` has.
class _Snapshots {
  new(this._manifest);

  final Map<String, dynamic> _manifest;

  /// The chain of [lane] of [channel] as the take began, or the track's own
  /// for no lane.
  Map<String, dynamic>? atArm(int channel, int? lane) {
    final arm = _manifest['armSnapshot'];
    if (lane == null) return _find(arm, 'trackChains', channel);
    final track = _find(arm, 'tracks', channel);
    return _listOf(track, 'lanes').where((l) => l['lane'] == lane).firstOrNull;
  }

  /// The same as the take ended.
  Map<String, dynamic>? atEnd(int channel, int? lane) => _listOf(
    _manifest['disarmSnapshot'],
    'chains',
  ).where((c) => c['channel'] == channel && c['lane'] == lane).firstOrNull;

  /// The chain of [input] as the take began.
  Map<String, dynamic>? ofInput(int input) => _listOf(
    _manifest['armSnapshot'],
    'monitors',
  ).where((m) => m['input'] == input).firstOrNull;

  /// Whether all that was done is in the log.
  bool get isWhole => _manifest['log_overruns'] == null;

  /// Whether the take has a recording of [stream].
  bool hasStream(int stream) =>
      _listOf(_manifest, 'parts').any((part) => part['stream'] == stream);

  int? inputOf(int channel, int lane) =>
      (atEnd(channel, lane)?['input'] as num?)?.toInt();

  static Map<String, dynamic>? _find(Object? from, String key, int channel) =>
      _listOf(from, key).where((c) => c['channel'] == channel).firstOrNull;

  static Iterable<Map<String, dynamic>> _listOf(Object? from, String key) =>
      from is Map<String, dynamic> && from[key] is List
      ? (from[key] as List<dynamic>).whereType<Map<String, dynamic>>()
      : const [];
}

/// Which rack bits an entry has (`le_fx_rack_edge`).
const int _rackFirst = 1;
const int _rackLast = 2;

/// A pedal in its place in a chain: how it takes and hands on the sound there,
/// whether it came with the recording, and its rack bits.
typedef _Placed = ({
  _History history,
  EffectChannels channels,
  bool pre,
  int rack,
});

/// What a chain did, pedal by pedal.
class _Replay {
  /// Starts with [chain] as the take began, of the entries [atArm].
  new(this.chain, List<Map<String, dynamic>> atArm, this._sounding) {
    for (var s = 0; s < chain.count; s++) {
      if (chain.types[s] == 0) continue;
      _histories.add(
        _slots[s] = _historyOf(s)..atArm = atArm.elementAtOrNull(s),
      );
    }
  }

  /// The chain where the replay is.
  final ChainState chain;
  final List<FrameRange> _sounding;

  /// Every pedal the chain had.
  final List<_History> _histories = [];

  /// The one that each slot holds now.
  final List<_History?> _slots = List.filled(kChainSlots, null);

  /// The sets of pedals the chain had.
  final List<_Set> _sets = [];
  _Set? _standing;
  int _since = 0;

  _History _historyOf(int slot) =>
      _History(chain.types[slot], _paramsOf(slot), on: chain.runs(slot));

  List<double> _paramsOf(int slot) => chain.params[slot].sublist(
    0,
    segnoPlugins[chain.types[slot]]?.parameters.length ?? 0,
  );

  /// Notes what stands from [frame] on.
  void observe(int frame) {
    _stoodUntil(frame);
    _fillSlots();
    final now = [
      for (var s = 0; s < chain.count; s++)
        if (_slots[s] case final history?)
          (
            history: history..note(frame, _paramsOf(s), on: chain.runs(s)),
            channels: chain.channels[s],
            pre: s < chain.pre,
            rack: chain.racks[s],
          ),
    ];
    var set = _sets.where((set) => set.holds(now)).firstOrNull;
    if (set == null) _sets.add(set = _Set(now));
    _standing = set;
  }

  /// Finds which pedal each slot holds.
  ///
  /// The log says that a slot holds another entry, and not where that one was
  /// before. One with the type and the settings of a pedal that no slot holds
  /// now is that pedal, in a new place or back again.
  void _fillSlots() {
    final arrived = <int>[];
    for (var s = 0; s < kChainSlots; s++) {
      final type = s < chain.count ? chain.types[s] : 0;
      if (_slots[s]?.type == type && !chain.renewed.contains(s)) continue;
      _slots[s] = null;
      if (type != 0) arrived.add(s);
    }
    chain.renewed.clear();
    for (final s in arrived) {
      final params = _paramsOf(s);
      var history = _histories
          .where((h) => !_slots.contains(h) && h.isAt(chain.types[s], params))
          .firstOrNull;
      if (history == null) _histories.add(history = _historyOf(s));
      _slots[s] = history;
    }
  }

  /// Notes that what stands does so until [frame], where the take ends with
  /// the entries [atEnd].
  void end(int frame, List<Map<String, dynamic>> atEnd) {
    _stoodUntil(frame);
    final isSame =
        atEnd.length == chain.count &&
        atEnd.indexed.every((e) => e.$2['type'] == chain.types[e.$1]);
    if (!isSame) return;
    for (final (s, entry) in atEnd.indexed) {
      _slots[s]?.atEnd = entry;
    }
  }

  void _stoodUntil(int frame) {
    final from = _since;
    _since = frame;
    final set = _standing;
    if (set == null) return;
    set.total += frame - from;
    for (final range in _sounding) {
      final start = range.from > from ? range.from : from;
      final end = range.to < frame ? range.to : frame;
      if (end > start) set.sounded += end - start;
    }
  }

  /// The pedals that sounded longest. The id of a rack that only the log has
  /// begins with [rackPrefix].
  List<RecordedPedal> pedals({required String rackPrefix}) {
    final longest = _sets.reduce(
      (a, b) =>
          b.sounded > a.sounded || (b.sounded == a.sounded && b.total > a.total)
          ? b
          : a,
    );
    // The snapshot that these pedals stand in has the racks they are in.
    final isAtEnd = identical(longest, _standing);
    final entries = [
      for (final (:history, channels: _, pre: _, rack: _) in longest.pedals)
        if (isAtEnd)
          history.atEnd ?? history.atArm
        else
          history.atArm ?? history.atEnd,
    ];
    final racks = _racksOf(longest.pedals, entries, rackPrefix);
    return [
      for (final (i, pedal) in longest.pedals.indexed)
        pedal.history.pedal(pedal, entries[i], racks[i]),
    ];
  }

  /// The rack of each of [pedals]: what its one of [entries] says, and without
  /// one that of the others between the same two edges.
  static List<Object?> _racksOf(
    List<_Placed> pedals,
    List<Map<String, dynamic>?> entries,
    String prefix,
  ) {
    final racks = [for (final entry in entries) entry?['rack']];
    int? first;
    for (final (i, pedal) in pedals.indexed) {
      if (pedal.rack & _rackFirst != 0) first = i;
      if (first == null || pedal.rack & _rackLast == 0) continue;
      final run = racks.getRange(first, i + 1);
      final rack =
          run.nonNulls.firstOrNull ?? {'id': '$prefix:$first', 'name': ''};
      for (var s = first; s <= i; s++) {
        if (entries[s] == null) racks[s] = rack;
      }
      first = null;
    }
    return racks;
  }
}

/// The pedals that a chain had for a while.
class _Set {
  new(this.pedals);

  /// In the places they had when they first stood together.
  final List<_Placed> pedals;

  /// How many frames it stood, and in how many of them the track was heard.
  int total = 0;
  int sounded = 0;

  bool holds(List<_Placed> others) =>
      pedals.length == others.length &&
      pedals.indexed.every(
        (p) => identical(p.$2.history, others[p.$1].history),
      );
}

/// What was done to one pedal.
class _History {
  new(this.type, this._params, {required bool on})
    : _on = on,
      _isOn = on,
      _now = Float32List.fromList(_params);

  final int type;

  /// Its entry in the snapshot of each end of the take that has it.
  Map<String, dynamic>? atArm;
  Map<String, dynamic>? atEnd;

  bool _on;
  final List<double> _params;

  bool _isOn;
  final Float32List _now;
  final List<({int frame, bool on})> _switches = [];
  final List<({int frame, int param, double value})> _settings = [];

  /// The type and the place in its settings of each list that has grown: the
  /// lists of the Slicer and of the Room Verb, as `choices` in
  /// the entry of an engine effect says too.
  static const Map<int, int> _grownLists = {26: 0, 31: 2};

  /// Whether it is of [type] and its settings stand at [params].
  bool isAt(int type, List<double> params) {
    if (type != this.type) return false;
    final others = Float32List.fromList(params);
    return _now.indexed.every((p) => p.$2 == others[p.$1]);
  }

  /// The log holds 32-bit values and the snapshots 64-bit ones: the same
  /// setting read from both is no move. What is logged at the first frame is
  /// how the take begins.
  void note(int frame, List<double> params, {required bool on}) {
    if (on != _isOn) {
      _isOn = on;
      if (frame == 0) {
        _on = on;
      } else {
        _switches.add((frame: frame, on: on));
      }
    }
    final next = Float32List.fromList(params);
    for (var p = 0; p < next.length; p++) {
      if (next[p] == _now[p]) continue;
      _now[p] = next[p];
      if (frame == 0) {
        _params[p] = params[p];
      } else {
        _settings.add((frame: frame, param: p, value: params[p]));
      }
    }
  }

  /// This pedal in its [place], as [entry] of a snapshot names it, in [rack].
  RecordedPedal pedal(
    _Placed place,
    Map<String, dynamic>? entry,
    Object? rack,
  ) {
    final channels = place.channels;
    final list = _grownLists[type];
    return RecordedPedal(
      entry: {
        ...?entry,
        if (entry == null) ...{
          if (place.pre) 'placement': 'pre',
          // Without it the setting is read as one of the shorter list.
          if (list != null)
            'choices': segnoPlugins[type]!.parameters[list].steps + 1,
        },
        if (!channels.matches(EffectChannels.fromJson(entry?['channels'])))
          'channels': channels.toJson(),
        'type': type,
        'enabled': _on,
        if (_params.isNotEmpty) 'params': _params,
        if (rack is Map<String, dynamic>) 'rack': {...rack}..remove('bypassed'),
      },
      switches: _switches,
      settings: _settings,
    );
  }
}
