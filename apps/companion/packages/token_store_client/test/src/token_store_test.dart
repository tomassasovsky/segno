import 'package:flutter_test/flutter_test.dart';
import 'package:token_store_client/testing.dart';
import 'package:token_store_client/token_store_client.dart';

void main() {
  group(SecureTokenStore, () {
    test('takes nothing for now, so no console is paired', () async {
      final store = SecureTokenStore();

      expect(await store.read('console-1'), isNull);
      for (final call in [
        () => store.write('console-1', 'secret-token'),
        () => store.delete('console-1'),
        store.installId,
      ]) {
        await expectLater(call(), throwsA(isA<TokenStoreException>()));
      }
    });
  });

  group(TokenStoreException, () {
    test('prints no secret', () {
      expect('${const TokenStoreException()}', 'TokenStoreException');
    });
  });

  group(FakeTokenStore, () {
    test('keeps one token for each console until it is deleted', () async {
      final store = FakeTokenStore(tokens: const {'console-1': 'old'});

      await store.write('console-1', 'new');
      await store.write('console-2', 'other');
      expect(await store.read('console-1'), 'new');
      await store.delete('console-1');

      expect(await store.read('console-1'), isNull);
      expect(await store.read('console-2'), 'other');
      expect(await store.installId(), await store.installId());
    });
  });
}
