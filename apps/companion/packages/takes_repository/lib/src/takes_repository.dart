// The clients are what a later part of SEG-295 works with.
// ignore_for_file: avoid_unused_constructor_parameters

import 'dart:typed_data';

import 'package:console_link_client/console_link_client.dart';
import 'package:document_store_client/document_store_client.dart';
import 'package:share_client/share_client.dart';
import 'package:take_player_client/take_player_client.dart';
import 'package:takes_repository/src/local_take.dart';
import 'package:takes_repository/src/take_download.dart';

/// Keeps the takes on this device: gets their files from the console, plays
/// and trims them, and hands files to other apps.
///
/// What the console has is in the state of its repository, and a cubit joins
/// the two. A take that is here stays when the console deletes its own.
class TakesRepository {
  /// Creates a [TakesRepository].
  new({
    required ConsoleLinkClient link,
    required this._documents,
    required TakePlayer player,
    required ShareClient sharing,
  });

  final DocumentStore _documents;

  // The store and the player come with a later part of SEG-295. Until then no
  // take is here and none comes.

  /// The takes this device knows, and again after each change.
  Stream<List<LocalTake>> get local => Stream.value(const []);

  /// The download now, or null without one, and again as it goes on.
  Stream<TakeDownload?> get download => Stream.value(null);

  /// How many bytes [get] still has to bring for [files] of a take. Null when
  /// the console does not say.
  Future<int?> bytesOf(
    String takeId, {
    required ConsoleAccess access,
    required TakeFiles files,
  }) async => null;

  /// Gets [files] of a take, whole, in place of another download. What a
  /// download before left here is used.
  ///
  /// It ends when they are in [local], or when nothing comes any more, and
  /// never fails: [download] says why.
  Future<void> get(
    String takeId, {
    required ConsoleAccess access,
    required TakeFiles files,
  }) async {}

  /// Gets the dry stems of the looper track at [channel], as [get] does: they
  /// have what it played while it was muted, without its pedals.
  Future<void> getDry(
    String takeId, {
    required ConsoleAccess access,
    required int channel,
  }) async {}

  /// Goes on with the download that waits, now that the console is there. It
  /// does nothing without one.
  Future<void> resume(ConsoleAccess access) async {}

  /// Ends the download. What came stays, for the next time.
  Future<void> stopDownload() async {}

  /// The picture of a take, each peak 0 to 255, from this device when it was
  /// here before. Null while the console gives none.
  Future<Uint8List?> peaks(
    String takeId, {
    required ConsoleAccess access,
  }) async => null;

  /// Plays a take that is here, trimmed and balanced, from [from] in its trim.
  /// It is balanced only with every track here.
  Future<void> listen(String takeId, {Duration from = Duration.zero}) async {}

  /// Stops playing. The player goes on from the last [position].
  Future<void> pause() async {}

  /// What is heard now, in the trim, and null once nothing plays any more: at
  /// the end of the take too.
  Stream<Duration?> get position => const Stream.empty();

  /// Plays and sends only [stretch] of a take from now on.
  Future<void> setTrim(String takeId, TakeStretch stretch) async {}

  /// Makes each track and input of a take as loud as [balance] says, also while
  /// it plays.
  Future<void> setBalance(String takeId, TakeBalance balance) async {}

  /// Gives a take the player's star or takes it away, on this device only.
  Future<void> setKept(String takeId, {required bool kept}) async {}

  /// The path of an own folder for the files that are made of a take to
  /// [share], which is made when it is not there.
  Future<String> sendFolder(String takeId) => _documents.folder('send-$takeId');

  /// Hands the files at [paths] to another app.
  ///
  /// Throws: a [ShareException] when the share sheet cannot be shown.
  Future<void> share(List<String> paths) async {}
}
