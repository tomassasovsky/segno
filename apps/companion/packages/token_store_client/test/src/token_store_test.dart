import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:token_store_client/testing.dart';
import 'package:token_store_client/token_store_client.dart';

class _MockStorage extends Mock implements FlutterSecureStorage;

void main() {
  group(SecureTokenStore, () {
    late _MockStorage storage;
    late SecureTokenStore store;
    late Map<String, String> kept;

    setUp(() {
      storage = _MockStorage();
      store = SecureTokenStore(storage: storage);
      kept = {};
      when(() => storage.read(key: any(named: 'key')))
          .thenAnswer((call) async => kept[call.namedArguments[#key]]);
      when(
        () => storage.write(
          key: any(named: 'key'),
          value: any(named: 'value'),
        ),
      ).thenAnswer((call) async {
        kept[call.namedArguments[#key] as String] =
            call.namedArguments[#value] as String;
      });
      when(() => storage.delete(key: any(named: 'key')))
          .thenAnswer((call) async => kept.remove(call.namedArguments[#key]));
    });

    test('keeps one token for each console until it is deleted', () async {
      await store.write('1', 'old');
      await store.write('1', 'new');
      await store.write('2', 'other');
      expect(await store.read('1'), 'new');

      await store.delete('1');

      expect(await store.read('1'), isNull);
      expect(await store.read('2'), 'other');
    });

    test('says that the system cannot read now, and makes no other '
        'id', () async {
      final id = await store.installId();
      await store.write('1', 'token');
      when(() => storage.read(key: any(named: 'key')))
          .thenThrow(PlatformException(code: 'locked'));
      final again = SecureTokenStore(storage: storage);
      final refused = throwsA(isA<TokenStoreException>());

      await expectLater(again.read('1'), refused);
      await expectLater(again.installId(), refused);
      when(() => storage.read(key: any(named: 'key')))
          .thenAnswer((call) async => kept[call.namedArguments[#key]]);

      expect(await again.read('1'), 'token');
      expect(await again.installId(), id);
    });

    test('says that the system took nothing, and not what it was', () async {
      when(
        () => storage.write(
          key: any(named: 'key'),
          value: any(named: 'value'),
        ),
      ).thenThrow(PlatformException(code: 'full', message: 'secret-token'));
      when(() => storage.delete(key: any(named: 'key')))
          .thenThrow(PlatformException(code: 'locked'));

      for (final change in [
        () => store.write('1', 'secret-token'),
        () => store.delete('1'),
      ]) {
        await expectLater(
          change(),
          throwsA(
            isA<TokenStoreException>().having(
              (e) => '$e',
              'text',
              isNot(contains('secret-token')),
            ),
          ),
        );
      }
    });

    test('makes the id of the install once and keeps it', () async {
      final ids = await Future.wait([store.installId(), store.installId()]);

      expect(ids.toSet(), hasLength(1));
      expect(ids.first.length, greaterThan(20));
      expect(await SecureTokenStore(storage: storage).installId(), ids.first);
      kept.clear();
      expect(
        await SecureTokenStore(storage: storage).installId(),
        isNot(ids.first),
      );
    });

    test('tries again after an id could not be kept', () async {
      var full = true;
      when(
        () => storage.write(
          key: any(named: 'key'),
          value: any(named: 'value'),
        ),
      ).thenAnswer((_) async {
        if (full) throw PlatformException(code: 'full');
      });
      await expectLater(store.installId(), throwsA(isA<TokenStoreException>()));

      full = false;

      expect(await store.installId(), isNotEmpty);
    });

    testWidgets('keeps iOS secrets on the device and readable when locked', (
      tester,
    ) async {
      final calls = <MethodCall>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.it_nomads.com/flutter_secure_storage'),
        (call) async {
          calls.add(call);
          return null;
        },
      );

      await SecureTokenStore().write('1', 'token');

      final arguments = calls.single.arguments as Map<Object?, Object?>;
      expect(
        arguments['options'],
        containsPair('accessibility', 'first_unlock_this_device'),
      );
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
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
