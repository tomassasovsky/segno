import 'package:document_store_client/src/document_store.dart';

/// The [DocumentStore] in the app support folder.
class FileDocumentStore implements DocumentStore {
  /// Creates a [FileDocumentStore].
  new();

  // The files come with a later part of SEG-295. Until then there is no
  // document, and none can be made.
  @override
  Future<Map<String, Object?>?> read(String name) async => null;

  @override
  Future<void> write(String name, Map<String, Object?> json) =>
      Future.error(DocumentStoreException(name));

  @override
  Future<void> setAside(String name) =>
      Future.error(DocumentStoreException(name));

  @override
  Future<String> folder(String name) =>
      Future.error(DocumentStoreException(name));
}
