import 'dart:io';

import 'package:console_facts_client/console_facts_client.dart';
import 'package:test/test.dart';

void main() {
  group('openCpuLoadReader', () {
    late Directory proc;

    setUp(() => proc = Directory.systemTemp.createTempSync('cpu_load'));
    tearDown(() => proc.deleteSync(recursive: true));

    test('reads nothing without /proc/stat', () {
      File('${proc.path}/uptime').writeAsStringSync('1.00 0.00\n');
      expect(openCpuLoadReader(proc: proc.path), isNull);
    });

    test('reads nothing without /proc/uptime', () {
      File('${proc.path}/stat').writeAsStringSync('cpu  7 0 3 1 0 0 1 0 0 0\n');
      expect(openCpuLoadReader(proc: proc.path), isNull);
    });

    test('reads each file by name, as it is when asked', () async {
      final stat = File('${proc.path}/stat')
        ..writeAsStringSync('cpu  7 0 3 1 0 0 1 0 0 0\n');
      File('${proc.path}/uptime').writeAsStringSync('1.00 0.00\n');
      final read = openCpuLoadReader(proc: proc.path)!;
      expect(await read('uptime'), '1.00 0.00\n');
      stat.writeAsStringSync('cpu  8 0 3 2 0 0 1 0 0 0\n');
      expect(await read('stat'), 'cpu  8 0 3 2 0 0 1 0 0 0\n');
    });
  });
}
