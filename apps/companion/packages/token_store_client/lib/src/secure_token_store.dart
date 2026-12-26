import 'package:token_store_client/src/token_store.dart';

/// The [TokenStore] in the Keychain or behind the Keystore, over
/// flutter_secure_storage.
class SecureTokenStore implements TokenStore {
  /// Creates a [SecureTokenStore].
  new();

  // The storage comes with a later part of SEG-295. Until then it takes
  // nothing.
  @override
  Future<String?> read(String consoleId) async => null;

  @override
  Future<void> write(String consoleId, String token) =>
      Future.error(const TokenStoreException());

  @override
  Future<void> delete(String consoleId) =>
      Future.error(const TokenStoreException());

  @override
  Future<String> installId() => Future.error(const TokenStoreException());
}
