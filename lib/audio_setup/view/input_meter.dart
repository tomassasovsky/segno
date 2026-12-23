import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/view/live_meter.dart';
import 'package:segno/theme/theme.dart';

/// Where the loudest playing should peak on an input's meter, in dBFS
/// (#1646): low enough to leave headroom over a 32-bit capture, high enough
/// to keep the source well above the converter's noise. The player sets the
/// interface's gain knob against it.
const ({double low, double high}) kInputGainTargetDb = (low: -18, high: -6);

/// An input's live level on the SetupInputs board's meter, following the
/// engine's levels on its own so a level tick redraws it and nothing else.
class LiveInputMeter extends StatelessWidget {
  /// Creates a [LiveInputMeter].
  const new({required this.input, required this.clipping, super.key});

  /// The hardware input, 0-based.
  final int input;

  /// Whether the engine holds a clip on it.
  final bool clipping;

  @override
  Widget build(BuildContext context) => LiveMeter<double>(
    key: ValueKey(input),
    select: (levels) => meterPeak(levels.inputPeak(input)),
    builder: (context, peak) => InputMeter(level: peak, clipping: clipping),
  );
}

/// The board's input meter: a 20 px track, radius 6, with the gain band
/// shaded green between its two levels and the level as a bar inset 4 px,
/// green up to the band's top, amber past it, red while clipping.
///
/// The board puts the gain band at 62 % to 84 % of the track, so the
/// scale is linear in decibels through those two points: -18 dBFS at 62 %,
/// -6 dBFS at 84 %, full scale at 95 %.
class InputMeter extends StatelessWidget {
  /// Creates an [InputMeter].
  const new({required this.level, required this.clipping, super.key});

  /// The block peak, `0..1`.
  final double level;

  /// Whether the engine holds a clip.
  final bool clipping;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 20,
    child: CustomPaint(
      painter: _InputMeterPainter(
        level: clipping ? 1 : inputMeterPositionOfDb(_dbOf(level)),
        clipping: clipping,
        setupPalette: context.setupPalette,
      ),
    ),
  );
}

double _dbOf(double peak) =>
    peak <= 0 ? double.negativeInfinity : 20 * math.log(peak) / math.ln10;

/// Where [db] dBFS sits on an [InputMeter], `0..1`.
double inputMeterPositionOfDb(double db) {
  if (db == double.negativeInfinity) return 0;
  const low = 0.62;
  const high = 0.84;
  final perDb =
      (high - low) / (kInputGainTargetDb.high - kInputGainTargetDb.low);
  return (low + (db - kInputGainTargetDb.low) * perDb).clamp(0.0, 1.0);
}

class _InputMeterPainter extends CustomPainter {
  const new({
    required this.level,
    required this.clipping,
    required this.setupPalette,
  });

  final SetupPalette setupPalette;

  final double level;
  final bool clipping;

  @override
  void paint(Canvas canvas, Size size) {
    final track = RRect.fromRectAndRadius(
      Offset.zero & size,
      const Radius.circular(6),
    );
    canvas
      ..save()
      ..clipRRect(track)
      ..drawRRect(track, Paint()..color = setupPalette.track);
    final low = inputMeterPositionOfDb(kInputGainTargetDb.low) * size.width;
    final high = inputMeterPositionOfDb(kInputGainTargetDb.high) * size.width;
    canvas
      ..drawRect(
        Rect.fromLTRB(low, 0, high, size.height),
        Paint()..color = setupPalette.meterBand,
      )
      ..drawRect(
        Rect.fromLTWH(low, 0, 2, size.height),
        Paint()..color = setupPalette.meterBandEdge,
      )
      ..drawRect(
        Rect.fromLTWH(high - 2, 0, 2, size.height),
        Paint()..color = setupPalette.meterBandEdge,
      );
    final width = level.clamp(0.0, 1.0) * size.width;
    if (width > 0) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(0, 4, width, size.height - 8),
          const Radius.circular(4),
        ),
        Paint()
          ..color = clipping
              ? setupPalette.red
              : width <= high
              ? setupPalette.green
              : setupPalette.amber,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_InputMeterPainter oldDelegate) =>
      oldDelegate.level != level ||
      oldDelegate.clipping != clipping ||
      oldDelegate.setupPalette != setupPalette;
}
