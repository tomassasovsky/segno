import 'dart:io';

import 'package:console_facts_client/console_facts_client.dart';
import 'package:test/test.dart';

void main() {
  group('readKernelBootId', () {
    late Directory dir;

    setUp(() => dir = Directory.systemTemp.createTempSync('boot-id-test'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('reads the id without its newline', () {
      final file = File('${dir.path}/boot_id')
        ..writeAsStringSync('5f0c1e2a-0000-4000-8000-000000000001\n');
      expect(
        readKernelBootId(path: file.path),
        '5f0c1e2a-0000-4000-8000-000000000001',
      );
    });

    test('is empty where the platform has no boot id', () {
      expect(readKernelBootId(path: '${dir.path}/missing'), isEmpty);
    });
  });
}
