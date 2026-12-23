import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/svg_path.dart';
import 'package:segno/looper/view/fx/stomp/fx_stomp_face.dart';
import 'package:segno/looper/view/fx/stomp/fx_stomp_pedal.dart';
import 'package:segno/looper/view/fx/stomp/fx_stomp_spec.dart';
import 'package:segno/settings/setup_destination.dart';
import 'package:segno/theme/theme.dart';

/// A Setup home tile's picture, 260 by 150, drawn as the SetupHome board
/// draws it. The words some pictures carry come from the console: the
/// storage figures, the version, the MIDI clock's tempo.
class SetupTileArt extends StatelessWidget {
  /// Creates a [SetupTileArt] for [destination].
  const new({required this.destination, this.lines = const [], super.key});

  /// Whose picture.
  final SetupDestination destination;

  /// The words drawn into the picture, in the board's order; an empty line
  /// is left out.
  final List<String> lines;

  /// The picture's size.
  static const Size size = Size(260, 150);

  @override
  Widget build(BuildContext context) => SizedBox.fromSize(
    size: size,
    child: destination == SetupDestination.sounds
        ? const _SoundsArt()
        : CustomPaint(
            painter: _TileArtPainter(
              destination: destination,
              lines: lines,
              setupPalette: context.setupPalette,
            ),
          ),
  );
}

/// My sounds: three effect pedals fanned, the outer two turned 8° and
/// faded to 85%, the middle one in front, as the board places its pictures.
class _SoundsArt extends StatelessWidget {
  const new();

  /// A pedal's width for its height, from the pedal pictures' 380 by 530.
  static double widthFor(double height) => height * 380 / 530;

  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.none,
    children: [
      for (final (look, knobs, left, top, height, turn) in _pedals)
        Positioned(
          left: left,
          top: top,
          width: widthFor(height),
          height: height,
          child: Transform.rotate(
            angle: turn * math.pi / 180,
            child: Opacity(
              opacity: turn == 0 ? 1 : 0.85,
              child: FxStompPedal(
                face: FxStompFace(
                  spec: kFxStompSpecs[look]!,
                  live: false,
                  knobs: [
                    for (final (i, label) in knobs.indexed)
                      FxStompKnob(label: label, setting: 0.3 + 0.2 * (i % 3)),
                  ],
                ),
              ),
            ),
          ),
        ),
    ],
  );

  /// Each pedal: its look, its knobs' labels, where it sits and how far it
  /// turns, back to front.
  static const List<(String, List<String>, double, double, double, double)>
  _pedals = [
    ('Octaver', ['SHIFT', 'TONE', 'MIX', 'MODE', 'FORMANTS'], 22, 18, 124, -8),
    ('Reverb', ['SIZE', 'DAMPING', 'MIX'], 150, 18, 124, 8),
    ('Delay', ['TIME', 'FEEDBACK', 'MIX'], 84, 6, 136, 0),
  ];
}

class _TileArtPainter extends CustomPainter {
  const new({
    required this.destination,
    required this.lines,
    required this.setupPalette,
  });

  final SetupPalette setupPalette;

  final SetupDestination destination;
  final List<String> lines;

