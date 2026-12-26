import 'dart:io';

import 'package:companion/app/app_version.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the app tells the console the version of its pubspec', () {
    final version = RegExp(
      r'^version: ([\d.]+)',
      multiLine: true,
    ).firstMatch(File('pubspec.yaml').readAsStringSync())?.group(1);

    expect(kAppVersion, version);
  });
}
