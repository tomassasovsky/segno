import 'dart:typed_data';

import 'package:daw_export/src/event_log_reader.dart';
import 'package:daw_export/src/segno_vst3_plugins.dart';
import 'package:meta/meta.dart';

/// The chain slots an engine chain has (`LE_FX_MAX`).
const int kChainSlots = 64;

/// How a chain entry takes and hands on the stereo pair (the engine's
/// `le_fx_chan`): [input] 0 stereo, 1 left, 2 right, 3 mono; [output] 0
/// stereo, 1 mono; [placement] -1 to 1; [level] its gain.
@immutable
class EffectChannels {
  /// Creates an [EffectChannels].
  const new({
    this.input = 0,
    this.output = 0,
    this.placement = 0,
    this.level = 1,
  });

  /// An arm snapshot entry's `channels`, stereo at unity where it says
  /// nothing.
  factory fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return const EffectChannels();
    final placement = json['placement'];
    final level = json['level'];
    return EffectChannels(
      input: _inputs[json['input']] ?? 0,
      output: _outputs[json['output']] ?? 0,
      placement: placement is num ? placement.toDouble() : 0,
      level: level is num ? level.toDouble() : 1,
    );
  }

  static const Map<String, int> _inputs = {
    'stereo': 0,
    'left': 1,
    'right': 2,
    'monoSum': 3,
  };
  static const Map<String, int> _outputs = {'stereo': 0, 'mono': 1};

  /// Which channels it reads.
  final int input;

  /// Which channels it writes.
  final int output;

  /// Its place between left (-1) and right (1).
  final double placement;

  /// Its gain.
  final double level;

  /// The same as [EffectChannels.fromJson] reads it.
  Map<String, Object> toJson() => {
    'input': _inputs.keys.elementAt(input),
    'output': _outputs.keys.elementAt(output),
    'placement': placement,
    'level': level,
  };

  /// Whether [other] is the same handling. The log holds 32-bit values and
  /// the snapshot 64-bit ones, so the gains compare within a float's
  /// precision.
  bool matches(EffectChannels other) =>
      input == other.input &&
      output == other.output &&
      (placement - other.placement).abs() < 1e-6 &&
      (level - other.level).abs() < 1e-6;
}

/// A chain's state as the replay moves it (`le_pr_fx_chain`).
class ChainState {
  new _(this.chainEnabled, this.count);

  /// The chain at arm, as `le_pr_fx_chain_init_from_lane` reads it: each
  /// entry on unless it says otherwise, its settings past what it lists at
  /// the kind's defaults (what the plugin runs them at).
  factory atArm(Object? effects, {required bool chainEnabled}) {
    final list = effects is List ? effects : const <Object?>[];
    final chain = ChainState._(
      chainEnabled,
      list.length > kChainSlots ? kChainSlots : list.length,
    );
    for (var s = 0; s < chain.count; s++) {
      final entry = list[s];
      if (entry is! Map<String, dynamic>) continue;
      final type = entry['type'];
      chain.types[s] = type is num ? type.toInt() : 0;
      chain.enabled[s] = entry['enabled'] != false;
      chain.channels[s] = EffectChannels.fromJson(entry['channels']);
      final params = entry['params'];
      final defaults = _defaults(chain.types[s]);
      for (var p = 0; p < defaults.length; p++) {
        final v = params is List && p < params.length ? params[p] : null;
        chain.params[s][p] = v is num ? v.toDouble() : defaults[p];
      }
    }
    return chain;
  }

  /// Whether the switch of the chain is on.
  bool chainEnabled;

  /// How many slots it runs.
  int count;

  /// How many of them, from the first, came with the recording
  /// (`pre_count`), as the log says it: nothing before the first length in it.
  int pre = 0;

  /// The type each slot holds (`le_fx_type`), 0 for none.
  final List<int> types = List.filled(kChainSlots, 0);

  /// Whether the switch of each slot is on.
  final List<bool> enabled = List.filled(kChainSlots, true);

