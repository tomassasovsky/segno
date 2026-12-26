import 'dart:convert';
import 'dart:io';

import 'package:document_store_client/src/document_store.dart';
import 'package:path_provider/path_provider.dart';

/// The [DocumentStore] in the app support folder.
class FileDocumentStore implements DocumentStore {
  /// Creates a [FileDocumentStore]. Everything is in the folder it is given.
  new({this._root = getApplicationSupportDirectory});

  final Future<Directory> Function() _root;

  /// The last thing that happens to each document. The next one waits for it:
  /// two writes at once would mix.
  final Map<String, Future<void>> _last = {};

  @override
  Future<Map<String, Object?>?> read(String name) =>
      _inTurn(name, (path) async {
        try {
          final text = await File('$path.json').readAsString();
          return switch (jsonDecode(text)) {
            final Map<String, Object?> json => json,
            _ => throw const FormatException('Not an object'),
          };
        } on PathNotFoundException {
          return null;
        }
      });

  @override
  Future<void> write(String name, Map<String, Object?> json) {
    // Now, before the caller changes it.
    final text = jsonEncode(json);
    return _inTurn(name, (path) async {
      final part = File('$path.json.part');
      await part.parent.create(recursive: true);
      await part.writeAsString(text, flush: true);
      await part.rename('$path.json');
    });
  }

  @override
  Future<void> setAside(String name) => _inTurn(name, (path) async {
    final when = DateTime.now().microsecondsSinceEpoch;
    try {
      await File('$path.json').rename('$path.broken-$when.json');
    } on PathNotFoundException {
      return;
    }
  });

  @override
  Future<String> folder(String name) => _orThrow(name, () async {
    final root = await _root();
    final folder = Directory('${root.path}/$name');
    await folder.create(recursive: true);
    return folder.path;
  });

  /// Does [action] with the document [name], after what was asked before. It
  /// gets the document's path without an ending.
  Future<T> _inTurn<T>(String name, Future<T> Function(String path) action) {
    final before = _last[name] ?? Future<void>.value();
    final result = before.then(
      (_) => _orThrow(name, () async {
        final root = await _root();
        return await action('${root.path}/documents/$name');
      }),
    );
    _last[name] = result.then<void>((_) {}, onError: (_) {});
    return result;
  }

  static Future<T> _orThrow<T>(String name, Future<T> Function() action) async {
    try {
      return await action();
    } on Exception {
      throw DocumentStoreException(name);
    }
  }
}
