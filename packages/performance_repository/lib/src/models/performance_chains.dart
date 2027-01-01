import 'package:audio_values/audio_values.dart';
import 'package:meta/meta.dart';
import 'package:performance_repository/src/engine_contract.dart';

/// The state a performance-capture arm/disarm snapshot needs that the engine
/// snapshot alone cannot supply: every FX stage's effect chains, and the master
/// limiter (mirrors `AudioEngine`'s write-only surface for both — the
/// repository that owns the live chain/limiter cache hands them in, the same
/// way `session_repository`'s `SessionChains` works for session saves).
///
/// All four stages of the FX v3 model are represented: Input ([monitors]),
/// Loop ([laneChains]), Track ([trackChains]). The selected output stage is
/// captured from the engine at arm.
/// Every stage also carries its chain-enabled flag, and
/// each entry its own `enabled` bit, so a replay can seed arm-time bypass
/// state instead of guessing (R3).
///
/// Each chain's entries are [EffectSnapshot]s: the engine's wire form the
/// manifest records, with each entry's `enabled` bit as the engine holds it
/// (its rack's switch applied); the looper repository builds them.
@immutable
class PerformanceChains {
  /// Creates a [PerformanceChains].
  const new({
    this.laneChains = const [],
    this.monitors = const [],
    this.trackChains = const [],
    this.outputChains = const [],
    this.limiterEnabled = false,
    this.limiterCeiling = 0.99,
  });

  /// The Loop-stage (per-lane) effect chains active at the moment of the
  /// snapshot.
  final List<PerformanceLaneChain> laneChains;

  /// The Input-stage per-input monitor configurations active at the moment of
  /// the snapshot.
  final List<PerformanceMonitorState> monitors;

  /// The Track-stage (per-track stereo bus) chains active at the moment of the
  /// snapshot.
  final List<PerformanceTrackChain> trackChains;

  /// Configured output chains before arm; capture freezes its own destination.
  final List<PerformanceOutputChain> outputChains;

  /// Whether the master peak limiter is enabled.
  final bool limiterEnabled;

  /// The master peak limiter's ceiling (`0..1`), meaningful only when
  /// [limiterEnabled].
  final double limiterCeiling;
}

/// One track's Track-stage (stereo bus) chain at the moment of a performance
/// snapshot.
///
/// Unlike the Loop stage — where the manifest's lane record also carries PCM,
/// length and the deferred flag, so the arm snapshot needs its own
/// `PerformanceLaneSnapshot` shape — a bus chain is nothing but its entries and
/// its flag. So this one class is BOTH the hand-in DTO and the manifest record,
/// and owns the JSON for it; there is no second near-identical shape to drift
/// from.
@immutable
class PerformanceTrackChain {
  /// Creates a [PerformanceTrackChain].
  const new({
    required this.channel,
    this.effects = const [],
    this.chainEnabled = true,
  });

  /// Rebuilds a [PerformanceTrackChain] from a decoded JSON map. An absent
  /// `chainEnabled` reads as engaged, matching the writer's omit-when-default
  /// rule (and R15's "migration defaults every level to enabled").
  factory fromJson(Map<String, dynamic> json) => PerformanceTrackChain(
    channel: (json['channel'] as num).toInt(),
    chainEnabled: json['chainEnabled'] as bool? ?? true,
    effects: effectsFromJson(json['effects']),
  );

  /// Track channel whose stereo bus this chain sits on.
  final int channel;

  /// The chain's entries, in order.
  final List<EffectSnapshot> effects;

  /// Whether the chain is engaged as a whole (R15).
  final bool chainEnabled;

  /// Serializes this chain to a JSON map, omitting both fields at their
  /// defaults so an all-default record stays minimal.
  Map<String, dynamic> toJson() => {
    'channel': channel,
    if (!chainEnabled) 'chainEnabled': false,
    if (effects.isNotEmpty) 'effects': [for (final e in effects) e.toJson()],
  };
}

/// One output destination's post-sum chain at the moment of a performance
/// snapshot — the [PerformanceTrackChain] twin, keyed by destination.
@immutable
class PerformanceOutputChain {
  /// Creates a [PerformanceOutputChain].
  const new({
    required this.bus,
    this.effects = const [],
    this.chainEnabled = true,
  });

