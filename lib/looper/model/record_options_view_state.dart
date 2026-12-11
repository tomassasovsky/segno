import 'package:equatable/equatable.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/looper/model/record_options.dart';

/// Presentation acknowledgement for the most recent length edit.
enum LengthEditPhase { pending, applied, refused }

/// One view intent; nullable bars retain the Use default distinction.
final class LengthEditAttempt extends Equatable {
  const new({
    required this.id,
    required this.channel,
    required this.bars,
    required this.phase,
    this.capacityFailure = false,
  });
  final int id;
  final int? channel;
  final int? bars;
  final LengthEditPhase phase;
  final bool capacityFailure;

  @override
  List<Object?> get props => [id, channel, bars, phase, capacityFailure];
}

/// What a looper mode request came to: the player must confirm stopping
/// the loops first, the gate refuses it, or the mode is switching.
enum LooperModeOutcome { confirm, refused, switched }

/// The latest looper mode request: the [mode] asked for, what it came to,
/// and the [gate] it was measured at. [serial] tells two equal answers
/// apart, so each request is followed once.
final class LooperModeRequest extends Equatable {
  const new({
    required this.serial,
    required this.mode,
    required this.outcome,
    required this.gate,
  });
  final int serial;
  final LooperMode mode;
  final LooperModeOutcome outcome;
  final LooperModeGate gate;

  @override
  List<Object?> get props => [serial, mode, outcome, gate];
}

/// Accepted owner projection plus presentation-only edit acknowledgement,
/// and what switching to each looper mode would do when last measured.
final class RecordOptionsViewState extends Equatable {
  const new({
    required this.options,
    this.lengthAttempt,
    this.looperModeGates = const {},
    this.modeRequest,
  });
  final RecordOptions options;
  final LengthEditAttempt? lengthAttempt;

  /// What switching to each mode would do, as the engine measured it at the
  /// last `RecordOptionsCubit.measureLooperModes`.
  final Map<LooperMode, LooperModeGate> looperModeGates;

  /// The latest looper mode request, which the Loop mode views follow.
  final LooperModeRequest? modeRequest;

  @override
  List<Object?> get props => [
    options,
    lengthAttempt,
    looperModeGates,
    modeRequest,
  ];
}
