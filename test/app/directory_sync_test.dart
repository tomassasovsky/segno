import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:segno/app/directory_sync.dart';

void main() {
  test('flushes a directory and tolerates one that is gone', () {
    final dir = Directory.systemTemp.createTempSync('segno_sync');
    addTearDown(() => dir.deleteSync(recursive: true));

    expect(() => syncSessionDirectory(dir.path), returnsNormally);
    expect(() => syncSessionDirectory('${dir.path}/absent'), returnsNormally);
  });
}
