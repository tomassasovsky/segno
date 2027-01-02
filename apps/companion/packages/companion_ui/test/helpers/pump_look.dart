import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

extension PumpLook on WidgetTester {
  /// Shows [widget] in the app's look, at the scale of the screen, with room
  /// for messages above every page.
  Future<void> pumpLook(
    Widget widget, {
    double textScale = 1,
    bool screenReader = false,
    bool stillPictures = false,
  }) => pumpWidget(
    MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: companionTheme,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
          accessibleNavigation: screenReader,
          disableAnimations: stillPictures,
        ),
        child: CompanionScaled(
          child: CompanionGround(child: CompanionToasts(child: child!)),
        ),
      ),
      home: Scaffold(body: widget),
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
