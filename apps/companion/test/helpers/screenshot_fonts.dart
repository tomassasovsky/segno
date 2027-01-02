import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Whether the screenshot suites render.
///
/// Their PNGs are for review against the drawing, not goldens to compare
/// with, so they run only when asked to write.
bool get rendersScreenshots => autoUpdateGoldenFiles;

/// Registers every font the pubspec bundles. The test harness knows only a
/// face of boxes until then.
Future<void> loadScreenshotFonts() async {
  final families = jsonDecode(
    await rootBundle.loadString('FontManifest.json'),
  ) as List<dynamic>;
  for (final entry in families.cast<Map<String, dynamic>>()) {
    final loader = FontLoader(entry['family'] as String);
    for (final font
        in (entry['fonts'] as List<dynamic>).cast<Map<String, dynamic>>()) {
      loader.addFont(rootBundle.load(font['asset'] as String));
    }
    await loader.load();
  }
}
