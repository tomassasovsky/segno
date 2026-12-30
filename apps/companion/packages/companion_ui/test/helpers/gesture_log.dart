import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// Owns a value the way a page does, and writes down each call.
class GestureLog extends ChangeNotifier {
  new(this.value);

  /// Where the control is.
  double value;

  /// Whether the value follows the finger. The console may refuse.
  bool follows = true;

  /// Whether the control can be turned.
  bool enabled = true;

  /// `start`, each value, and `end`.
  final List<Object> calls = [];

  /// How many whole gestures there were.
  int get gestures => calls.where((call) => call == 'start').length;

  /// The values that were told.
  List<double> get values => calls.whereType<double>().toList();

  void start() => calls.add('start');

  void end() => calls.add('end');

  ValueChanged<double>? get changed => enabled
      ? (to) {
          calls.add(to);
          if (follows) set(to);
        }
      : null;

  void set(double to) {
    value = to;
    notifyListeners();
  }

  void enable({required bool on}) {
    enabled = on;
    notifyListeners();
  }
}

/// A plain control of 100 by 200, so that a finger's way is easy to count.
class const TestDrag({
  required final GestureLog log,
  required final String label,
  final Axis axis = Axis.vertical,
  final double? resetValue,
  final int? steps,
  final bool isFinerBeside = false,
  final String Function(double value)? textAt,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: log,
    builder: (context, _) => CompanionDrag(
      axis: axis,
      value: log.value,
      label: label,
      text: 'at ${(log.value * 100).round()}',
      textAt: textAt,
      onStart: log.start,
      onChanged: log.changed,
      onEnd: log.end,
      resetValue: resetValue,
      steps: steps,
      isFinerBeside: isFinerBeside,
      builder: (context, {required held}) => SizedBox(
        width: 100,
        height: 200,
        child: Text(held ? 'held' : 'free'),
      ),
    ),
  );
}

extension DragFarBeside on WidgetTester {
  /// Drags 40 along [axis], up or to the right, while the finger is [far]
  /// beside where it began. At 130 a control turns half as much.
  Future<void> dragFarBeside(
    Finder control,
    Axis axis, {
    double far = 130,
  }) async {
    final finger = await startGesture(getCenter(control));
    final (start, beside, way) = axis == Axis.vertical
        ? (const Offset(0, -5), Offset(far, 0), const Offset(0, -40))
        : (const Offset(5, 0), Offset(0, far), const Offset(40, 0));
    await finger.moveBy(start);
    await finger.moveBy(beside);
    await finger.moveBy(way);
    await finger.up();
    await pump();
  }
}
