import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/widgets.dart';

/// The loudest of the [peaks] around a place, both 0 to 1.
double peakAt(Uint8List peaks, double at) {
  final last = peaks.length - 1;
  final from = (at * last).floor().clamp(0, last);
  var loudest = 0;
  for (var i = from; i <= math.min(last, from + 2); i++) {
    loudest = math.max(loudest, peaks[i]);
  }
  return loudest / 255;
}

/// A loop as bars around a middle line, as it lies in a square of a grid.
class WaveBars extends StatelessWidget {
  /// Creates a [WaveBars].
  const new({
    required this.peaks,
    required this.color,
    this.from = 0,
    this.loops = 1,
    this.step = 3.4,
    this.thickness = 2.1,
    super.key,
  });

  /// The loudest points of the loop, 0 to 255, evenly over it.
  final Uint8List peaks;

  /// The colour of the bars.
  final Color color;

  /// Where in the loop it starts, in loops.
  final double from;

  /// How much of the loop it shows. More than 1 repeats it.
  final double loops;

  /// From one bar to the next.
  final double step;

  /// How wide a bar is.
  final double thickness;

  @override
  Widget build(BuildContext context) => CustomPaint(
    size: Size.infinite,
    painter: _BarsPainter(
      peaks: peaks,
      color: color,
      from: from,
      loops: loops,
      step: step,
      thickness: thickness,
    ),
  );
}

class const _BarsPainter({
  required final Uint8List peaks,
  required final Color color,
  required final double from,
  required final double loops,
  required final double step,
  required final double thickness,
}) extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    if (peaks.isEmpty) return;
    final count = ((size.width - 8) / step).floor();
    final paint = Paint()..color = color;
    for (var i = 0; i < count; i++) {
      final loud = peakAt(peaks, (from + i / count * loops) % 1);
      final height = math.max<double>(
        2,
        math.min(1, loud * 1.1) * (size.height - 10),
      );
      canvas.drawRect(
        Rect.fromLTWH(
          4 + i * step,
          (size.height - height) / 2,
          thickness,
          height,
        ),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_BarsPainter oldDelegate) =>
      !identical(peaks, oldDelegate.peaks) ||
      color != oldDelegate.color ||
      from != oldDelegate.from ||
      loops != oldDelegate.loops ||
      step != oldDelegate.step ||
      thickness != oldDelegate.thickness;
}

/// How loud one track is at one place of a take.
typedef WaveShare = ({Color color, double loudness});

/// A whole take: at each place the tracks that sound, on top of each other in
/// their own colours.
class StackedWave extends StatelessWidget {
  /// Creates a [StackedWave].
  const new({
    required this.sharesAt,
    required this.version,
    this.cuts = const [],
    super.key,
  });

  /// The tracks that sound at a place, 0 to 1, from the lowest one. It is
  /// asked once for each column of the picture.
  final List<WaveShare> Function(double at) sharesAt;

  /// Changes when [sharesAt] would answer differently, and only then is the
  /// picture drawn again.
  final Object version;

  /// Where a part ends and the next begins, 0 to 1.
  final List<double> cuts;

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    child: CustomPaint(
      size: Size.infinite,
      painter: _StackPainter(sharesAt: sharesAt, version: version, cuts: cuts),
    ),
  );
}

class const _StackPainter({
  required final List<WaveShare> Function(double at) sharesAt,
  required final Object version,
  required final List<double> cuts,
}) extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final count = (size.width / 4).floor();
    for (var i = 0; i < count; i++) {
      final shares = sharesAt(i / count);
      var sum = 0.0;
      var power = 0.0;
      for (final (color: _, :loudness) in shares) {
        sum += loudness;
        power += loudness * loudness;
      }
      if (sum == 0) continue;
      final height = math.max<double>(
        2,
        math.min(1, .8 * math.sqrt(power)) * (size.height - 16),
      );
      var bottom = (size.height + height) / 2;
      for (final (:color, :loudness) in shares) {
        final part = height * loudness / sum;
        canvas.drawRect(
          Rect.fromLTWH(i * 4, bottom - part, 2.8, part),
          Paint()..color = color,
        );
        bottom -= part;
      }
    }
    final cut = Paint()..color = const Color(0xFF050506);
    for (final at in cuts) {
      canvas.drawRect(
        Rect.fromLTWH(at * size.width - 1, 0, 2, size.height),
        cut,
      );
    }
  }

  @override
  bool shouldRepaint(_StackPainter oldDelegate) =>
      version != oldDelegate.version;
}
