import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:console_services_repository/console_services_repository.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:segno/appliance/cubit/screen_capture_cubit.dart';
import 'package:segno/logging/app_log.dart';
import 'package:segno/visualizer/segno_screen.dart';

/// Draws [child] inside a repaint boundary and, on each request for a
/// capture that [repository] reports, renders what the boundary last painted
/// as [screen]'s PNG and hands it to the [ScreenCaptureCubit] that writes it.
///
/// The capture is the frame Flutter rendered through the engine's active
/// renderer (Impeller or Skia), at the view's device pixel ratio, so it shows
/// renderer faults such as missing glyphs. It is not the display's scanout.
class ScreenCapture extends StatelessWidget {
  /// Creates a [ScreenCapture] around [child].
  const new({
    required this.screen,
    required this.repository,
    required this.child,
    super.key,
  });

  /// The screen this engine draws, which names its captures.
  final SegnoScreen screen;

  /// The console's services, which ask for captures and write them.
  final ConsoleServicesRepository repository;

  /// The screen's root widget.
  final Widget child;

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (_) => ScreenCaptureCubit(
      log: AppLog.sink,
      repository: repository,
      screen: screen,
    ),
    child: ScreenCaptureBoundary(screen: screen, child: child),
  );
}

/// The repaint boundary [ScreenCapture] renders from, under its
/// [ScreenCaptureCubit].
class ScreenCaptureBoundary extends StatefulWidget {
  /// Creates a [ScreenCaptureBoundary] around [child].
  const new({required this.screen, required this.child, super.key});

  /// The screen this engine draws.
  final SegnoScreen screen;

  /// The screen's root widget.
  final Widget child;

  @override
  State<ScreenCaptureBoundary> createState() => _ScreenCaptureBoundaryState();
}

class _ScreenCaptureBoundaryState extends State<ScreenCaptureBoundary> {
  final GlobalKey _boundary = GlobalKey();
  Future<void> _pending = Future<void>.value();

  Future<void> _capture() async {
    if (!mounted) return;
    final screen = widget.screen;
    final boundary = _boundary.currentContext?.findRenderObject();
    if (boundary is! RenderRepaintBoundary) {
      AppLog.warn('capture: ${screen.name} has no painted screen to capture');
      return;
    }
    final captures = context.read<ScreenCaptureCubit>();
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
      if (captures.isClosed) return;
      captures.save(
        at: at,
        png: png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
      );
    } on Object catch (error, stack) {
      AppLog.error(
        'capture: ${screen.name} failed',
        error: error,
        stack: stack,
      );
    }
  }

  @override
  Widget build(BuildContext context) => BlocListener<ScreenCaptureCubit, int>(
    // One render at a time, in the order they were asked for.
    listener: (context, _) => _pending = _pending.then((_) => _capture()),
    child: RepaintBoundary(key: _boundary, child: widget.child),
  );
}
