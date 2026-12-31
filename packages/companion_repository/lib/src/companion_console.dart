import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_server_client/companion_server_client.dart';

/// The console as phones and tablets see it: what they show, and what their
/// commands do.
abstract interface class CompanionConsole {
  /// Which session is open. It changes when another one opens, and a command
  /// given over an older one is not run.
  int get revision;

  /// Something in [view] or the [revision] may have changed.
  Stream<void> get changes;

  /// The state for one link: the boards of [boards], each a
  /// `BoardPlace.text`, the texts in [language], and the [shelf] when asked.
  ///
  /// It is read up to 30 times a second and compared with the last one, so a
  /// value that did not change is best the same object.
  Map<String, StateValue> view({
    required Set<String> boards,
    required String language,
    required bool shelf,
  });

  /// The highest levels since the last call. All links share one call.
  LiveLevels levels();

  /// Where the playheads are, or null when what the last call that was not
  /// null said still holds. All links share one call, 30 times a second.
  Anchors? anchors();

  /// The picture of the loop of track [channel], or null when there is none.
  Wave? wave(int channel);

  /// Runs [command] for [deviceId]. Whether it is too old, and whether the
  /// link was given the key of an `UndoEdit`, was checked before.
  ///
  /// When it completes, [view] shows what the command did: the answer goes out
  /// right after that state.
  Future<CommandAnswer> run(Command command, {required String deviceId});

  /// The files of a take, or null when there is no such take.
  Future<ServedTake?> takeFiles(String takeId);

  /// The picture of a take.
  Future<PeaksReply> takePeaks(String takeId);

  /// The pedals of a take with their texts in [language], or null when there is
  /// no such take.
  Future<TakePedalsReply?> takePedals(
    String takeId, {
    required String language,
  });

  /// The board of [track], a `BoardPlace.text`, with the pedals of [ask]. It
  /// changes nothing on the console. Null when there is no such take or track.
  ///
  /// Throws: a [CompanionFormatException] for an [ask] that makes no sense.
  Future<TakeBoard?> setTakePedals(
    String takeId,
    String track,
    PedalsAsk ask, {
    required String language,
  });

  /// How far the remade sound [name] of [track] is, or null when there is no
  /// such take. Asking puts it in the queue. It is not asked while [takeArmed].
  Future<RemadeReply?> remade(
    String takeId,
    String track,
    String name, {
    required String deviceId,
  });

  /// Where the frames of [piece] of a remade sound are, or null when it is not
  /// ready.
  Future<RemadePiece?> remadePiece(
    String takeId,
    String track,
    String name,
    int piece, {
    required String deviceId,
  });

  /// Whether the console records a take of the set, or still writes one that
  /// was stopped. It says how things are now to each new listener.
  Stream<bool> get takeArmed;
}
