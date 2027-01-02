/// Keeps named JSON documents and named folders on this device.
///
/// A name is one the app chose: letters, digits, `-` and `_`.
abstract interface class DocumentStore {
  /// The document [name], or null when there is none.
  ///
  /// Throws: a [DocumentStoreException] when it is there and cannot be read.
  Future<Map<String, Object?>?> read(String name);

  /// Puts [json] in the document [name]. When that is cut short, the document
  /// is as it was before.
  ///
  /// Throws: a [DocumentStoreException] when it cannot be written.
  Future<void> write(String name, Map<String, Object?> json);

  /// Moves a document that cannot be read out of the way, so that it is not
  /// overwritten and [name] is free. It does nothing without one.
  ///
  /// Throws: a [DocumentStoreException] when it cannot be moved.
  Future<void> setAside(String name);

  /// The path of the folder [name], which is made when it is not there. The app
  /// keeps Android from backing it up. On iOS a backup of the device has it: to
  /// leave it out takes native code, which the app does not have.
  ///
  /// The path is another one after an update of the app on iOS, so nobody
  /// keeps it.
  ///
  /// Throws: a [DocumentStoreException] when it cannot be made.
  Future<String> folder(String name);
}

/// A document or a folder could not be read or written.
class DocumentStoreException implements Exception {
  /// Creates a [DocumentStoreException] about [name].
  const new(this.name);

  /// The document or the folder.
  final String name;

  @override
  String toString() => 'DocumentStoreException: $name';
}
