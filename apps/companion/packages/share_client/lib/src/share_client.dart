/// Hands files to other apps, through the system's share sheet.
abstract interface class ShareClient {
  /// Shows the share sheet with the files at [paths]. It completes when the
  /// sheet is gone, also when the player chose nothing.
  ///
  /// Throws: a [ShareException] when the sheet cannot be shown.
  Future<void> share(List<String> paths);
}

/// The share sheet could not be shown.
class ShareException implements Exception {
  /// Creates a [ShareException].
  const new();

  @override
  String toString() => 'ShareException';
}
