part of 'new_loop_cubit.dart';

/// What a new session starts with.
enum NewLoopStart {
  /// Empty tracks: today's New session.
  emptyTracks,

  /// Ed's setup: tracks 1 to 4 named, each with an Ed's Rack sound but RC20.
  edsSetup,
}

/// Where Ed's setup's sounds are.
enum EdsSetupStatus {
  /// Not asked for yet.
  idle,

  /// Being read.
  loading,

  /// Read, and they fit the effects budget.
  ready,

  /// One of them is missing or unreadable.
  missing,

  /// Read, but they would go over the effects budget.
  overBudget,
}

/// State of the [NewLoopCubit].
class NewLoopState extends Equatable {
  /// Creates a [NewLoopState].
  const new({
    this.start = NewLoopStart.emptyTracks,
    this.eds = EdsSetupStatus.idle,
    this.template,
    this.inputs = const [],
    this.edsInputs,
    this.keepSetup = true,
  });

  /// The chosen start.
  final NewLoopStart start;

  /// Where Ed's setup's sounds are.
  final EdsSetupStatus eds;

  /// Ed's setup, once read.
  final NewLoopTemplate? template;

  /// The interface's inputs Ed's setup can record, empty with no interface.
  final List<SoundSource> inputs;

  /// Which of [inputs] are the guitar and the mic, or null with none.
  final EdsInputs? edsInputs;

  /// Whether the new session keeps the effects, tempo and pedal setup (the
  /// sheet's toggle, on by default).
  final bool keepSetup;

  /// Where Ed's setup's sounds are, as far as Start new session is
  /// concerned: over the budget only counts while the live effects stay.
  EdsSetupStatus get edsForStart =>
      eds == EdsSetupStatus.overBudget && !keepSetup
      ? EdsSetupStatus.ready
      : eds;

  /// The template Start new session applies: Ed's setup when it is chosen and
  /// ready, else none. With no interface its tracks keep their inputs.
  NewLoopTemplate? get chosenTemplate {
    if (start != NewLoopStart.edsSetup || edsForStart != EdsSetupStatus.ready) {
      return null;
    }
    final chosen = edsInputs;
    return chosen == null
        ? template
        : template?.recording(edsTrackInputs(chosen));
  }

  /// Whether Start new session can run.
  bool get canStart =>
      start == NewLoopStart.emptyTracks || chosenTemplate != null;

  /// Returns a copy with the given fields replaced.
  NewLoopState copyWith({
    NewLoopStart? start,
    EdsSetupStatus? eds,
    NewLoopTemplate? template,
    List<SoundSource>? inputs,
    EdsInputs? edsInputs,
    bool? keepSetup,
  }) => NewLoopState(
    start: start ?? this.start,
    eds: eds ?? this.eds,
    template: template ?? this.template,
    inputs: inputs ?? this.inputs,
    edsInputs: edsInputs ?? this.edsInputs,
    keepSetup: keepSetup ?? this.keepSetup,
  );

  @override
  List<Object?> get props => [
    start,
    eds,
    template,
    inputs,
    edsInputs,
    keepSetup,
  ];
}
