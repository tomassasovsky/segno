import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// gen-l10n shows the English text for a string another language lacks, and
/// reports nothing.
void main() {
  List<String> keys(String language) => [
    for (final key in (jsonDecode(
      File('lib/l10n/arb/app_$language.arb').readAsStringSync(),
    ) as Map<String, dynamic>).keys)
      // `@@mix` opens the block of a feature; `@tabMix` describes a string.
      if (key.startsWith('@@') || !key.startsWith('@')) key,
  ];

  test('Spanish has every string, in the same blocks and order as English', () {
    expect(keys('es'), keys('en'));
  });
}
