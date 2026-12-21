import 'package:flutter_test/flutter_test.dart';

/// Taps [finder] twice near its left end, away from any default a slider
/// resets to, the way a finger double taps.
Future<void> doubleTap(WidgetTester tester, Finder finder) async {
  final rect = tester.getRect(finder);
  final at = Offset(rect.left + rect.width * 0.1, rect.center.dy);
  await tester.tapAt(at);
  await tester.pump(const Duration(milliseconds: 100));
  await tester.tapAt(at);
  await tester.pumpAndSettle(const Duration(milliseconds: 400));
}
