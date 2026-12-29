import 'dart:convert';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:token_store_client/src/token_store.dart';

const String _installKey = 'install';

/// The [TokenStore] in the Keychain or behind the Keystore, over
/// flutter_secure_storage.
class SecureTokenStore implements TokenStore {
  /// Creates a [SecureTokenStore].
  new({
    this._storage = const FlutterSecureStorage(
      // It stays on this device, out of its backups, and can be read while the
      // screen is locked.
      iOptions: IOSOptions(accessibility: .first_unlock_this_device),
    ),
  });

  final FlutterSecureStorage _storage;
  Future<String>? _installId;

  static String _keyOf(String consoleId) => 'console-$consoleId';

  @override
  Future<String?> read(String consoleId) => _read(_keyOf(consoleId));

  @override
  Future<void> write(String consoleId, String token) =>
      _orThrow(() => _storage.write(key: _keyOf(consoleId), value: token));

  @override
  Future<void> delete(String consoleId) =>
      _orThrow(() => _storage.delete(key: _keyOf(consoleId)));

  // Asked twice at once, it still makes one id. A try that failed is not kept.
  @override
  Future<String> installId() async {
    try {
      return await (_installId ??= _findInstallId());
    } on TokenStoreException {
      _installId = null;
      rethrow;
    }
  }

  Future<String> _findInstallId() async {
    if (await _read(_installKey) case final id?) return id;
    final random = Random.secure();
    final id = base64Url.encode([
      for (var i = 0; i < 18; i++) random.nextInt(256),
    ]);
    await _orThrow(() => _storage.write(key: _installKey, value: id));
    return id;
  }

  // Null only when there is none. What a restored device has no key to is
  // deleted by the plugin itself, so an error here can be over the next time.
  Future<String?> _read(String key) => _orThrow(() => _storage.read(key: key));

  // The error of the system can hold what it was given, so it goes no further.
  static Future<T> _orThrow<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on Exception {
      throw const TokenStoreException();
    }
  }
}
