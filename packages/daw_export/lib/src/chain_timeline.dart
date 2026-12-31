import 'dart:typed_data';

import 'package:daw_export/src/chain_state.dart';
import 'package:daw_export/src/daw_project.dart';
import 'package:daw_export/src/event_log_reader.dart';
import 'package:daw_export/src/segno_vst3_plugins.dart';
import 'package:meta/meta.dart';

/// What one chain did during a take, read from `events.log`
/// (`docs/formats/performance-event-log-format.md`): for each slot, every
/// effect it held, each with the frames its engine enable bit and its
/// settings changed at.
///
/// It replays the log as the offline render replays it for a lane's wet
/// stem (`perf_render.c`, `le_pr_wet_render`), from the chain the take
/// started with:
///
/// - an entry's switch (`LE_PLOG_SET_LANE_FX_ENABLED`, or
///   `LE_PLOG_SET_MONITOR_FX_ENABLED` for an input) and the chain's
///   (`..._CHAIN_ENABLED`): the effective bit is both. A rack switch or an
///   A/B press arrives as the switches of its entries, so it needs nothing
///   of its own;
/// - a setting (`LE_PLOG_SET_LANE_FX_PARAM`, `LE_PLOG_SET_MONITOR_FX_PARAM`);
/// - a type (`LE_CMD_SET_LANE_FX`, `LE_CMD_SET_MONITOR_INPUT_FX`): an actual
///   change puts the new type at its defaults and switches the entry on, as
///   the engine's setter does without logging either;
/// - a lane chain published whole (`LE_PLOG_LANE_FX_ENTRY`): what each slot
///   holds, its channel handling and whether it is on. An entry new in its
///   slot starts at its type's defaults; the settings that moved follow as
///   their own entries. An entry that stays keeps its device, whose channel
///   handling no parameter can move: it is the one the device started with;
/// - the chain's length (`..._FX_COUNT`): a slot past it is not run, and a
///   slot entering it is switched on.
///
/// Entries at one frame all apply before that frame plays, so a change is
/// what stands after the last of them.
@immutable
class ChainTimeline {
  const new _(this._slots, this._effective, this._toBeat);

  /// Looper track [channel]'s lane [lane]: its chain at arm is [effects]
  /// (the arm snapshot's `TrackEffect.toJson` entries), on when
  /// [chainEnabled].
  factory lane(
    List<RawLogEntry> entries,
    int channel,
    int lane, {
    required Object? effects,
    required bool chainEnabled,
    required int sampleRate,
    required double tempoBpm,
  }) => ChainTimeline._read(
    entries,
    LaneCodes(channel, lane),
    effects,
    chainEnabled,
    sampleRate,
    tempoBpm,
  );

  /// Input [input]'s monitor chain, as [ChainTimeline.lane] reads a lane's.
  factory monitor(
    List<RawLogEntry> entries,
    int input, {
    required Object? effects,
    required bool chainEnabled,
    required int sampleRate,
    required double tempoBpm,
  }) => ChainTimeline._read(
    entries,
    MonitorCodes(input),
    effects,
    chainEnabled,
    sampleRate,
    tempoBpm,
  );

  /// The chain as it was at arm, with nothing changing: for a take without a
  /// log, and for a Track stage, whose changes a Live set does not have.
  factory atArm({required Object? effects, required bool chainEnabled}) =>
      ChainTimeline._read(const [], null, effects, chainEnabled, 1, 60);

  factory _read(
    List<RawLogEntry> entries,
    OwnerCodes? codes,
    Object? effects,
    bool chainEnabled,
    int sampleRate,
    double tempoBpm,
  ) {
    final chain = ChainState.atArm(effects, chainEnabled: chainEnabled);
    double toBeat(int frame) => frame / sampleRate * tempoBpm / 60;
    final devices = <int, List<_SlotDevice>>{};
    final effective = <int, _Steps>{};
    // The device that stands for the entry each slot holds.
    final current = <int, _SlotDevice?>{};

    // Slot [s]'s devices and effective bit as they stand from [frame] on.
    void observe(int frame, int s) {
      final type = chain.types[s];
      final list = devices.putIfAbsent(s, () => []);
      final arrived = chain.renewed.remove(s);
      if (arrived || current[s]?.type != type) {
        final channels = chain.channels[s];
        var device = list.where((d) => d.holds(type, channels)).firstOrNull;
        if (device == null && segnoPlugins.containsKey(type)) {
          device = _SlotDevice(type, channels, chain.params[s], frame: frame);
          list.add(device);
        }
        current[s] = device;
      }
      final runs = chain.runs(s);
      for (final device in list) {
        final held = identical(device, current[s]);
        device.observe(
          frame,
          on: held && runs,
          params: held ? chain.params[s] : null,
        );
      }
      effective
          .putIfAbsent(s, () => _Steps(runs ? 1 : 0))
          .set(frame, runs ? 1 : 0);
    }

    // The entries at frame 0 apply before it plays: they are the start.
    final sorted = EventLogReader.sortedByFrame(entries);
    var i = 0;
    while (i < sorted.length && sorted[i].frame == 0) {
      codes?.apply(sorted[i++], chain);
    }
    for (var s = 0; s < kChainSlots; s++) {
      observe(0, s);
    }
    while (i < sorted.length) {
      final frame = sorted[i].frame;
      final touched = <int>{};
      for (; i < sorted.length && sorted[i].frame == frame; i++) {
        final slot = codes?.apply(sorted[i], chain);
        if (slot == null) continue;
        if (slot < 0) {
          touched.addAll(List.generate(kChainSlots, (s) => s));
        } else if (slot < kChainSlots) {
          touched.add(slot);
        }
      }
      for (final s in touched) {
        observe(frame, s);
      }
    }
    return ChainTimeline._(
      {
        for (final MapEntry(key: slot, value: list) in devices.entries)
          if (list.isNotEmpty) slot: [for (final d in list) d.timeline(toBeat)],
      },
      effective,
      toBeat,
    );
  }

