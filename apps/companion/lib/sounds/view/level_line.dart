import 'dart:math' as math;

import 'package:companion/sounds/cubit/levels_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// How loud the track or the input of [spot] is now. It jumps up and sinks
/// back. Only the line itself is drawn again, and only while it moves.
class const LevelLine({
  required final BoardPlace spot,
  required final Color color,
  super.key,
}) extends StatefulWidget {
  @override
  State<LevelLine> createState() => _LevelLineState();
}

class _LevelLineState extends State<LevelLine>
    with SingleTickerProviderStateMixin {
  /// What is left of it after a sixtieth of a second.
  static const double _sink = .9;
  static const double _gone = .004;

  final ValueNotifier<double> _shown = ValueNotifier(0);
  late final Ticker _ticker = createTicker(_sinkTo);
  Duration _last = Duration.zero;
  double _now = 0;

  int _levelIn(LiveLevels levels) {
    final BoardPlace(:stage, :index) = widget.spot;
    if (stage == BoardStage.input) return levels.inputs[index] ?? 0;
    return index < levels.tracks.length ? levels.tracks[index] : 0;
  }

  void _hear(LiveLevels levels) {
    // What is half as loud looks more than half as loud.
    _now = math.sqrt(_levelIn(levels) / 255);
    if (_now > _shown.value) _shown.value = _now;
    if (_shown.value > _now && !_ticker.isActive) {
      _last = Duration.zero;
      _ticker.start();
    }
  }

  void _sinkTo(Duration elapsed) {
    final frames = (elapsed - _last).inMicroseconds * 60 / 1e6;
    _last = elapsed;
    final sunk = _shown.value * math.pow(_sink, frames);
    if (sunk <= math.max(_now, _gone)) {
      _shown.value = _now;
      _ticker.stop();
    } else {
      _shown.value = sunk;
    }
  }

  @override
  void dispose() {
    _ticker.dispose();
    _shown.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => BlocListener<LevelsCubit, LiveLevels>(
    listenWhen: (previous, current) => _levelIn(previous) != _levelIn(current),
    listener: (context, levels) => _hear(levels),
    child: RepaintBoundary(
      child: CustomPaint(
        size: Size(double.infinity, context.scale(4)),
        painter: LevelLinePainter(_shown, color: widget.color),
      ),
    ),
  );
}

@visibleForTesting
class LevelLinePainter extends CustomPainter {
  new(this.level, {required this.color}) : super(repaint: level);

  /// From 0 to 1.
  final ValueListenable<double> level;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) => canvas.drawRect(
    Rect.fromLTWH(0, 0, size.width * level.value, size.height),
    Paint()..color = color,
  );

  @override
  bool shouldRepaint(LevelLinePainter oldDelegate) =>
      level != oldDelegate.level || color != oldDelegate.color;
}
