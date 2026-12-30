import 'dart:async';
import 'dart:ui';

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

/// Has Dart put off clearing its memory from a touch until what the touch set
/// moving is at rest (SEG-251).
///
/// A full clearing keeps two processors reading memory for some 50 ms. On the
/// console the GPU reads the same memory, and a frame it draws in 5 ms takes it
/// up to 15 then: the movement stops for a moment. Dart starts one when
/// it finds a little spare time, which is between two frames of a movement as
/// often as not.
class MotionFirst extends StatefulWidget {
  /// Creates a [MotionFirst].
  const new({required this.child, super.key});

  /// The app.
  final Widget child;

  /// How long after the last touch everything is at rest.
  static const rest = Duration(milliseconds: 1200);

  @override
  State<MotionFirst> createState() => _MotionFirstState();
}

class _MotionFirstState extends State<MotionFirst> {
  PerformanceModeRequestHandle? _request;
  Timer? _rests;

  @override
  void initState() {
    super.initState();
    GestureBinding.instance.pointerRouter.addGlobalRoute(_touched);
  }

  @override
  void dispose() {
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_touched);
    _rests?.cancel();
    _request?.dispose();
    super.dispose();
  }

  void _touched(PointerEvent event) {
    // A drag goes on touching. A mouse that only passes does not touch.
    if (event is PointerHoverEvent) return;
    _rests?.cancel();
    _rests = Timer(MotionFirst.rest, () {
      _request?.dispose();
      _request = null;
    });
    if (_request != null) return;
    // The request keeps the end of a page's own from ending this one. The
    // framework only counts it, so the engine is told as well.
    const mode = DartPerformanceMode.latency;
    _request = SchedulerBinding.instance.requestPerformanceMode(mode);
    if (_request != null) {
      PlatformDispatcher.instance.requestDartPerformanceMode(mode);
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