  String _line(int i) => i < lines.length ? lines[i] : '';

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / 260, size.height / 150);
    switch (destination) {
      case SetupDestination.appearance:
        _rect(canvas, 70, 10, 54, 130, 8, setupPalette.artWell);
        _rect(canvas, 70, 58, 54, 82, 8, setupPalette.green);
        _rect(
          canvas,
          136,
          10,
          54,
          130,
          8,
          setupPalette.artWell,
          edge: setupPalette.ink,
          width: 3,
        );
        _rect(canvas, 136, 40, 54, 100, 8, setupPalette.amber);
      case SetupDestination.loop:
        for (final (d, colour) in [
          ('M136.9 17.4 A58 58 0 0 1 187.6 68.1', setupPalette.green),
          ('M187.6 81.9 A58 58 0 0 1 136.9 132.6', setupPalette.green),
          ('M123.1 132.6 A58 58 0 0 1 72.4 81.9', setupPalette.green),
          ('M72.4 68.1 A58 58 0 0 1 123.1 17.4', setupPalette.artRingOff),
        ]) {
          _stroke(canvas, d, colour, 14);
        }
        _text(canvas, _line(0), 130, 86, 30, FontWeight.w800, setupPalette.ink);
      case SetupDestination.pedals:
        final leds = [
          [
            setupPalette.artKeyEdge,
            setupPalette.artKeyEdge,
            setupPalette.artKeyEdge,
            setupPalette.artKeyEdge,
          ],
          [
            setupPalette.green,
            setupPalette.ground,
            setupPalette.amber,
            setupPalette.artKeyEdge,
          ],
        ];
        for (var row = 0; row < 2; row++) {
          for (var i = 0; i < 4; i++) {
            final x = 40.0 + i * 48;
            final y = 20.0 + row * 62;
            final lit = row == 1 && i == 1;
            _rect(
              canvas,
              x,
              y,
              38,
              50,
              6,
              lit ? setupPalette.ink : setupPalette.artKey,
              edge: setupPalette.artKeyEdge,
              width: 2,
            );
            canvas.drawCircle(
              Offset(x + 19, y + 12),
              4,
              Paint()..color = leds[row][i],
            );
          }
        }
      case SetupDestination.io:
        for (final (x, top) in [
          (30.0, 60.0),
          (56.0, 85.0),
          (82.0, 122.0),
          (108.0, 122.0),
          (196.0, 48.0),
          (222.0, 52.0),
        ]) {
          _rect(canvas, x, 20, 16, 110, 4, setupPalette.artKey);
          _rect(canvas, x, top, 16, 130 - top, 4, setupPalette.green);
        }
        _stroke(
          canvas,
          'M140 75h36M166 65l10 10-10 10',
          setupPalette.artArrow,
          3,
        );
      case SetupDestination.sounds:
        break;
      case SetupDestination.midi:
        for (final (x, r, colour) in [
          (58.0, 12.0, setupPalette.switchOff),
          (106.0, 16.0, setupPalette.ink),
          (154.0, 12.0, setupPalette.switchOff),
          (202.0, 12.0, setupPalette.switchOff),
        ]) {
          canvas.drawCircle(Offset(x, 75), r, Paint()..color = colour);
        }
        _text(
          canvas,
          _line(0),
          130,
          135,
          20,
          FontWeight.w700,
          setupPalette.dim,
        );
      case SetupDestination.displays:
        _rect(
          canvas,
          24,
          22,
          58,
          36,
          5,
          setupPalette.artKey,
          edge: setupPalette.artKeyEdge,
          width: 3,
        );
        _rect(
          canvas,
          96,
          22,
          150,
          88,
          8,
          setupPalette.artKey,
          edge: setupPalette.artKeyEdge,
          width: 3,
        );
        canvas.drawRRect(
          RRect.fromLTRBR(106, 32, 236, 100, const Radius.circular(4)),
          Paint()
            ..shader = LinearGradient(
              colors: [setupPalette.green, setupPalette.amber],
            ).createShader(const Rect.fromLTWH(106, 32, 130, 68)),
        );
        _rect(canvas, 24, 124, 222, 10, 5, setupPalette.artFaint);
        final brightness = double.tryParse(_line(0)) ?? 0.8;
        _rect(canvas, 24, 124, 222 * brightness, 10, 5, setupPalette.ink);
      case SetupDestination.network:
        _stroke(canvas, 'M100 110 A30 30 0 0 1 160 110', setupPalette.ink, 12);
        _stroke(canvas, 'M70 110 A60 60 0 0 1 190 110', setupPalette.ink, 12);
        _stroke(canvas, 'M40 110 A90 90 0 0 1 220 110', setupPalette.line, 12);
        canvas.drawCircle(
          const Offset(130, 116),
          9,
          Paint()..color = setupPalette.ink,
        );
      case SetupDestination.storage:
        _rect(canvas, 24, 60, 212, 34, 10, setupPalette.artFaint);
        final used = double.tryParse(_line(2)) ?? 0;
        _rect(canvas, 24, 60, 212 * used, 34, 10, setupPalette.muted);
        _text(
          canvas,
          _line(0),
          24,
          40,
          24,
          FontWeight.w800,
          setupPalette.ink,
          centred: false,
        );
        _text(
          canvas,
          _line(1),
          24,
          128,
          18,
          FontWeight.w600,
          setupPalette.dim,
          centred: false,
        );
      case SetupDestination.updates:
        canvas.drawCircle(
          const Offset(130, 72),
          50,
          Paint()
            ..color = setupPalette.green
            ..style = PaintingStyle.stroke
            ..strokeWidth = 10,
        );
        _stroke(canvas, 'M106 72l16 16 30-32', setupPalette.green, 10);
        _text(
          canvas,
          _line(0),
          130,
          145,
          18,
          FontWeight.w700,
          setupPalette.dim,
        );
    }
  }

  void _rect(
    Canvas canvas,
    double x,
    double y,
    double w,
    double h,
    double r,
    Color fill, {
    Color? edge,
    double width = 0,
  }) {
    if (w <= 0) return;
    final rect = RRect.fromLTRBR(x, y, x + w, y + h, Radius.circular(r));
    canvas.drawRRect(rect, Paint()..color = fill);
    if (edge != null) {
      canvas.drawRRect(
        rect,
        Paint()
          ..color = edge
          ..style = PaintingStyle.stroke
          ..strokeWidth = width,
      );
    }
  }

  void _stroke(Canvas canvas, String d, Color colour, double width) =>
      canvas.drawPath(
        svgPath(d),
        Paint()
          ..color = colour
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );

  /// Draws [text] with its baseline at [y], centred on [x] or starting
  /// there, as SVG `<text>` places it.
  void _text(
    Canvas canvas,
    String text,
    double x,
    double y,
    double size,
    FontWeight weight,
    Color colour, {
    bool centred = true,
  }) {
    if (text.isEmpty) return;
    final painter = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontFamily: SurfaceTheme.displayFont,
          fontSize: size,
          fontWeight: weight,
          color: colour,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    final baseline = painter.computeDistanceToActualBaseline(
      TextBaseline.alphabetic,
    );
    painter
      ..paint(canvas, Offset(centred ? x - painter.width / 2 : x, y - baseline))
      ..dispose();
  }

  @override
  bool shouldRepaint(_TileArtPainter oldDelegate) =>
      oldDelegate.destination != destination ||
      !listEquals(oldDelegate.lines, lines) ||
      oldDelegate.setupPalette != setupPalette;
}
