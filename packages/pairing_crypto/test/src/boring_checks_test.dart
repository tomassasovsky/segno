import 'dart:ffi';

import 'package:boring/boring.dart';
import 'package:pairing_crypto/src/boring_checks.dart';
import 'package:test/test.dart';

void main() {
  group('check', () {
    test('returns when the call succeeded', () {
      expect(() => check(1), returnsNormally);
    });

    test('throws a $StateError when the call failed', () {
      expect(() => check(0), throwsStateError);
    });
  });

  group('checked', () {
    test('returns the pointer that BoringSSL gave', () {
      final digest = EVP_sha256();

      expect(checked(digest), digest);
    });

    test('throws a $StateError when BoringSSL gave none', () {
      expect(() => checked(nullptr), throwsStateError);
    });
  });
}
