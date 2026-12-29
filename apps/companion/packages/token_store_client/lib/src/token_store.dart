/// Keeps one token for each paired console, and this install's own id, where
/// no other app can read them.
///
/// All of it throws a [TokenStoreException] when the system does not take or
/// give back a secret now. It can be there all the same.
abstract interface class TokenStore {
  /// The token of [consoleId], or null when this device is not paired with it.
  /// One that the system gave up, on a restored device, is null too: the player
  /// pairs again.
  Future<String?> read(String consoleId);

  /// Keeps [token] for [consoleId], in place of an older one.
  Future<void> write(String consoleId, String token);

  /// Forgets the token of [consoleId].
  Future<void> delete(String consoleId);

  /// The id of this install, made the first time. A console knows by it that a
  /// device pairs again.
  Future<String> installId();
}

/// The system did not take or give back a secret.
class TokenStoreException implements Exception {
  /// Creates a [TokenStoreException].
  const new();

  @override
  String toString() => 'TokenStoreException';
}
