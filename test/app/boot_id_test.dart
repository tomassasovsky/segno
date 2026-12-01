import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:segno/app/boot_id.dart';

void main() {
  test('reads the kernel boot id, or nothing where there is none', () {
    final id = readKernelBootId();
    if (File('/proc/sys/kernel/random/boot_id').existsSync()) {
      expect(id, matches(RegExp(r'^[0-9a-f-]+$')));
    } else {
      expect(id, isEmpty);
    }
  });
}
