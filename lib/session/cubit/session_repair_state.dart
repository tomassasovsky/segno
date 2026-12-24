part of 'session_repair_cubit.dart';

/// Why the copies were not put in place. The session is as it was.
enum SessionRepairFailure {
  /// A chosen copy left with its drive, or changed.
  copyGone,

  /// Another operation is in flight.
  busy,

  /// Internal could not be written.
  failed,
}

/// State of the [SessionRepairCubit].
class SessionRepairState extends Equatable {
  /// Creates a [SessionRepairState].
  const new({
    required this.recordings,
    this.chosen = const {},
    this.finding,
    this.copies,
    this.repairing = false,
    this.repaired = false,
    this.failure,
  });

  /// The recordings that are missing or damaged.
  final List<AudioToRepair> recordings;

  /// The copy chosen for each recording that has one.
  final Map<AudioToRepair, AudioCopy> chosen;

  /// The recording being looked for, or null while the list shows.
  final AudioToRepair? finding;

  /// The copies found of [finding]; null while they are looked for.
  final List<AudioCopy>? copies;

  /// Whether the copies are being put in place.
  final bool repairing;

  /// Whether they are all in place, and the session can open.
  final bool repaired;

  /// Why the last attempt changed nothing. Cleared by the next change.
  final SessionRepairFailure? failure;

  /// How many recordings still need a copy.
  int get toFind => recordings.length - chosen.length;

  /// Whether every recording has a copy.
  bool get ready => toFind == 0;

  /// A copy with the given fields; [failure] is cleared unless passed.
  SessionRepairState copyWith({
    Map<AudioToRepair, AudioCopy>? chosen,
    AudioToRepair? Function()? finding,
    List<AudioCopy>? Function()? copies,
    bool? repairing,
    bool? repaired,
    SessionRepairFailure? failure,
  }) => SessionRepairState(
    recordings: recordings,
    chosen: chosen ?? this.chosen,
    finding: finding == null ? this.finding : finding(),
    copies: copies == null ? this.copies : copies(),
    repairing: repairing ?? this.repairing,
    repaired: repaired ?? this.repaired,
    failure: failure,
  );

  @override
  List<Object?> get props => [
    recordings,
    chosen,
    finding,
    copies,
    repairing,
    repaired,
    failure,
  ];
}
