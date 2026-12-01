import 'package:flutter_test/flutter_test.dart';
import 'package:local_storage_client/testing.dart';

void main() {
  test('stores each type and removes it', () async {
    final store = FakeKeyValueStore();

    expect(await store.getInt('n'), isNull);
    await store.setInt('n', 480);
    expect(await store.getInt('n'), 480);

    await store.setString('s', 'Scarlett');
    expect(await store.getString('s'), 'Scarlett');

    await store.setBool('b', value: true);
    expect(await store.getBool('b'), isTrue);

    await store.setDouble('d', 1.5);
    expect(await store.getDouble('d'), 1.5);

    await store.remove('n');
    expect(await store.getInt('n'), isNull);

    await store.clear();
    expect(await store.getString('s'), isNull);
    expect(store.values, isEmpty);
  });

  test('reading a stored string as an int throws', () async {
    final store = FakeKeyValueStore()..values['n'] = 'broken';
    expect(store.getInt('n'), throwsA(isA<TypeError>()));
  });
}
