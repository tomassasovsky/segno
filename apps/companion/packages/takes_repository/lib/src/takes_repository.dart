import 'dart:io';
import 'dart:typed_data';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_link_client/console_link_client.dart';
import 'package:document_store_client/document_store_client.dart';
import 'package:share_client/share_client.dart';
import 'package:take_player_client/take_player_client.dart';
import 'package:takes_repository/src/known_pedals.dart';
import 'package:takes_repository/src/local_take.dart';
import 'package:takes_repository/src/pedals_refused_exception.dart';
import 'package:takes_repository/src/remade_sounds.dart';
import 'package:takes_repository/src/take_download.dart';
import 'package:takes_repository/src/take_downloader.dart';
import 'package:takes_repository/src/take_listening.dart';
import 'package:takes_repository/src/take_pictures.dart';
import 'package:takes_repository/src/take_store.dart';

/// Keeps the takes on this device: gets their files from the console, plays
/// and trims them, and hands files to other apps.
///
/// What the console has is in the state of its repository, and a cubit joins
/// the two. A take that is here stays when the console deletes its own.
class TakesRepository {
  /// Creates a [TakesRepository].
  new({
    required this._link,
    required this._documents,
    required TakePlayer player,
    required this._sharing,
  }) : _listening = TakeListening(player);

  final ConsoleLinkClient _link;
  final DocumentStore _documents;
  final ShareClient _sharing;
  final TakeListening _listening;
  late final TakeStore _store = TakeStore(_documents);
  late final TakePictures _pictures = TakePictures(
    link: _link,
    documents: _documents,
  );
  late final TakeDownloader _downloader = TakeDownloader(
    link: _link,
    store: _store,
    pictures: _pictures,
  );
  late final RemadeSounds _remade = RemadeSounds(link: _link, store: _store);

  /// The takes this device knows, and again after each change.
  Stream<List<LocalTake>> get local => _store.takes;

  /// The download now, or null without one, and again as it goes on. One that
  /// the app was closed in waits for [resume].
  Stream<TakeDownload?> get download => _downloader.download;

  /// How many bytes [get] still has to bring for [files] of a take. Null when
  /// the console does not say.
  Future<int?> bytesOf(
    String takeId, {
    required ConsoleAccess access,
    required TakeFiles files,
  }) async {
    final order = TakeOrder(takeId: takeId, name: '', at: null, files: files);
    try {
      final reply = await _link.takeFiles(access, takeId);
      final content = (await _store.record(takeId)).content;
      final wanted = order.of(reply.files, dry: content?.dry ?? const {});
      var bytes = 0;
      for (final file in wanted) {
        if (!await _store.has(takeId, file)) bytes += file.bytes;
      }
      return bytes;
    } on LinkException {
      return null;
    } on DocumentStoreException {
      return null;
    }
  }

  /// Gets [files] of a take, whole, in place of another download. What a
  /// download before left here is used. The take keeps the [name] and the time
  /// [at] that the console gives it now, for when there is no console.
  ///
  /// Of a take without stems, [TakeFiles.everyTrack] is only the mix, and so
  /// says its folder.
  ///
  /// It ends when they are in [local], or when nothing comes any more, and
  /// never fails: [download] says why.
  Future<void> get(
    String takeId, {
    required ConsoleAccess access,
    required TakeFiles files,
    required String name,
    required DateTime? at,
  }) => _downloader.get(
    TakeOrder(takeId: takeId, name: name, at: at, files: files),
    access,
  );

  /// Gets the dry stems of the looper track at [channel] of a take that is
  /// here, as [get] does: they have what it played while it was muted, without
  /// its pedals.
  Future<void> getDry(
    String takeId, {
    required ConsoleAccess access,
    required int channel,
  }) async {
    final folder = (await _store.take(takeId))?.folder;
    if (folder == null) return;
    await _downloader.get(
      TakeOrder(
        takeId: takeId,
        name: folder.name,
        at: folder.at,
        channel: channel,
      ),
      access,
    );
  }

  /// Whether every file that came of a take is still here, as long as it was.
  Future<bool> isWhole(String takeId) => _store.isWhole(takeId);

  /// Some file of a take is not whole any more. From now on only its mix is
  /// here, until [get] has brought every track again.
  Future<void> lacksTracks(String takeId) => _store.change(
    takeId,
    (record) => record.copyWith(content: record.content?.mixOnly),
  );

  /// Goes on with the download that waits, now that the console is there. It
  /// does nothing without one.
  Future<void> resume(ConsoleAccess access) => _downloader.resume(access);

  /// Ends the download. What came stays, for the next time.
  Future<void> stopDownload() => _downloader.stop();

  /// The picture of a take, each peak 0 to 255, from this device when it was
  /// here before and the mix is still the same. Null while the console gives
  /// none, or when it is not here and there is no [access] to a console.
  Future<Uint8List?> peaks(String takeId, {required ConsoleAccess? access}) =>
      _pictures.of(takeId, access: access);

