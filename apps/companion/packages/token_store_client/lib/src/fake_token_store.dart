import 'package:token_store_client/src/token_store.dart';

/// A [TokenStore] in memory.
class FakeTokenStore implements TokenStore {
  /// Creates a [FakeTokenStore] that already has [tokens].
  new({Map<String, String> tokens = const {}}) : tokens = {...tokens};

  /// The token of each console.
  final Map<String, String> tokens;

  @override
  Future<String?> read(String consoleId) async => tokens[consoleId];

  @override
  Future<void> write(String consoleId, String token) async =>
      tokens[consoleId] = token;

  @override
  Future<void> delete(String consoleId) async => tokens.remove(consoleId);

  @override
  Future<String> installId() async => 'install-1';
}
