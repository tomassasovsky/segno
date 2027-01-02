import 'dart:async';
import 'dart:io';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:document_store_client/document_store_client.dart';
import 'package:takes_repository/src/local_take.dart';
import 'package:takes_repository/src/take_record.dart';

/// Keeps what this device knows of its takes, in one document, and the folder
/// of each.
class TakeStore {
  /// Creates a [TakeStore].
  new(this._documents);

  static const _document = 'takes';

  final DocumentStore _documents;
  final StreamController<void> _changes = StreamController.broadcast(
    sync: true,
  );
  final Map<String, TakeRecord> _records = {};
  final Map<String, String> _paths = {};
  List<LocalTake> _takes = const [];
  Map<String, Object?>? _download;
  Future<void> _saved = Future.value();

  late final Future<void> _loaded = _load();

  /// The takes, and again after each change.
  Stream<List<LocalTake>> get takes => Stream.multi((listener) async {
    await _loaded;
    listener.add(_takes);
    final changes = _changes.stream.listen((_) => listener.add(_takes));
    listener.onCancel = changes.cancel;
  });

  /// What was said of the download that was not over, or null.
  Future<Map<String, Object?>?> get download async {
    await _loaded;
    return _download;
  }

  /// Keeps [json] of the download that goes on, or null when none does.
  Future<void> setDownload(Map<String, Object?>? json) async {
    await _loaded;
    _download = json;
    await _save();
  }

  /// What is known of the take [id].
  Future<TakeRecord> record(String id) async {
    await _loaded;
    return _records[id] ?? const TakeRecord();
  }

  /// Whether [file] of the take [id] is here whole. A file can go missing or be
  /// cut short after it came.
  Future<bool> has(String id, TakeFileInfo file) async {
    if ((await record(id)).files[file.name]?.etag != file.etag) return false;
    return _isWhole('${await folderOf(id)}/${file.name}', file.bytes);
  }

  /// Whether every file that came of the take [id] is still here whole.
  Future<bool> isWhole(String id) async {
    final files = (await record(id)).files;
    final path = _paths[id];
    return files.entries.every(
      (file) => path != null && _isWhole('$path/${file.key}', file.value.bytes),
    );
  }

  static bool _isWhole(String path, int bytes) {
    final stat = File(path).statSync();
    return stat.type == FileSystemEntityType.file && stat.size == bytes;
  }

  /// The take [id], or null when nothing is known of it.
  Future<LocalTake?> take(String id) async {
    await _loaded;
    return _takes.where((take) => take.id == id).firstOrNull;
  }

  /// Changes what is known of the take [id].
  Future<void> change(
    String id,
    TakeRecord Function(TakeRecord record) edit,
  ) async {
    await _loaded;
    TakeRecord changed() => edit(_records[id] ?? const TakeRecord());
    var record = changed();
    if (record.content != null && _paths[id] == null) {
      await _addPathOf(id);
      // Another change can have come meanwhile.
      record = changed();
    }
    _records[id] = record;
    _show();
    _changes.add(null);
    await _save();
  }

  /// The path of the folder of the take [id], which is made when it is not
  /// there.
  ///
  /// Throws: a [DocumentStoreException] when it cannot be made.
  Future<String> folderOf(String id) => _documents.folder('take-${safe(id)}');

  /// [id] with nothing in it that a folder cannot be called.
  static String safe(String id) => id.replaceAllMapped(
    RegExp('[^A-Za-z0-9-]'),
    (match) => '_${match[0]!.codeUnitAt(0).toRadixString(16)}_',
  );

  Future<void> _load() async {
    final Map<String, Object?>? json;
    try {
      json = await _documents.read(_document);
    } on DocumentStoreException {
      // The files are still there: a take that is asked for again is written
      // over them.
      await _setAside();
      return;
    }
    if (json?['takes'] case final Map<String, Object?> takes) {
      for (final MapEntry(key: id, :value) in takes.entries) {
        if (value is! Map<String, Object?>) continue;
        final record = _records[id] = TakeRecord.fromJson(value);
        try {
          if (record.content != null) await _addPathOf(id);
        } on DocumentStoreException {
          // The take is as good as not here, until the app starts again.
        }
      }
    }
    if (json?['download'] case final Map<String, Object?> download) {
      _download = download;
    }
    _show();
  }

  Future<void> _setAside() async {
    try {
      await _documents.setAside(_document);
    } on DocumentStoreException {
      // Then the next change writes over what nobody can read.
    }
  }

  Future<void> _addPathOf(String id) async => _paths[id] ??= await folderOf(id);

  void _show() => _takes = [
    for (final MapEntry(key: id, value: record) in _records.entries)
      if (record.isKnown) record.toTake(id, path: _paths[id]),
  ];

  // One after the other, so that the newest is the last. One that fails, on a
  // full device, is made up for by the next: everything is in each.
  Future<void> _save() => _saved = _saved.then((_) async {
    try {
      await _documents.write(_document, {
        'takes': {
          for (final MapEntry(key: id, value: record) in _records.entries)
            id: record.toJson(),
        },
        'download': ?_download,
      });
    } on DocumentStoreException {
      return;
    }
  });
}
