import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:segno/common/system_glyphs.dart';
import 'package:segno/theme/theme.dart';

/// Where one step of a list on a system screen is.
enum SystemStepProgress {
  /// Finished: a check in an ink disc, the label muted.
  done,

  /// Running: a turning ring, the label in ink.
  now,

  /// Still ahead: an idle ring, the label faint.
  todo,
}

/// One step: its label and where it is.
typedef SystemStep = ({String label, SystemStepProgress progress});

/// The steps of the start-up and the save before switching off (the
/// SysStartup and SysSaving boards): 640 px wide, a row of 64 px each, 8
/// apart.
class SystemSteps extends StatelessWidget {
  /// Creates a [SystemSteps].
  const new({required this.steps, super.key});

  /// The steps, in order.
  final List<SystemStep> steps;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 640,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          for (final step in steps)
            SizedBox(
              height: 64,
              child: Row(
                spacing: 24,
                children: [
                  _StepMark(progress: step.progress),
                  Expanded(
                    child: AppText(
                      step.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: switch (step.progress) {
                          SystemStepProgress.done => StagePalette.muted,
                          SystemStepProgress.now => StagePalette.ink,
                          SystemStepProgress.todo => SystemPalette.faint,
                        },
                        fontSize: 30,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _StepMark extends StatelessWidget {
  const new({required this.progress});

  final SystemStepProgress progress;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(
      dimension: 40,
      child: switch (progress) {
        SystemStepProgress.done => const DecoratedBox(
          key: Key('system_step_done'),
          decoration: BoxDecoration(
            color: StagePalette.ink,
            shape: BoxShape.circle,
          ),
          child: Center(
            child: SystemGlyphIcon(
              SystemGlyph.check,
              size: 24,
              color: SystemPalette.ground,
              stroke: 3,
            ),
          ),
        ),
        SystemStepProgress.now => const _TurningRing(
          key: Key('system_step_now'),
        ),
        SystemStepProgress.todo => DecoratedBox(
          key: const Key('system_step_todo'),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: SystemPalette.line, width: 3),
          ),
        ),
      },
    );
  }
}

/// The running step's ring: a 4 px ring with its top quarter in ink, one
/// turn a second; still with reduced motion.
class _TurningRing extends StatefulWidget {
  const new({super.key});

  @override
  State<_TurningRing> createState() => _TurningRingState();
}

class _TurningRingState extends State<_TurningRing>
    with SingleTickerProviderStateMixin {
  late final AnimationController _turn = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 1),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _turn.stop();
    } else if (!_turn.isAnimating) {
      _turn.repeat();
    }
  }

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => RotationTransition(
    turns: _turn,
    child: const CustomPaint(painter: _RingPainter()),
  );
}

class _RingPainter extends CustomPainter {
  const new();

  @override
  void paint(Canvas canvas, Size size) {
    const width = 4.0;
    final rect = (Offset.zero & size).deflate(width / 2);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = width;
    canvas
      ..drawArc(rect, 0, math.pi * 2, false, paint..color = SystemPalette.line)
      // The CSS ring's top border: the quarter from -135° to -45°.
      ..drawArc(
        rect,
        -math.pi * 3 / 4,
        math.pi / 2,
        false,
        paint..color = StagePalette.ink,
      );
  }

  @override
  bool shouldRepaint(_RingPainter oldDelegate) => false;
}

/// The start-up's progress: [value] of a 10 px bar, [width] wide.
class SystemBar extends StatelessWidget {
  /// Creates a [SystemBar].
  const new({required this.value, this.width = 640, super.key});

  /// `0..1`.
  final double value;

  /// The bar's width.
  final double width;

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const Key('system_bar'),
      width: width,
      height: 10,
      alignment: Alignment.centerLeft,
      decoration: BoxDecoration(
        color: SystemPalette.track,
        borderRadius: BorderRadius.circular(5),
      ),
      child: FractionallySizedBox(
        widthFactor: value.clamp(0, 1),
        child: Container(
          decoration: BoxDecoration(
            color: StagePalette.ink,
            borderRadius: BorderRadius.circular(5),
          ),
        ),
      ),
    );
  }
}
