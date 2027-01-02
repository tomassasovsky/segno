import 'package:local_storage_client/testing.dart';

/// A disk that fills up, and that takes a number once [ready].
class FullDisk extends FakeKeyValueStore {
  bool full = false;
  Future<void> ready = Future.value();

  void _write() {
    if (full) throw StateError('no space');
  }

  @override
  Future<void> setString(String key, String value) async {
    _write();
    await super.setString(key, value);
  }

  @override
  Future<void> setBool(String key, {required bool value}) async {
    _write();
    await super.setBool(key, value: value);
  }

  @override
  Future<void> setInt(String key, int value) async {
    _write();
    await ready;
    await super.setInt(key, value);
  }
}
