import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:segno/logging/app_log.dart';
import 'package:segno/visualizer/screen_link.dart';

/// Writes [png] as [screen]'s capture taken at [at], and returns where it
/// landed. The composition root passes the screen capture client's writer.
typedef SaveScreenCapture = Future<String> Function({
  required String screen,
  required DateTime at,
  required List<int> png,
});

/// Draws [child] inside a repaint boundary and, on each of [requests], saves
/// what the boundary last painted as [screen]'s PNG through [save].
///
/// The capture is the frame Flutter rendered through the engine's active
/// renderer (Impeller or Skia), at the view's device pixel ratio, so it shows
/// renderer faults such as missing glyphs. It is not the display's scanout.
class ScreenCapture extends StatefulWidget {
  /// Creates a [ScreenCapture] around [child].
  const new({
    required this.screen,
    required this.requests,
    required this.save,
    required this.child,
    super.key,
  });

  /// The screen this engine draws, which names its captures.
  final SegnoScreen screen;

  /// Each event asks for one capture.
  final Stream<void> requests;

  /// Writes each capture.
  final SaveScreenCapture save;

  /// The screen's root widget.
  final Widget child;

  @override
  State<ScreenCapture> createState() => _ScreenCaptureState();
}

class _ScreenCaptureState extends State<ScreenCapture> {
  final GlobalKey _boundary = GlobalKey();
  StreamSubscription<void>? _requests;
  Future<void> _pending = Future<void>.value();

  @override
  void initState() {
    super.initState();
    _listen();
  }

  @override
  void didUpdateWidget(ScreenCapture oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.requests != widget.requests) {
      unawaited(_requests?.cancel());
      _listen();
    }
  }

  @override
  void dispose() {
    unawaited(_requests?.cancel());
    super.dispose();
  }

  void _listen() {
    // One capture at a time: the writer deletes the screen's leftover
    // `.part` files, which must not include one still being written.
    _requests = widget.requests.listen((_) {
      _pending = _pending.then((_) => _capture());
    });
  }

  Future<void> _capture() async {
    if (!mounted) return;
    final screen = widget.screen;
    final boundary = _boundary.currentContext?.findRenderObject();
    if (boundary is! RenderRepaintBoundary) {
      AppLog.warn('capture: ${screen.name} has no painted screen to capture');
      return;
    }
    final save = widget.save;
    final pixelRatio = View.of(context).devicePixelRatio;
    final at = DateTime.now();
    try {
      final image = await boundary.toImage(pixelRatio: pixelRatio);
      final ByteData? png;
      try {
        png = await image.toByteData(format: ui.ImageByteFormat.png);
      } finally {
        image.dispose();
      }
      if (png == null) throw StateError('the PNG encoder returned nothing');
      final path = await save(
        screen: screen.name,
        at: at,
        png: png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
      );
      AppLog.info('capture: ${screen.name} wrote $path');
    } on Object catch (error, stack) {
      AppLog.error(
        'capture: ${screen.name} failed',
        error: error,
        stack: stack,
      );
    }
  }

  @override
  Widget build(BuildContext context) =>
      RepaintBoundary(key: _boundary, child: widget.child);
}
