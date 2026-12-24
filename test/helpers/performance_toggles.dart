import 'dart:async';

import 'package:segno/control/control.dart';
import 'package:segno/performance/performance.dart';

/// Hands each request [control] publishes to [recorder], as the app's own
/// listener does, for tests that pump no `App`.
StreamSubscription<ControlState> answerPerformanceToggles(
  ControlCubit control,
  PerformanceRecorderCubit recorder,
) {
  var answered = control.state.performanceToggleRequest;
  return control.stream.listen((state) {
    if (state.performanceToggleRequest == answered) return;
    answered = state.performanceToggleRequest;
    control.answerPerformanceToggle(answered, recorder.toggleArm());
  });
}
