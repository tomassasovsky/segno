import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Android copies nothing of the app to another phone', () {
    const main = 'android/app/src/main';
    final manifest = File('$main/AndroidManifest.xml').readAsStringSync();
    expect(manifest, contains('android:allowBackup="false"'));
    expect(
      manifest,
      contains('android:dataExtractionRules="@xml/data_extraction_rules"'),
    );

    final rules = File('$main/res/xml/data_extraction_rules.xml')
        .readAsStringSync();
    expect(
      RegExp('<exclude domain="([a-z_]+)" path="."/>')
          .allMatches(rules.split('<device-transfer>').last)
          .map((match) => match.group(1)),
      unorderedEquals([
        for (final storage in ['', 'device_'])
          for (final domain in ['root', 'file', 'database', 'sharedpref'])
            '$storage$domain',
        'external',
      ]),
    );
  });
}