  /// The channel handling of each slot.
  final List<EffectChannels> channels = List.filled(
    kChainSlots,
    const EffectChannels(),
  );

  /// Where each slot sits in a rack (`le_fx_rack_edge`), as the log says it:
  /// nothing before the first chain in it.
  final List<int> racks = List.filled(kChainSlots, 0);

  /// The slots a new entry came to, until the timeline has seen them.
  final Set<int> renewed = {};

  /// The frame of the last chain published whole. A switch logged behind it on
  /// the same frame was pressed before it (`LE_PLOG_FX_ENTRY_CHAIN_ON`).
  int recipeFrame = -1;

  /// The settings of each slot, [kChainParams] of them.
  final List<List<double>> params = [
    for (var s = 0; s < kChainSlots; s++) List.filled(kChainParams, 0),
  ];

  /// Whether the engine runs slot [s] with its effect on.
  bool runs(int s) => s < count && chainEnabled && enabled[s];

  // Each mutator returns the slot it moved, or -1 for every slot.

  /// Puts [type] in slot [s], at its defaults and on when it is another.
  int setType(int s, int type) {
    if (s < 0 || s >= kChainSlots || types[s] == type) return s;
    types[s] = type;
    _seedDefaults(s);
    enabled[s] = true;
    return s;
  }

  /// An entry that is not [renewed] but is not the type the slot holds here
  /// landed between the arm snapshot and the arm: it starts here.
  int setEntry(
    int s,
    int type, {
    required EffectChannels handling,
    required int rack,
    required bool on,
    required bool renewed,
  }) {
    if (s < 0 || s >= kChainSlots) return s;
    final starts = renewed || types[s] != type;
    types[s] = type;
    if (starts) {
      _seedDefaults(s);
      this.renewed.add(s);
    }
    channels[s] = handling;
    racks[s] = rack;
    enabled[s] = on;
    return s;
  }

  void _seedDefaults(int s) {
    final defaults = _defaults(types[s]);
    for (var p = 0; p < kChainParams; p++) {
      params[s][p] = p < defaults.length ? defaults[p] : 0;
    }
  }

  /// Runs [n] slots, of which the first [pre] came with the recording. One that
  /// comes in is on.
  int setCount(int n, {int pre = 0}) {
    final next = n < 0 ? 0 : (n > kChainSlots ? kChainSlots : n);
    for (var s = count; s < next; s++) {
      enabled[s] = true;
    }
    count = next;
    this.pre = pre;
    return -1;
  }

  /// Moves setting [p] of slot [s].
  int setParam(int s, int p, double value) {
    if (s >= 0 && s < kChainSlots && p >= 0 && p < kChainParams) {
      params[s][p] = value;
    }
    return s;
  }

  /// Switches slot [s].
  int setEnabled(int s, {required bool on}) {
    if (s >= 0 && s < kChainSlots) enabled[s] = on;
    return s;
  }

  /// Switches the chain.
  int setChainEnabled({required bool on}) {
    chainEnabled = on;
    return -1;
  }

  static List<double> _defaults(int type) => [
    for (final p in segnoPlugins[type]?.parameters ?? const <SegnoParameter>[])
      p.defaultValue,
  ];
}

/// `LE_FX_PARAMS`: the settings an entry holds.
const int kChainParams = 32;

/// How one owner's chain changes are logged.
sealed class OwnerCodes {
  /// Creates [OwnerCodes].
  const new();

  /// Applies [e] to [chain] when it is one of this owner's: the slot it
  /// moved, -1 for every slot (the chain's switch or length), or `null` for
  /// an entry of another owner.
  int? apply(RawLogEntry e, ChainState chain);
}

/// A looper lane's (`fx` and `fxcount` arms carry `{channel, lane, ...}`).
final class LaneCodes extends OwnerCodes {
  /// Creates the [LaneCodes] of [lane] of [channel].
  const new(this.channel, this.lane);

  /// The looper track.
  final int channel;

  /// The lane, -1 for the chain of the whole track, or -2 for the chain of
  /// the input that [channel] then is.
  final int lane;

