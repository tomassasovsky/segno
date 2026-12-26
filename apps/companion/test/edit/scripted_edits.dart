import 'dart:async';

import 'package:edit_repository/edit_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:takes_repository/takes_repository.dart';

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

  final List<TakeEdit> saved = [];
  final List<({TakeEdit edit, double from, EditLoop? loop, bool click})>
  played = [];
  final List<({TakeEdit edit, EditLoop? loop, bool click})> changed = [];
  int stops = 0;

  final StreamController<double?> _column = StreamController.broadcast(
    sync: true,
  );

  static EditPicture _loud(int track, {required bool dry}) =>
      const EditPicture(framesPerPeak: 1 << 30, peaks: [200]);

  /// The music is at [column], or over when null.
  void heardAt(double? column) => _column.add(column);

  @override
  Stream<double?> get column => _column.stream;

  @override
  Future<TakeEdit?> open(EditSource source) async {
    if (isUnreadable) throw EditDocumentException(source.takeId);
    return edit;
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
  }) async => pictureOf(track, dry: dry);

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
    heardAt(null);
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
  Future<void> stopDownload() async {
    stops++;
    downloads(null);
  }
}
