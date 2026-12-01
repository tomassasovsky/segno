import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:segno/app/isolate_name_server_directory.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group(IsolateNameServerDirectory, () {
    const name = 'segno.test.directory';
    const directory = IsolateNameServerDirectory();

    test('publishing replaces a stale port under the same name', () {
      final stale = ReceivePort();
      final fresh = ReceivePort();
      addTearDown(stale.close);
      addTearDown(fresh.close);

      directory
        ..publish(name, stale.sendPort)
        ..publish(name, fresh.sendPort);

      expect(directory.lookup(name), fresh.sendPort);
    });
  });
}
