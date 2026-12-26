import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Whether the screenshot suite renders. Its PNGs are for review against the
/// drawing, so it runs only when asked to write.
bool get rendersScreenshots => autoUpdateGoldenFiles;

/// Registers Inter. The theme asks for it by the package's name, which the
/// package's own tests do not know it by.
Future<void> loadInter() async {
  final loader = FontLoader('packages/companion_ui/Inter');
  for (final face in ['Medium', 'SemiBold', 'Bold']) {
    loader.addFont(rootBundle.load('assets/fonts/Inter-$face.ttf'));
  }
  await loader.load();
}
