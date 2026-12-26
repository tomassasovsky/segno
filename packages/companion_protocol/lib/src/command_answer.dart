import 'package:companion_protocol/src/wire.dart';

/// How a command ended.
enum ResultStatus {
  /// It was done, or there was nothing to do.
  ok,

  /// The console did not do it, and says why.
  refused,

  /// The console tried and could not.
  failed,
}

/// Why a command was not done, or what is wrong though it was.
enum CommandReason {
  /// The app had not seen the newest session yet. Nothing was tried.
  staleRevision,

  /// The player acted too long ago. Nothing was tried.
  tooLate,

  /// It would end a recording or the music.
  wouldInterrupt,

  /// A session is loading.
  sessionBusy,

  /// What it changes is locked now.
  locked,

  /// Another device sets the tempo.
  externalClock,

  /// The console does not have what it names.
  notFound,

  /// A value the console does not take.
  invalid,

  /// The console has no room for it.
  noRoom,

  /// A later value for the same control took its place.
  replaced,

  /// The console cannot do it at this moment.
  notReady,

  /// It could not be saved. With [ResultStatus.ok] it is heard all the same.
  notSaved,

  /// The console does not know this command.
  unsupported,

  /// Something broke. The console's log says what.
  failed,
}

/// What the console says about one command.
class CommandAnswer extends WireValue {
  /// The command was done. [undo] is the key for `UndoEdit`, for what no value
  /// can put back.
  const new ok({this.reason, this.undo}) : status = ResultStatus.ok;

  /// The command was not done because of [reason].
  const new refused(CommandReason this.reason)
    : status = ResultStatus.refused,
      undo = null;

  /// The command broke.
  const new failed([CommandReason this.reason = CommandReason.failed])
    : status = ResultStatus.failed,
      undo = null;

  const new _(this.status, this.reason, this.undo);

  /// Reads a [CommandAnswer].
  factory fromJson(Map<String, Object?> json) => CommandAnswer._(
    json.readEnum('status', ResultStatus.values),
    json.readEnumOrNull('reason', CommandReason.values),
    json.readOrNull('undo'),
  );

  /// How it ended.
  final ResultStatus status;

  /// Why. The app has its own words for each.
  final CommandReason? reason;

  /// The key that takes the change back, for `UndoEdit`.
  final String? undo;

  @override
  Map<String, Object?> toJson() => {
    'status': status.name,
    'reason': ?reason?.name,
    'undo': ?undo,
  };

  @override
  List<Object?> get props => [status, reason, undo];
}