  final Map<int, List<SlotTimeline>> _slots;
  final Map<int, _Steps> _effective;
  final double Function(int frame) _toBeat;

  /// The slots that held a Segno effect at some point, in order.
  Iterable<int> get slots => _slots.keys.toList()..sort();

  /// The devices slot [slot] needs, one per effect and the channel handling
  /// it came with, the one it held at arm first; empty when it never held a
  /// Segno effect.
  List<SlotTimeline> slot(int slot) => _slots[slot] ?? const [];

  /// Whether any of [slots] runs, the way the engine switches a rack's
  /// crossfade (`fx_rack_head`): on at arm, and its changes, a step at
  /// each, or `null` when it never changes.
  ({bool on, AutomationLane? lane}) anyRuns(Iterable<int> slots) {
    final steps = _Steps.any([
      for (final s in slots) _effective[s] ?? _Steps(0),
    ]);
    return (on: steps.initial != 0, lane: steps.lane(_toBeat));
  }
}

/// One device a chain slot needs: an effect the slot held during the take.
@immutable
class SlotTimeline {
  /// Creates a [SlotTimeline].
  const new({
    required this.type,
    required this.channels,
    required this.params,
    required this.enabled,
    this.switching,
    this.parameters = const {},
  });

  /// The `le_fx_type` it runs.
  final int type;

  /// Its channel handling when it came to the slot.
  final EffectChannels channels;

  /// Its settings when the take starts: the arm snapshot's for the effect
  /// the slot held at arm, the kind's defaults for one that came later.
  final List<double> params;

  /// Whether the engine runs it when the take starts.
  final bool enabled;

  /// Its engine enable bit (1 on, 0 off) during the take, a step at each
  /// change, or `null` when it never changes. Off whenever the slot holds
  /// another effect, is past the chain's length, or is switched off.
  final AutomationLane? switching;

  /// Each setting that changed during the take, by plugin parameter id
  /// (its index), as normalized values: a step at each change.
  final Map<int, AutomationLane> parameters;
}

/// Points of a value that changes in steps: what it starts at and each
/// frame it changes at, the new value.
class _Steps {
  new(this.initial);

  /// The union of [all], 1 while any of them is not 0.
  factory any(List<_Steps> all) {
    // One sweep over every change in frame order, each member's value
    // carried as it goes.
    final values = [for (final s in all) s.initial];
    final changes = [
      for (var m = 0; m < all.length; m++)
        for (final (frame, value) in all[m]._changes) (frame, m, value),
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    final union = _Steps(values.any((v) => v != 0) ? 1 : 0);
    var on = values.where((v) => v != 0).length;
    var i = 0;
    while (i < changes.length) {
      final frame = changes[i].$1;
      for (; i < changes.length && changes[i].$1 == frame; i++) {
        final (_, m, value) = changes[i];
        on += (value != 0 ? 1 : 0) - (values[m] != 0 ? 1 : 0);
        values[m] = value;
      }
      union.set(frame, on > 0 ? 1 : 0);
    }
    return union;
  }

  final double initial;
  final List<(int, double)> _changes = [];

  double get last => _changes.isEmpty ? initial : _changes.last.$2;

  /// The log holds 32-bit values and the arm snapshot 64-bit ones: the same
  /// setting read from both is no change.
  void set(int frame, double value) {
    if (_f32Of(value) != _f32Of(last)) _changes.add((frame, value));
  }

  static final Float32List _cell = Float32List(1);
  static double _f32Of(double value) {
    _cell[0] = value;
    return _cell[0];
  }

  /// The steps as an envelope: two points at each change's beat, the value
  /// before it and the value after, Live's step. `null` for no change.
  AutomationLane? lane(double Function(int) toBeat) {
    if (_changes.isEmpty) return null;
    var before = initial;
    final points = <AutomationBreakpoint>[];
    for (final (frame, value) in _changes) {
      final beat = toBeat(frame);
      points
        ..add(AutomationBreakpoint(beat: beat, value: before))
        ..add(AutomationBreakpoint(beat: beat, value: value));
      before = value;
    }
    return AutomationLane(initialValue: initial, breakpoints: points);
  }
}

/// A slot's device while the timeline is read.
class _SlotDevice {
  new(this.type, this.channels, List<double> params, {required int frame})
    : _arm = frame == 0,
      _start = List.of(params.take(segnoPlugins[type]!.parameters.length));

  final int type;
  final EffectChannels channels;

  /// Whether it stands for an entry of [type] with [channels].
  bool holds(int type, EffectChannels channels) =>
      this.type == type && this.channels.matches(channels);

  /// Whether the slot held it at arm, so it starts as the slot did.
  final bool _arm;
  final List<double> _start;
  _Steps? _on;
  final Map<int, _Steps> _params = {};

  void observe(int frame, {required bool on, required List<double>? params}) {
    // A device that comes later starts off and comes on when it lands.
    (_on ??= _Steps(_arm && on ? 1 : 0)).set(frame, on ? 1 : 0);
    if (params == null) return;
    for (var p = 0; p < _start.length; p++) {
      _params.putIfAbsent(p, () => _Steps(_start[p])).set(frame, params[p]);
    }
  }

  SlotTimeline timeline(double Function(int) toBeat) => SlotTimeline(
    type: type,
    channels: channels,
    params: _start,
    enabled: _on!.initial != 0,
    switching: _on!.lane(toBeat),
    parameters: {
      for (final MapEntry(key: p, value: steps) in _params.entries)
        p: ?steps.lane(toBeat),
    },
  );
}