  static const int _type = 20; // LE_CMD_SET_LANE_FX
  static const int _count = 21; // LE_CMD_SET_LANE_FX_COUNT
  static const int _param = 306; // LE_PLOG_SET_LANE_FX_PARAM
  static const int _enabled = 310; // LE_PLOG_SET_LANE_FX_ENABLED
  static const int _chain = 311; // LE_PLOG_SET_LANE_FX_CHAIN_ENABLED
  static const int _entry = 335; // LE_PLOG_LANE_FX_ENTRY

  @override
  int? apply(RawLogEntry e, ChainState chain) {
    final p = e.payload;
    if (e.code == _entry) {
      // {uint8 channel, lane, index, flags, in, out, type, rack;
      //  float placement, level}
      if (p.getUint8(0) != channel || p.getInt8(1) != lane) return null;
      final flags = p.getUint8(3);
      chain
        ..recipeFrame = e.frame
        ..setChainEnabled(on: flags & 8 != 0);
      return chain.setEntry(
        p.getUint8(2),
        p.getUint8(6),
        handling: EffectChannels(
          input: p.getUint8(4),
          output: p.getUint8(5),
          placement: _f32(p, 8),
          level: _f32(p, 12),
        ),
        rack: p.getUint8(7),
        on: flags & 1 != 0,
        renewed: flags & 2 != 0,
      );
    }
    if (!const {_type, _count, _param, _enabled, _chain}.contains(e.code) ||
        _i32(p, 0) != channel ||
        _i32(p, 4) != lane) {
      return null;
    }
    switch (e.code) {
      case _type:
        return chain.setType(_i32(p, 8), _i32(p, 12));
      case _count:
        return chain.setCount(_i32(p, 8), pre: _i32(p, 12));
      case _param:
        final packed = _i32(p, 8);
        return chain.setParam(packed >> 8, packed & 0xff, _f32(p, 12));
      case _enabled:
        if (e.frame == chain.recipeFrame) return null;
        return chain.setEnabled(_i32(p, 8), on: _i32(p, 12) != 0);
      default:
        if (e.frame == chain.recipeFrame) return null;
        return chain.setChainEnabled(on: _f32(p, 8) != 0);
    }
  }
}

/// An input's monitor: a lane's codes with the lane -2 from log version 31,
/// and codes of its own before (`fx` arms carry `{input, lane, ...}`, the
/// chain switch `{input, value}`).
final class MonitorCodes extends OwnerCodes {
  /// Creates the [MonitorCodes] of [input].
  const new(this.input);

  /// The input.
  final int input;

  static const int _type = 31; // LE_CMD_SET_MONITOR_INPUT_FX
  static const int _count = 32; // LE_CMD_SET_MONITOR_INPUT_FX_COUNT
  static const int _param = 307; // LE_PLOG_SET_MONITOR_FX_PARAM
  static const int _enabled = 312; // LE_PLOG_SET_MONITOR_FX_ENABLED
  static const int _chain = 313; // LE_PLOG_SET_MONITOR_FX_CHAIN_ENABLED

  @override
  int? apply(RawLogEntry e, ChainState chain) {
    final p = e.payload;
    if (!const {_type, _count, _param, _enabled, _chain}.contains(e.code)) {
      return LaneCodes(input, -2).apply(e, chain);
    }
    if (_i32(p, 0) != input) return null;
    switch (e.code) {
      case _type:
        return chain.setType(_i32(p, 8), _i32(p, 12));
      case _count:
        return chain.setCount(_i32(p, 8));
      case _param:
        final packed = _i32(p, 8);
        return chain.setParam(packed >> 8, packed & 0xff, _f32(p, 12));
      case _enabled:
        return chain.setEnabled(_i32(p, 8), on: _i32(p, 12) != 0);
      default:
        return chain.setChainEnabled(on: _f32(p, 4) != 0);
    }
  }
}

int _i32(ByteData p, int at) => p.getInt32(at, Endian.little);

double _f32(ByteData p, int at) => p.getFloat32(at, Endian.little);
