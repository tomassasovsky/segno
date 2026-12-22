part of 'fx_cubit.dart';

/// The Effects page's selection: the kind in view, and where each of the
/// three strips was left.
class FxState extends Equatable {
  /// Creates an [FxState].
  const new({
    this.kind = FxDestinationKind.liveInput,
    this.input = 0,
    this.track = 0,
    this.output = 0,
    this.part = FxTrackPart.whole,
    this.fitsRoom = const {},
    this.fitsAt = const {},
    this.trying,
    this.trialSlots = const {},
  });

  /// An [FxState] pointed at [destination], with the other strips at their
  /// defaults.
  factory at(FxDestination destination) => FxState(
    kind: destination.kind,
    input: destination.kind == FxDestinationKind.liveInput
        ? destination.index
        : 0,
    track: destination.kind == FxDestinationKind.recordedTrack
        ? destination.index
        : 0,
    output: destination.kind == FxDestinationKind.output
        ? destination.index
        : 0,
    part: destination.part,
  );

  /// Which strip is showing.
  final FxDestinationKind kind;

  /// Where the Live inputs strip was left.
  final int input;

  /// Where the Recorded tracks strip was left ([FxDestination.allTracksIndex]
  /// for All tracks).
  final int track;

  /// Where the Outputs strip was left.
  final int output;

  /// Which part of [track] is selected.
  final FxTrackPart part;

  /// Whether each addition the library last weighed fits the processing left
  /// at its destination, by the library's key for it
  /// ([FxCubit.weighAdditions]).
  final Map<String, bool> fitsRoom;

  /// Whether the sound last weighed at several places fits the processing
  /// left at each ([FxCubit.weighPlaces]).
  final Map<FxAddress, bool> fitsAt;

  /// The library choice playing as a trial, or null when none is
  /// ([FxCubit.tryChoice]).
  final FxLibraryChoice? trying;

  /// The slot identities a trial has put on a chain, from just before they
  /// are on it until they are off again: what a surface leaves out to say
  /// what the chain itself holds.
  final Set<String> trialSlots;

  /// The selected source within the current kind.
  int get index => switch (kind) {
    FxDestinationKind.liveInput => input,
    FxDestinationKind.recordedTrack => track,
    FxDestinationKind.output => output,
  };

  /// Where the page is pointed.
  FxDestination get destination =>
      FxDestination(kind: kind, index: index, part: part);

  /// A copy with the given fields replaced. [index] writes the current kind's
  /// own remembered source.
  FxState copyWith({
    FxDestinationKind? kind,
    int? index,
    FxTrackPart? part,
    Map<String, bool>? fitsRoom,
    Map<FxAddress, bool>? fitsAt,
    Set<String>? trialSlots,
  }) {
    final nextKind = kind ?? this.kind;
    return FxState(
      kind: nextKind,
      input: index != null && nextKind == FxDestinationKind.liveInput
          ? index
          : input,
      track: index != null && nextKind == FxDestinationKind.recordedTrack
          ? index
          : track,
      output: index != null && nextKind == FxDestinationKind.output
          ? index
          : output,
      part: part ?? this.part,
      fitsRoom: fitsRoom ?? this.fitsRoom,
      fitsAt: fitsAt ?? this.fitsAt,
      trying: trying,
      trialSlots: trialSlots ?? this.trialSlots,
    );
  }

  /// A copy whose trial is [choice] in the slots [trialSlots], or that has
  /// none.
  FxState withTrying(
    FxLibraryChoice? choice, {
    Set<String> trialSlots = const {},
  }) => FxState(
    kind: kind,
    input: input,
    track: track,
    output: output,
    part: part,
    fitsRoom: fitsRoom,
    fitsAt: fitsAt,
    trying: choice,
    trialSlots: trialSlots,
  );

  @override
  List<Object?> get props => [
    kind,
    input,
    track,
    output,
    part,
    fitsRoom,
    fitsAt,
    trying,
    trialSlots,
  ];
}
