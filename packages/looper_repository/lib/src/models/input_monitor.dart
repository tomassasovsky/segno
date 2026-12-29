import 'package:equatable/equatable.dart';
import 'package:looper_repository/src/models/track_effect.dart';

/// What a hardware input's live monitor is asked to do.
///
/// Three states rather than two because a looper wants a middle one: you want
/// to hear yourself *into* a take without hearing the input over the loop
/// afterwards. [off] and [on] are unconditional; [auto] follows the record
/// arm, so the monitor opens when a track fed by this input arms and closes
/// when it stops.
///
/// This is **intent**, and it is what persists. The boolean the engine takes
/// is *reality*, resolved from this per the arm state — see
/// `LooperRepository.monitorResolved`.
enum MonitorMode {
  /// Never monitor this input.
  off,

  /// Monitor only while a track fed by this input is armed or capturing.
  auto,

  /// Always monitor this input.
  on,
}

/// The [MonitorMode] called [name], or null when nothing is.
///
/// Null rather than a default, deliberately: a name this build does not know
/// means "written by something else", and what to do about that is the
/// caller's decision — the session restore falls back to the manifest's older
/// boolean, the settings restore treats it as "nothing saved". Neither should
/// read it as a deliberate `off`.
MonitorMode? monitorModeFromName(String name) =>
    MonitorMode.values.asNameMap()[name];

/// The live-monitor configuration for one hardware input.
///
/// When [mode] opens the gate, hardware input [input] is monitored live
/// through a single
/// non-destructive [effects] chain, routed to the outputs in [outputMask],
/// scaled by [volume] and gated by [muted]. An empty [effects] chain is the
/// clean (dry) path — there is no special-case dry concept. The monitored
/// signal is never recorded and is independent of any track's record/playback
/// state.
///
/// This single chain is what is **snapshot-copied** onto a track lane the
/// moment you record into [input]: the take plays back through the chain you
/// monitored, while the recorded buffer stays clean. The copy is by value, so
/// editing the input chain afterwards never alters an earlier take.
class InputMonitor extends Equatable {
  /// Creates an [InputMonitor].
  const new({
    required this.input,
    this.mode = MonitorMode.off,
    this.outputMask = 0x3,
    this.volume = 1,
    this.pan = 0,
    this.muted = false,
    this.effects = const [],
    this.chainEnabled = true,
  });

  /// The hardware input channel this monitor routes.
  final int input;

  /// What this input's monitor is asked to do (the input-level gate). Intent,
  /// not reality: [MonitorMode.auto] resolves against the record arm.
  final MonitorMode mode;

  /// Bitmask of hardware output channels this monitor plays to (bit c => c).
  final int outputMask;

  /// Playback gain in `0..1`.
  final double volume;

  /// The monitor's pan, `-1` (left) .. `1` (right): the input's own image
  /// (a pair member sits hard on its side). Set through
  /// `LooperRepository.setInputPan` and the pair setters, not directly.
  final double pan;

  /// Whether the monitor is muted.
  final bool muted;

  /// The input's live effect chain, in processing order. Never recorded; an
  /// empty chain is the clean (dry) path. Snapshot-copied to a lane on record.
  final List<TrackEffect> effects;

  /// Whether the whole chain is engaged (R15/R18). A chain-disabled monitor is
  /// treated as dry: it sounds dry live AND is never snapshot-copied onto a
  /// recording lane (D-CHAINDIS).
  final bool chainEnabled;

  /// Returns a copy with the given fields replaced.
  InputMonitor copyWith({
    MonitorMode? mode,
    int? outputMask,
    double? volume,
    double? pan,
    bool? muted,
    List<TrackEffect>? effects,
    bool? chainEnabled,
  }) => InputMonitor(
    input: input,
    mode: mode ?? this.mode,
    outputMask: outputMask ?? this.outputMask,
    volume: volume ?? this.volume,
    pan: pan ?? this.pan,
    muted: muted ?? this.muted,
    effects: effects ?? this.effects,
    chainEnabled: chainEnabled ?? this.chainEnabled,
  );

  @override
  List<Object?> get props => [
    input,
    mode,
    outputMask,
    volume,
    pan,
    muted,
    effects,
    chainEnabled,
  ];
}

/// [monitors] with the right input of each pair in [lefts] heard as the left
/// one is: its mode, outputs, mute and level. The right input keeps its own
/// effects, which play again once it is unlinked.
Map<int, InputMonitor> monitorsInPairs(
  Map<int, InputMonitor> monitors,
  Iterable<int> lefts,
) {
  final next = {...monitors};
  for (final left in lefts) {
    final heard = next[left] ?? InputMonitor(input: left);
    final own = next[left + 1];
    if (own == null && !next.containsKey(left)) continue;
    next[left + 1] = (own ?? InputMonitor(input: left + 1)).copyWith(
      mode: heard.mode,
      outputMask: heard.outputMask,
      volume: heard.volume,
      muted: heard.muted,
    );
  }
  return next;
}
