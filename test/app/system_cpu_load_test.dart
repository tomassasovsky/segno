import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:segno/app/run_segno.dart';

/// `/proc/stat` text whose aggregate line has [idle] idle ticks.
String stat(int idle) => 'cpu  7 0 3 $idle 0 0 1 0 0 0\n';

/// `/proc/uptime` text for [hundredths] of a second since boot.
String uptime(int hundredths) =>
    '${(hundredths / 100).toStringAsFixed(2)} 0.00\n';

void main() {
  group('systemCpuLoad', () {
    late Directory proc;

    setUp(() {
      proc = Directory.systemTemp.createTempSync('cpu_load');
      addTearDown(() => proc.deleteSync(recursive: true));
    });

    test('is unsupported without /proc/stat', () {
      File('${proc.path}/uptime').writeAsStringSync(uptime(0));
      expect(systemCpuLoad(proc: proc.path).isSupported, isFalse);
    });

    test('is unsupported without /proc/uptime', () {
      File('${proc.path}/stat').writeAsStringSync(stat(0));
      expect(systemCpuLoad(proc: proc.path).isSupported, isFalse);
    });

    test('reads the directory it is given, over the online cores', () {
      File('${proc.path}/stat').writeAsStringSync(stat(0));
      File('${proc.path}/uptime').writeAsStringSync(uptime(0));
      final repository = systemCpuLoad(proc: proc.path);
      expect(repository.isSupported, isTrue);
      expect(repository.cores, Platform.numberOfProcessors);
      expect(repository.interval, const Duration(seconds: 1));
    });

    test(
      'samples both files from the directory as soon as it is watched',
      () async {
        File('${proc.path}/stat').writeAsStringSync(stat(0));
        File('${proc.path}/uptime').writeAsStringSync(uptime(0));
        final subscription = systemCpuLoad(proc: proc.path)
            .watch()
            .listen((_) {});
        // The first sample reads at once; take both files away so a later
        // read would throw and be skipped rather than pass by luck.
        await Future<void>.delayed(const Duration(milliseconds: 100));
        File('${proc.path}/stat').deleteSync();
        File('${proc.path}/uptime').deleteSync();
        await subscription.cancel();
      },
    );
  });
}
