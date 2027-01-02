import 'dart:convert';

import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('companionTheme', () {
    testWidgets('is dark, and has a face for each weight it writes in', (
      tester,
    ) async {
      final manifest = jsonDecode(
        await rootBundle.loadString('FontManifest.json'),
      ) as List<dynamic>;
      // Its own tests know the font without the package's name in front.
      final inter = manifest.cast<Map<String, dynamic>>().singleWhere(
        (entry) => entry['family'] == 'Inter',
      );
      final weights = {
        for (final font in inter['fonts'] as List<dynamic>)
          (font as Map<String, dynamic>)['weight'],
      };

      expect(companionTheme.brightness, Brightness.dark);
      final text = companionTheme.textTheme;
      for (final style in [
        text.headlineSmall!,
        text.bodyMedium!,
        text.labelLarge!,
        text.labelSmall!,
      ]) {
        expect(style.fontFamily, 'packages/companion_ui/Inter');
        expect(weights, contains(style.fontWeight!.value));
      }
    });

    testWidgets('is one and the same on a platform, and made for it', (
      tester,
    ) async {
      expect(companionTheme, same(companionTheme));
      expect(companionTheme.platform, defaultTargetPlatform);
    }, variant: const TargetPlatformVariant({.iOS, .android}));
  });
}
