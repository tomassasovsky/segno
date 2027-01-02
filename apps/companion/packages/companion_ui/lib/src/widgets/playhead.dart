import 'package:companion_ui/src/theme/companion_look.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// The white line that runs over a grid or a waveform with the music. It is as
/// large as what it runs over, and lets every touch through.
class Playhead extends StatelessWidget {
  /// Creates a [Playhead].
  const new({required this.position, super.key});

  /// Where it is, 0 to 1 from the left. Null hides it.
  final ValueListenable<double?> position;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: RepaintBoundary(
      child: CustomPaint(
        size: Size.infinite,
        painter: _PlayheadPainter(position, context.colors.ink),
      ),
    ),
  );
}

class _PlayheadPainter extends CustomPainter {
  new(this.position, this.color) : super(repaint: position);

  final ValueListenable<double?> position;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final at = position.value;
    if (at == null) return;
    canvas.drawRRect(
      RRect.fromLTRBR(
        at * size.width,
        0,
        at * size.width + 2,
        size.height,
        const Radius.circular(2),
      ),
      Paint()..color = color,
    );
  }

  @override
  bool shouldRepaint(_PlayheadPainter oldDelegate) =>
      position != oldDelegate.position || color != oldDelegate.color;
}