  /// Rebuilds a [PerformanceOutputChain] from a decoded JSON map, on the same
  /// omit-when-default rule as [PerformanceTrackChain.fromJson].
  factory fromJson(Map<String, dynamic> json) => PerformanceOutputChain(
    bus: (json['bus'] as num).toInt(),
    chainEnabled: json['chainEnabled'] as bool? ?? true,
    effects: effectsFromJson(json['effects']),
  );

  /// The output destination this chain sits after.
  final int bus;

  /// The chain's entries, in order.
  final List<EffectSnapshot> effects;

  /// Whether the chain is engaged as a whole (R15).
  final bool chainEnabled;

  /// Serializes this chain to a JSON map, omitting both fields at their
  /// defaults so an all-default record stays minimal.
  Map<String, dynamic> toJson() => {
    'bus': bus,
    if (!chainEnabled) 'chainEnabled': false,
    if (effects.isNotEmpty) 'effects': [for (final e in effects) e.toJson()],
  };
}

/// One lane's effect chain at the moment of a performance snapshot.
///
/// Stored structured (not an opaque encoded string, unlike
/// `session_repository`'s `SessionLaneChain`): the manifest's FX entries are a
/// canonical machine-readable record `daw_export` reads directly as plain
/// JSON, so each entry's wire map is embedded as-is.
@immutable
class PerformanceLaneChain {
  /// Creates a [PerformanceLaneChain].
  const new({
    required this.channel,
    required this.lane,
    required this.effects,
    this.chainEnabled = true,
    this.input,
  });

  /// Track channel this chain belongs to.
  final int channel;

  /// Lane index within the track.
  final int lane;

  /// The chain's entries, in order (each carrying its own `enabled` bit).
  final List<EffectSnapshot> effects;

  /// Whether the chain is engaged as a whole (R15).
  final bool chainEnabled;

  /// The input that the sound in the lane was recorded from, or null when it
  /// holds none or that is not known.
  final int? input;
}

/// The pedals of one chain of a looper track as a take ends (SEG-349). The log
/// has how they changed, but only their kinds: this is what says which pedals
/// they are.
@immutable
class PerformanceEndChain {
  /// Creates a [PerformanceEndChain].
  const new({
    required this.channel,
    this.lane,
    this.input,
    this.effects = const [],
  });

  /// Rebuilds a [PerformanceEndChain] from a decoded JSON map.
  factory fromJson(Map<String, dynamic> json) => PerformanceEndChain(
    channel: (json['channel'] as num).toInt(),
    lane: (json['lane'] as num?)?.toInt(),
    input: (json['input'] as num?)?.toInt(),
    effects: effectsFromJson(json['effects']),
  );

  /// The track's channel.
  final int channel;

  /// The lane whose chain it is, or null for the track's own.
  final int? lane;

  /// The input that the sound in [lane] was recorded from, where that is
  /// known.
  final int? input;

  /// The pedals, in order.
  final List<EffectSnapshot> effects;

  /// Serializes this chain to a JSON map.
  Map<String, dynamic> toJson() => {
    'channel': channel,
    'lane': ?lane,
    'input': ?input,
    if (effects.isNotEmpty) 'effects': [for (final e in effects) e.toJson()],
  };
}

/// One hardware input's live-monitor configuration at the moment of a
/// performance snapshot: routing/mix plus its effect chain.
@immutable
class PerformanceMonitorState {
  /// Creates a [PerformanceMonitorState].
  const new({
    required this.input,
    required this.enabled,
    required this.outputMask,
    required this.volume,
    required this.muted,
    required this.effects,
    this.chainEnabled = true,
  });

  /// Hardware input index.
  final int input;

  /// Whether live monitoring of the input is enabled.
  final bool enabled;

  /// Bitmask of output channels the monitor plays to.
  final int outputMask;

  /// Monitor output gain in `0..LE_MAX_GAIN` (2.0, +6.02 dB headroom above
  /// unity).
  final double volume;

  /// Whether the monitor is muted.
  final bool muted;

  /// The monitor chain's entries, in order (each carrying its own `enabled`
  /// bit).
  final List<EffectSnapshot> effects;

  /// Whether the monitor's chain is engaged as a whole (R15).
  final bool chainEnabled;
}
