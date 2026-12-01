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

/// Accepted owner projection plus presentation-only edit acknowledgement,
/// and what switching to each looper mode would do when last measured.
final class RecordOptionsViewState extends Equatable {
  const new({
    required this.options,
    this.lengthAttempt,
    this.looperModeGates = const {},
  });
  final RecordOptions options;
  final LengthEditAttempt? lengthAttempt;

  /// What switching to each mode would do, as the engine measured it at the
  /// last `RecordOptionsCubit.measureLooperModes`.
  final Map<LooperMode, LooperModeGate> looperModeGates;

  @override
  List<Object?> get props => [options, lengthAttempt, looperModeGates];
}
