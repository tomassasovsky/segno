import 'dart:math' as math;

import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_zxing/scanner.dart';
import 'package:material_ui/material_ui.dart';

/// The picture of the camera, which reads QR codes. The camera is on while
/// this is on the screen, and at no other time.
class const CodeCamera({
  /// Whether a code is found.
  required final bool isFound,

  /// Called with what a code says, once while it stays in view.
  required final ValueChanged<String> onCode,
  super.key,
}) extends StatefulWidget {
  @override
  State<CodeCamera> createState() => _CodeCameraState();
}

class _CodeCameraState extends State<CodeCamera> {
  final ScannerController _camera = ScannerController(
    formats: const {BarcodeFormat.qrCode},
    // A code beside the corners is read too.
    scanWindow: const ScanWindow.full(),
  );

  @override
  void dispose() {
    _camera.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(context.scale(24)),
    child: ColoredBox(
      color: context.colors.card,
      child: BarcodeScanner(
        controller: _camera,
        onDetect: (capture) => widget.onCode(capture.barcode.text),
        tapToFocus: false,
        pinchToZoom: false,
        overlayBuilder: (_, _) => _Aim(isFound: widget.isFound),
        placeholderBuilder: (_) => const SizedBox.expand(),
        errorBuilder: (_, error) => _NoPicture(error: error),
      ),
    ),
  );
}

/// The corners to hold the code between, and what to do.
class const _Aim({required final bool isFound}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    return Stack(
      fit: StackFit.expand,
      children: [
        CustomPaint(
          painter: _CornersPainter(
            color: isFound ? colors.on : Colors.white,
            scale: scale,
          ),
        ),
        Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: EdgeInsets.all(scale(20)),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: const Color(0xD90A0A0C),
                borderRadius: BorderRadius.circular(context.spacing.pill),
              ),
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: scale(20),
                  vertical: scale(12),
                ),
                child: Text(
                  context.l10n.connectAim,
                  textAlign: TextAlign.center,
                  style: context.type.button.copyWith(color: colors.ink),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class const _CornersPainter({
  required final Color color,
  required final CompanionScale scale,
}) extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final side = math.min(scale(368), size.shortestSide * .62);
    final width = scale(5);
    final square = Rect.fromCenter(
      center: size.center(Offset.zero),
      width: side,
      height: side,
    ).deflate(width / 2);
    final arm = scale(48) - width / 2;
    final radius = scale(16) - width / 2;
    final corner = Path()
      ..moveTo(0, arm)
      ..lineTo(0, radius)
      ..arcToPoint(Offset(radius, 0), radius: Radius.circular(radius))
      ..lineTo(arm, 0);
    final line = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width;
    for (final (at, x, y) in [
      (square.topLeft, 1.0, 1.0),
      (square.topRight, -1.0, 1.0),
      (square.bottomLeft, 1.0, -1.0),
      (square.bottomRight, -1.0, -1.0),
    ]) {
      canvas
        ..save()
        ..translate(at.dx, at.dy)
        ..scale(x, y)
        ..drawPath(corner, line)
        ..restore();
    }
  }

  @override
  bool shouldRepaint(_CornersPainter oldDelegate) =>
      oldDelegate.color != color || oldDelegate.scale.factor != scale.factor;
}

/// Why there is no picture, and what to do.
class const _NoPicture({required final ScannerException error})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Center(
      child: SingleChildScrollView(
        padding: EdgeInsets.all(context.scale(24)),
        child: Semantics(
          liveRegion: true,
          child: Text(
            switch (error) {
              CameraPermissionException() => l10n.connectCameraForbidden,
              CameraNotFoundException() ||
              CameraUnsupportedException() => l10n.connectNoCamera,
              CameraInUseException() ||
              CameraFailureException() => l10n.connectCameraOff,
            },
            textAlign: TextAlign.center,
            style: context.type.label.copyWith(color: context.colors.label),
          ),
        ),
      ),
    );
  }
}
