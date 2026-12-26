part of 'send_cubit.dart';

/// What is sent of a take, and how far it is.
class const SendState({
  final MixdownKind kind = MixdownKind.song,
  final SendStep step = SendStep.choosing,

  /// How much of the files is written, 0 to 1.
  final double progress = 0,

  /// Why the last try did not work.
  final SendTrouble? trouble,

  /// How much comes from the console first, or null when nobody knows.
  final int? bytes,
}) extends Equatable {
  /// Whether something is under way.
  bool get isBusy => step != SendStep.choosing && step != SendStep.done;

  SendState _with({
    MixdownKind? kind,
    SendStep? step,
    double progress = 0,
    SendTrouble? trouble,
    int? bytes,
  }) => SendState(
    kind: kind ?? this.kind,
    step: step ?? this.step,
    progress: progress,
    trouble: trouble,
    bytes: bytes ?? this.bytes,
  );

  @override
  List<Object?> get props => [kind, step, progress, trouble, bytes];
}

/// What happens to a take that is sent.
enum SendStep {
  /// The player says what to send.
  choosing,

  /// It comes from the console first.
  fetching,

  /// Its files are written.
  writing,

  /// The system's share sheet has them.
  sharing,

  /// The share sheet is gone.
  done,
}

/// Why a take was not sent.
enum SendTrouble {
  /// Its files could not be read.
  unreadable,

  /// There was no room for what was made of them.
  noRoom,

  /// The share sheet did not open.
  noMenu,
}
