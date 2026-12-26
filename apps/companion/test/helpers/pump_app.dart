import 'package:companion/l10n/l10n.dart';
import 'package:companion/theme/companion_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

extension PumpApp on WidgetTester {
  Future<void> pumpApp(Widget widget, {Locale? locale}) => pumpWidget(
    MaterialApp(
      theme: companionTheme,
      locale: locale,
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Material(child: widget),
    ),
  );

  /// Gives the app a screen of [size] logical pixels until the test ends.
  void useScreen(Size size) {
    view
      ..devicePixelRatio = 1
      ..physicalSize = size;
    addTearDown(view.reset);
  }
}
