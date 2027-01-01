import 'dart:async';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:takes_repository/takes_repository.dart';

import 'drawn_pedals.dart';

/// The app's edits as a test plays them. It has no files, and remembers what it
/// was asked.
class ScriptedEdits extends Fake implements EditRepository {
  new({this.edit, this.take, this.pictureOf = _loud});

  /// What was saved before.
  TakeEdit? edit;

  /// What the files of the take say. They say nothing when null.
  final EditTake? take;

  final EditPicture Function(int track, {required bool dry}) pictureOf;

  /// Whether the saved edit cannot be read.
  bool isUnreadable = false;

  /// Whether nothing can be written.
  bool isFull = false;

  /// Whether a file is missing.
  bool isMissingFile = false;

  /// What reading the saved edit, and a picture, wait for.
  Future<void> Function() onOpen = () async {};
  Future<void> Function() onPicture = () async {};

  /// How often the saved edit was read.
  int opens = 0;

  final List<TakeEdit> saved = [];
  final List<({TakeEdit edit, double from, EditLoop? loop, bool click})>
  played = [];
  final List<({TakeEdit edit, EditLoop? loop, bool click})> changed = [];
  int stops = 0;

  /// What [play] waits for, as it does for its files.
  Future<void>? opening;
  bool _plays = false;

  final StreamController<double?> _column = StreamController.broadcast(
    sync: true,
  );

  static EditPicture _loud(int track, {required bool dry}) =>
      const EditPicture(framesPerPeak: 1 << 30, peaks: [200]);

  /// The music is at [column], or over when null.
  void heardAt(double? column) => _column.add(column);

  @override
  Stream<double?> get column => _column.stream;

  /// How many pieces are here of each new sound, by its name. As the real one:
  /// all of the others are missing.
  final Map<String, Set<int>> here = {};
  int pieceChanges = 0;

  @override
  Future<List<MissingSound>> missingSounds(TakeEdit edit) async => [
    for (final (index, EditTrack(:pedals)) in edit.tracks.indexed)
      if (pedals != null)
        for (final name in [
          pedals.sound?.played,
          if (edit.needsUnmuted(index)) pedals.sound?.unmuted,
        ])
          if ({
                for (var piece = 0; piece < edit.pieceCount; piece++)
                  if (!(here[name]?.contains(piece) ?? false)) piece,
              }
              case final pieces when pieces.isNotEmpty)
            MissingSound(track: index, name: name, pieces: pieces),
  ];

  @override
  Future<Map<String, Set<String>>> soundNames(TakeEdit edit) async => {
    for (final EditTrack(:place, :pedals) in edit.tracks)
      if (pedals?.sound case final sound?)
        place!: {sound.played, sound.unmuted},
  };

  @override
  Future<void> piecesChanged() async => pieceChanges++;

  @override
  Future<TakeEdit?> open(EditSource source) async {
    opens++;
    if (isUnreadable) throw EditDocumentException(source.takeId);
    // What is saved while it reads comes too late.
    final read = edit;
    await onOpen();
    return read;
  }

  @override
  Future<EditTake> read(EditSource source) async =>
      take ?? (throw EditSourceException(source.folder));

  @override
  Future<void> save(TakeEdit edit) async {
    if (isFull) throw EditDocumentException(edit.source.takeId);
    saved.add(edit);
  }

  @override
  Future<EditPicture> picture(
    TakeEdit edit, {
    required int track,
    bool dry = false,
  }) async {
    final picture = pictureOf(track, dry: dry);
    await onPicture();
    return picture;
  }

  @override
  Future<void> prepare(TakeEdit edit) async => _open(edit);

  @override
  Future<void> play(
    TakeEdit edit, {
    required double fromColumn,
    EditLoop? loop,
    bool click = false,
  }) async {
    _open(edit);
    if (opening case final opening?) await opening;
    _plays = true;
    played.add((edit: edit, from: fromColumn, loop: loop, click: click));
  }

  @override
  Future<void> change(
    TakeEdit edit, {
    EditLoop? loop,
    bool click = false,
  }) async {
    _open(edit);
    changed.add((edit: edit, loop: loop, click: click));
  }

  @override
  Future<void> stop() async {
    stops++;
    // As the real one: it says nothing when nothing played yet.
    if (_plays) heardAt(null);
    _plays = false;
  }

  void _open(TakeEdit edit) {
    if (isMissingFile) throw EditSourceException(edit.source.folder);
  }
}

/// The takes on this device as a test has them.
class ScriptedTakes extends Fake implements TakesRepository {
  new([this._takes = const []]);

  List<LocalTake> _takes;
  TakeDownload? _download;

  /// The channels whose dry stems were asked for.
  final List<int> asked = [];

