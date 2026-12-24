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
    this.found = const {},
    this.chosen = const {},
    this.finding,
    this.without,
    this.repairing = false,
    this.toOpen,
    this.failure,
  });

  /// The recordings that are missing or damaged.
  final List<AudioToRepair> recordings;

  /// The copies found of each recording looked for so far, on Internal and on
  /// the drives connected now.
  ///
  /// Null for one whose search failed: it can be asked for again.
  final Map<AudioToRepair, List<AudioCopy>?> found;

  /// The copy chosen for each recording that has one.
  final Map<AudioToRepair, AudioCopy> chosen;

  /// The recording being looked for, or null while the list shows.
  final AudioToRepair? finding;

  /// What the session plays without the recordings that have no copy. Null
  /// until every recording was looked for, when all have one, and when
  /// nothing would be left to play.
  final SessionWithoutAudio? without;

  /// Whether copies are being written.
  final bool repairing;

  /// The session to open now: this one, whole again, or the new one made
  /// without what is lost.
  final SessionCopy? toOpen;

  /// Why the last attempt changed nothing. Cleared by the next change.
  final SessionRepairFailure? failure;

  /// How many recordings still need a copy.
  int get toFind => recordings.length - chosen.length;

  /// Whether every recording has a copy.
  bool get ready => toFind == 0;

  /// The copies found of [finding]; null while they are looked for.
  List<AudioCopy>? get copies =>
      found.containsKey(finding) ? found[finding] ?? const [] : null;

  /// Whether [recording] was looked for everywhere and has no copy, or none
  /// that could be checked.
  bool isLost(AudioToRepair recording) =>
      !chosen.containsKey(recording) &&
      (recording.identity == null || (found[recording]?.isEmpty ?? false));

  /// Whether a recording is still being looked for.
  bool get searching => recordings.any(
    (recording) =>
        recording.identity != null &&
        !chosen.containsKey(recording) &&
        !found.containsKey(recording),
  );

  /// What the session plays without the lost recordings, once it can be
  /// opened without them: every other recording has its copy.
  SessionWithoutAudio? get offered =>
      recordings.every((r) => chosen.containsKey(r) || isLost(r))
      ? without
      : null;

  /// A copy with the given fields; [failure] is cleared unless passed.
  SessionRepairState copyWith({
    Map<AudioToRepair, List<AudioCopy>?>? found,
    Map<AudioToRepair, AudioCopy>? chosen,
    AudioToRepair? Function()? finding,
    SessionWithoutAudio? Function()? without,
    bool? repairing,
    SessionCopy? toOpen,
    SessionRepairFailure? failure,
  }) => SessionRepairState(
    recordings: recordings,
    found: found ?? this.found,
    chosen: chosen ?? this.chosen,
    finding: finding == null ? this.finding : finding(),
    without: without == null ? this.without : without(),
    repairing: repairing ?? this.repairing,
    toOpen: toOpen ?? this.toOpen,
    failure: failure,
  );

  @override
  List<Object?> get props => [
    recordings,
    found,
    chosen,
    finding,
    without,
    repairing,
    toOpen,
    failure,
  ];
}
