import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_server_client/companion_server_client.dart';

/// The console as phones and tablets see it: what they show, and what their
/// commands do.
abstract interface class CompanionConsole {
  /// Which session is open. It changes when another one opens, and a command
  /// given over an older one is not run.
  int get revision;

  /// Something in [view] may have changed.
  Stream<void> get changes;

  /// The state for one link: the boards of [boards], each a
  /// `BoardPlace.text`, the texts in [language], and the [shelf] when asked.
  Map<String, StateValue> view({
    required Set<String> boards,
    required String language,
    required bool shelf,
  });

  /// The highest levels since the last call.
  LiveLevels levels();

  /// Where the playheads are, or null when what was said before still holds.
  Anchors? anchors();

  /// The picture of the loop of track [channel], or null when there is none.
  Wave? wave(int channel);

  /// Runs [command] for [deviceId]. Whether it is too old was checked before.
  Future<CommandAnswer> run(Command command, {required String deviceId});

  /// The files of a take, or null when there is no such take.
  Future<ServedTake?> takeFiles(String takeId);

  /// The picture of a take.
  Future<PeaksReply> takePeaks(String takeId);

  /// Whether the console records a take of the set. It says how things are
  /// now to each new listener.
  Stream<bool> get takeArmed;
}
