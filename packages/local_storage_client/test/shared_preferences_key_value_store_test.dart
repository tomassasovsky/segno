import 'package:flutter_test/flutter_test.dart';
import 'package:local_storage_client/local_storage_client.dart';
import 'package:shared_preferences_platform_interface/in_memory_shared_preferences_async.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_async_platform_interface.dart';

void main() {
  setUp(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferencesAsyncPlatform.instance =
        InMemorySharedPreferencesAsync.empty();
  });

  test('persists, reads, and removes an int', () async {
    final store = SharedPreferencesKeyValueStore();

    expect(await store.getInt('offset'), isNull);

    await store.setInt('offset', 480);
    expect(await store.getInt('offset'), 480);

    await store.remove('offset');
    expect(await store.getInt('offset'), isNull);
  });

  test('persists a string, a bool and a double', () async {
    final store = SharedPreferencesKeyValueStore();

    await store.setString('device', 'Scarlett 2i2');
    await store.setBool('metronome_on', value: true);
    await store.setDouble('master_db', -6.5);

    expect(await store.getString('device'), 'Scarlett 2i2');
    expect(await store.getBool('metronome_on'), isTrue);
    expect(await store.getDouble('master_db'), -6.5);
  });

  test('clear removes every key', () async {
    final store = SharedPreferencesKeyValueStore();
    await store.setInt('offset', 480);
    await store.setString('device', 'Scarlett 2i2');

    await store.clear();

    expect(await store.getInt('offset'), isNull);
    expect(await store.getString('device'), isNull);
  });

  test('save and setAll set each type, and remove on null', () async {
    final store = SharedPreferencesKeyValueStore();
    await store.setInt('old', 1);

    await store.save({
      'offset': 480,
      'master_db': -6.5,
      'metronome_on': true,
      'device': 'Scarlett 2i2',
      'old': null,
    });
    await store.flush();

    expect(await store.getInt('offset'), 480);
    expect(await store.getDouble('master_db'), -6.5);
    expect(await store.getBool('metronome_on'), isTrue);
    expect(await store.getString('device'), 'Scarlett 2i2');
    expect(await store.getInt('old'), isNull);
    await expectLater(store.setAll({'list': <int>[]}), throwsArgumentError);
  });
}
