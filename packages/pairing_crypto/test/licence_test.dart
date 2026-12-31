import 'dart:io';
import 'dart:isolate';

import 'package:test/test.dart';

void main() {
  test(
    'shows the licence of BoringSSL as this version of boring has it',
    () async {
      final boring = await Isolate.resolvePackageUri(
        Uri.parse('package:boring/boring.dart'),
      );
      final theirs = File.fromUri(
        boring!.resolve('../third_party/boringssl/LICENSE'),
      ).readAsStringSync();

      expect(
        File('third_party/boringssl/LICENSE').readAsStringSync(),
        'boringssl\n\n$theirs',
      );
    },
  );
}
