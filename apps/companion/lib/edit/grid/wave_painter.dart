import 'dart:math' as math;

import 'package:companion/edit/grid/edit_wave.dart';
import 'package:flutter/rendering.dart';

/// A square as bars around a middle line. There are none where it is silent.
class const WavePainter({
  /// Null as long as its picture is not there.
  required final EditWave? wave,
  required final Color color,

  /// From one bar to the next.
  final double step = 3.4,

  /// How wide a bar is.
  final double thickness = 2.1,
  final EdgeInsets padding = const EdgeInsets.fromLTRB(5, 5, 3, 5),
}) extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final wave = this.wave;
    if (wave == null) return;
    final area = padding.deflateRect(Offset.zero & size);
    final count = (area.width / step).floor();
    final paint = Paint()..color = color;
    for (var i = 0; i < count; i++) {
      final loudness = wave.loudnessIn(i / count, (i + 1) / count);
      if (loudness == 0) continue;
      final height = math.max<double>(
        2,
        math.min(1, loudness * 1.1) * area.height,
      );
      canvas.drawRect(
        Rect.fromLTWH(
          area.left + i * step,
          area.center.dy - height / 2,
          thickness,
          height,
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(WavePainter oldDelegate) =>
      wave != oldDelegate.wave ||
      color != oldDelegate.color ||
      step != oldDelegate.step ||
      thickness != oldDelegate.thickness ||
      padding != oldDelegate.padding;
}
