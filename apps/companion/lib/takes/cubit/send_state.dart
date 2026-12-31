part of 'send_cubit.dart';

/// What is sent of a take, and how far it is.
class const SendState({
  final MixdownKind kind = MixdownKind.song,
  final SendStep step = SendStep.choosing,

  /// How much of the files is written, 0 to 1.
  final double progress = 0,

  /// Why the last try did not work.
  final SendTrouble? trouble,

  /// Whether what it needs waits until the console has recorded.
  final bool isWaiting = false,

  /// How much comes from the console first, or null when nobody knows.
  final int? bytes,

  /// Whether the console can be asked.
  final bool isThere = false,
}) extends Equatable {
  /// Whether something is under way.
  bool get isBusy => step != SendStep.choosing && step != SendStep.done;

  SendState _with({
    MixdownKind? kind,
    SendStep? step,
    double progress = 0,
    SendTrouble? trouble,
    bool isWaiting = false,
    int? bytes,
    bool? isThere,
  }) => SendState(
    kind: kind ?? this.kind,
    step: step ?? this.step,
    progress: progress,
    trouble: trouble,
    isWaiting: isWaiting,
    bytes: bytes ?? this.bytes,
    isThere: isThere ?? this.isThere,
  );

  @override
  List<Object?> get props => [
    kind,
    step,
    progress,
    trouble,
    isWaiting,
    bytes,
    isThere,
  ];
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

  /// No track of it is heard.
  silent,

  /// The sound of its changed pedals is not here, and there is no console.
  pedalsNeedConsole,

  /// The console could not make that sound.
  pedalsFailed,

  /// The console has no room for it.
  pedalsConsoleSpace,

  /// There was no room for what was made of them.
  noRoom,

  /// The share sheet did not open.
  noMenu,
}
