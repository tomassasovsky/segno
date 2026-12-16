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

/// The looper mode the player is deciding on: the Loop mode panel is open
/// for [mode].
///
/// [resolving] is the block the panel's action was run on while its switch
/// waits for the engine: a take that ends at the next bar or loop end, or an
/// arm being withdrawn. `null` while the player has not chosen yet.
final class LooperModeChoice extends Equatable {
  const new(this.mode, {this.resolving});
  final LooperMode mode;
  final LooperModeBlock? resolving;

  @override
  List<Object?> get props => [mode, resolving];
}

/// A looper mode switch that went through: the [mode] now in force and the
/// [block] that was cleared for it (its gate is open when nothing stood in
/// the way, playing when only the loops were stopped).
final class LooperModeSwitched extends Equatable {
  const new({required this.mode, required this.block});
  final LooperMode mode;
  final LooperModeBlock block;

  @override
  List<Object?> get props => [mode, block];
}

/// A looper mode switch the engine turned down: the [mode] asked for and the
/// [gate] measured after the refusal (open or playing when the engine gave
/// no reason). [serial] tells two equal refusals apart, so each is said
/// once.
final class LooperModeRefusal extends Equatable {
  const new({required this.serial, required this.mode, required this.gate});
  final int serial;
  final LooperMode mode;
  final LooperModeGate gate;

  @override
  List<Object?> get props => [serial, mode, gate];
}

/// Accepted owner projection plus presentation-only edit acknowledgement,
/// and where a looper mode change stands.
final class RecordOptionsViewState extends Equatable {
  const new({
    required this.options,
    this.lengthAttempt,
    this.looperModeBlocks = const {},
    this.modeChoice,
    this.modeSwitched,
    this.modeRefusal,
  });
  final RecordOptions options;
  final LengthEditAttempt? lengthAttempt;

  /// What switching to each mode would do and the tracks behind a refusal,
  /// as the engine measured it at the last
  /// `RecordOptionsCubit.measureLooperModes`.
  final Map<LooperMode, LooperModeBlock> looperModeBlocks;

  /// The mode whose panel is open, or `null`.
  final LooperModeChoice? modeChoice;

  /// The last switch made from the Loop mode page, for its result line.
  final LooperModeSwitched? modeSwitched;

  /// The latest switch the engine turned down, which the Loop mode views
  /// say in a notice.
  final LooperModeRefusal? modeRefusal;

  /// This state with [options] and [lengthAttempt] replaced; a mode change
  /// stands where it stood.
  RecordOptionsViewState withOptions(
    RecordOptions options, {
    required LengthEditAttempt? lengthAttempt,
  }) => RecordOptionsViewState(
    options: options,
    lengthAttempt: lengthAttempt,
    looperModeBlocks: looperModeBlocks,
    modeChoice: modeChoice,
    modeSwitched: modeSwitched,
    modeRefusal: modeRefusal,
  );

  /// This state with the mode change replaced: the measured [blocks], the
  /// open [choice], the [switched] result and the latest [refusal].
  RecordOptionsViewState withLooperMode({
    required Map<LooperMode, LooperModeBlock> blocks,
    required LooperModeChoice? choice,
    required LooperModeSwitched? switched,
    LooperModeRefusal? refusal,
  }) => RecordOptionsViewState(
    options: options,
    lengthAttempt: lengthAttempt,
    looperModeBlocks: blocks,
    modeChoice: choice,
    modeSwitched: switched,
    modeRefusal: refusal ?? modeRefusal,
  );

  @override
  List<Object?> get props => [
    options,
    lengthAttempt,
    looperModeBlocks,
    modeChoice,
    modeSwitched,
    modeRefusal,
  ];
}
