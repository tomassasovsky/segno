import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Pumps a widget as an app's home.
extension PumpApp on WidgetTester {
  /// Pumps [child] in a [MaterialApp].
  Future<void> pumpApp(Widget child) => pumpWidget(MaterialApp(home: child));
}
