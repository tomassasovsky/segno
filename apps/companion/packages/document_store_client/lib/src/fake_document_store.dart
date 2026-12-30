import 'dart:convert';
import 'dart:io';

import 'package:document_store_client/src/document_store.dart';

/// A [DocumentStore] with its documents in memory.
class FakeDocumentStore implements DocumentStore {
  /// Creates a [FakeDocumentStore] whose folders are in [root], or in a
  /// temporary folder of its own.
  new({this._root});

  final String? _root;

  /// Where its folders are. They are made on the disk.
  late final String root =
      _root ?? Directory.systemTemp.createTempSync('documents').path;

  /// The text of each document. A test can put a broken one there.
  final Map<String, String> documents = {};

  /// The text of each document that was set aside.
  final Map<String, String> aside = {};

  @override
  Future<Map<String, Object?>?> read(String name) async {
    final text = documents[name];
    if (text == null) return null;
    try {
      return switch (jsonDecode(text)) {
        final Map<String, Object?> json => json,
        _ => throw const FormatException('Not an object'),
      };
    } on FormatException {
      throw DocumentStoreException(name);
    }
  }

  @override
  Future<void> write(String name, Map<String, Object?> json) async =>
      documents[name] = jsonEncode(json);

  @override
  Future<void> setAside(String name) async {
    if (documents.remove(name) case final text?) aside[name] = text;
  }

  // Without real waiting, which never ends in the fake time of a widget test.
  @override
  Future<String> folder(String name) async {
    final folder = Directory('$root/$name')..createSync(recursive: true);
    return folder.path;
  }
}