  /// The pedals of each track of a take whose pedals can be changed, by its
  /// `BoardPlace.text`, with their texts in [language]. Null when the console
  /// cannot be asked, or does not have the take any more.
  Future<Map<String, TakeBoard>?> pedals(
    String takeId, {
    required ConsoleAccess access,
    required String language,
  }) async {
    try {
      final reply = await _link.takePedals(access, takeId, language: language);
      return reply.tracks;
    } on LinkException {
      return null;
    }
  }

  /// The board of [track] with the pedals of [chains], which has every chain of
  /// the board. What to give [fetchRemade] to hear them is in it. Null when the
  /// console cannot be asked now. The take stays as it is.
  ///
  /// Throws: a [PedalsRefusedException] when the console does not do it.
  Future<TakeBoard?> changePedals(
    String takeId, {
    required ConsoleAccess access,
    required String track,
    required Map<String, List<TakePedal>> chains,
    required String language,
  }) async {
    try {
      return await _link.setTakePedals(
        access,
        takeId,
        track: track,
        ask: PedalsAsk(chains),
        language: language,
      );
    } on NotFound {
      throw const PedalsRefusedException();
    } on BadReply {
      throw const PedalsRefusedException();
    } on LinkException {
      return null;
    }
  }

  /// What [keepPedals] kept of a take. Nothing is in it when it kept none.
  Future<KnownPedals> knownPedals(String takeId) async {
    try {
      final json = await _documents.read(_pedalsOf(takeId));
      return json == null ? const KnownPedals() : KnownPedals.fromJson(json);
    } on DocumentStoreException {
      return const KnownPedals();
    } on CompanionFormatException {
      return const KnownPedals();
    }
  }

  /// Keeps what the console said of the pedals of a take, to show them without
  /// it. When it cannot be written, they show with the console only.
  Future<void> keepPedals(String takeId, KnownPedals pedals) async {
    try {
      await _documents.write(_pedalsOf(takeId), pedals.toJson());
    } on DocumentStoreException {
      // The console says them again.
    }
  }

  static String _pedalsOf(String takeId) => 'pedals-${TakeStore.safe(takeId)}';

  /// Brings the remade sound [name] of [track], one of [RemadeNames], to a take
  /// that is here, while somebody listens to it. The piece that has [frame] of
  /// the take comes first, then those after it, then those before.
  ///
  /// Without [access] it says only whether all of it is here. Several can run:
  /// their pieces take turns.
  RemadeFetch fetchRemade(
    String takeId, {
    required ConsoleAccess? access,
    required String track,
    required String name,
    required int frame,
  }) => RemadeFetch(
    _remade,
    takeId: takeId,
    access: access,
    track: track,
    name: name,
    frame: frame,
  );

  /// Removes the remade sounds of a take, of every track, but for those in
  /// [names].
  Future<void> keepRemade(String takeId, Set<String> names) =>
      _remade.keep(takeId, names);

  /// Plays a take that is here, trimmed and balanced, from [from] in its trim.
  /// It is balanced only with every track here.
  ///
  /// Throws: a [TakePlayerException] when it cannot be played.
  Future<void> listen(String takeId, {Duration from = Duration.zero}) async {
    final take = await _store.take(takeId);
    if (take != null) await _listening.start(take, from: from);
  }

  /// Stops playing. The player goes on from the last [position].
  Future<void> pause() => _listening.stop();

  /// What is heard now, in the trim, and null once nothing plays any more: at
  /// the end of the take too.
  Stream<Duration?> get position => _listening.position;

  /// Plays and sends only [stretch] of a take from now on. It stops the take
  /// when it plays.
  Future<void> setTrim(String takeId, TakeStretch stretch) async {
    if (_listening.playing == takeId) await _listening.stop();
    await _store.change(takeId, (record) => record.copyWith(trim: stretch));
  }

  /// Makes each track and input of a take as loud as [balance] says, also while
  /// it plays.
  Future<void> setBalance(String takeId, TakeBalance balance) => Future.wait([
    _store.change(takeId, (record) => record.copyWith(balance: balance)),
    if (_listening.playing == takeId) _listening.balance(balance),
  ]);

  /// Gives a take the player's star or takes it away, on this device only.
  Future<void> setKept(String takeId, {required bool kept}) =>
      _store.change(takeId, (record) => record.copyWith(kept: kept));

  /// The path of the folder for the files that are made of a take to [share].
  /// It is empty: what was sent before is only a copy, and takes room.
  ///
  /// Throws: a [FileSystemException] when the folder cannot be emptied.
  Future<String> sendFolder() async {
    final path = await _documents.folder('send');
    await for (final entry in Directory(path).list()) {
      await entry.delete(recursive: true);
    }
    return path;
  }

  /// Hands the files at [paths] to another app.
  ///
  /// Throws: a [ShareException] when the share sheet cannot be shown.
  Future<void> share(List<String> paths) => _sharing.share(paths);
}
