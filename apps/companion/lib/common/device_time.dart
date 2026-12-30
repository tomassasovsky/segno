import 'dart:developer' show Timeline;

import 'package:flutter/widgets.dart';

/// This device's time, in µs, which the loops of the console are on too. A
/// widget that moves with a loop asks for it in each frame.
///
/// Nothing in the app provides another one. A test does, to say what time it
/// is.
class const DeviceTime({
  required final ValueGetter<int> now,
  required super.child,
  super.key,
}) extends InheritedWidget {
  static int _timelineNow() => Timeline.now;

  /// What tells the time at [context].
  static ValueGetter<int> of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DeviceTime>()?.now ??
      _timelineNow;

  @override
  bool updateShouldNotify(DeviceTime oldWidget) => now != oldWidget.now;
}