  /// Whether every file is as it came.
  bool areWhole = true;

  /// The takes whose tracks are to be got again.
  final List<String> lacking = [];
  int pauses = 0;
  int stops = 0;

  final StreamController<void> _changes = StreamController.broadcast(
    sync: true,
  );

  void have(List<LocalTake> takes) {
    _takes = takes;
    _changes.add(null);
  }

  void downloads(TakeDownload? download) {
    _download = download;
    _changes.add(null);
  }

  Stream<T> _of<T>(T Function() value) => Stream.multi((listener) {
    listener.add(value());
    final changes = _changes.stream.listen((_) => listener.add(value()));
    listener.onCancel = changes.cancel;
  });

  @override
  Stream<List<LocalTake>> get local => _of(() => _takes);

  @override
  Stream<TakeDownload?> get download => _of(() => _download);

  @override
  Future<void> pause() async => pauses++;

  /// The boards that the console has of the take, or null when it does not
  /// have the take.
  Map<String, TakeBoard>? boards;

  /// What that answer waits for.
  Future<void> Function()? onPedals;

  /// What it says to other pedals. Null is that it cannot be asked.
  TakeBoard? Function(String track, Map<String, List<TakePedal>> chains)
  answer = answeredBoard;

  /// What its answer waits for.
  Future<void> Function()? onAsked;

  /// The pedals it was told, in order.
  final List<({String track, Map<String, List<TakePedal>> chains})> told = [];

  /// The sounds that were asked for, in order.
  final List<ScriptedRemade> fetches = [];

  /// The sounds that were kept when the take was opened.
  final List<Set<String>> kept = [];

  /// What this device knows of the pedals.
  KnownPedals known = const KnownPedals();

  @override
  Future<Map<String, TakeBoard>?> pedals(
    String takeId, {
    required ConsoleAccess access,
    required String language,
  }) async {
    final said = boards;
    await onPedals?.call();
    return said;
  }

  @override
  Future<TakeBoard?> changePedals(
    String takeId, {
    required ConsoleAccess access,
    required String track,
    required Map<String, List<TakePedal>> chains,
    required String language,
  }) async {
    told.add((track: track, chains: chains));
    await onAsked?.call();
    return answer(track, chains);
  }

  @override
  RemadeFetch fetchRemade(
    String takeId, {
    required ConsoleAccess? access,
    required String track,
    required String name,
    required int frame,
  }) {
    final fetch = ScriptedRemade(track: track, name: name, frame: frame);
    fetches.add(fetch);
    return fetch;
  }

  @override
  Future<void> keepRemade(String takeId, Set<String> names) async =>
      kept.add(names);

  @override
  Future<KnownPedals> knownPedals(String takeId) async => known;

  @override
  Future<void> keepPedals(String takeId, KnownPedals pedals) async =>
      known = pedals;

  @override
  Future<void> getDry(
    String takeId, {
    required ConsoleAccess access,
    required int channel,
  }) async {
    asked.add(channel);
    downloads(TakeDownload(takeId: takeId, files: null, bytes: 0, total: 100));
  }

  /// What was handed over to other apps.
  final List<String> shared = [];

  @override
  Future<String> sendFolder() async => '/send';

  @override
  Future<void> share(List<String> paths) async => shared.addAll(paths);

  @override
  Future<bool> isWhole(String takeId) async => areWhole;

  // As the real one: only the mix of it is here then.
  @override
  Future<void> lacksTracks(String takeId) async {
    lacking.add(takeId);
    have([
      for (final LocalTake(:id, :folder!) in _takes)
        LocalTake(
          id: id,
          folder: TakeFolder(
            path: folder.path,
            files: TakeFiles.mix,
            name: folder.name,
            at: folder.at,
            sampleRate: folder.sampleRate,
            frames: folder.frames,
            dry: folder.dry,
          ),
        ),
    ]);
  }

  @override
  Future<void> stopDownload() async {
    stops++;
    downloads(null);
  }
}

/// A new sound that comes as a test says.
class ScriptedRemade extends Fake implements RemadeFetch {
  new({required this.track, required this.name, required this.frame});

  final String track;
  final String name;

  @override
  int frame;

  /// Whether nobody waits for it any more.
  bool isStopped = false;

  late final StreamController<RemadeProgress> _progress = StreamController(
    sync: true,
    onCancel: () => isStopped = true,
  );

  @override
  Stream<RemadeProgress> get progress => _progress.stream;

  /// It is at [step] with [here] pieces of [total].
  void at(RemadeStep step, {int here = 0, int total = 13}) {
    _progress.add(RemadeProgress(step, here: here, total: total));
    if (step.isLast) unawaited(_progress.close());
  }
}
