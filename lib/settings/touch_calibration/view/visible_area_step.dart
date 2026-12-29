import 'dart:async';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:segno/appliance/visible_area.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// A side of the visible area.
enum VisibleAreaSide { left, top, right, bottom }

/// The sizes the visible area's step is drawn with, in panel pixels.
enum VisibleAreaMetrics {
  /// The 1920 x 1080 main display, as the SysVisibleArea board draws it.
  stage(
    panel: Size(1920, 1080),
    arrow: 96,
    arrowRadius: 16,
    glyph: 44,
    arrowGap: 16,
    title: 48,
    help: 28,
    gap: 20,
    middle: 1200,
    middleTop: 372,
  ),

  /// The 1024 x 600 Track display: the same layout in less room, with the
  /// middle centred.
  readout(
    panel: Size(1024, 600),
    arrow: 72,
    arrowRadius: 12,
    glyph: 34,
    arrowGap: 12,
    title: 32,
    help: 24,
    gap: 12,
    middle: 540,
  );

  new({
    required this.panel,
    required this.arrow,
    required this.arrowRadius,
    required this.glyph,
    required this.arrowGap,
    required this.title,
    required this.help,
    required this.gap,
    required this.middle,
    this.middleTop,
  });

  /// The panel's size.
  final Size panel;

  /// An arrow button's side, its corners, its glyph, and the gap in a pair.
  final double arrow;
  final double arrowRadius;
  final double glyph;
  final double arrowGap;

  /// The question's and the help's text sizes, and the gap between lines.
  final double title;
  final double help;
  final double gap;

  /// The middle's width, and its top, or null to centre it.
  final double middle;
  final double? middleTop;

  /// How far in from the panel's edge the arrows sit.
  static const double edge = 64;

  /// The width of an arrow pair.
  double get pair => arrow * 2 + arrowGap;
}

/// The step that finds how much of a panel the console's metal leaves
/// visible (SysVisibleArea): a white line at [area] with the outside
/// hatched, two arrows for each side, and the question.
///
/// It covers the whole panel, whatever its pixel ratio, and draws in panel
/// pixels.
class VisibleAreaStep extends StatelessWidget {
  /// Creates a [VisibleAreaStep].
  const new({
    required this.area,
    required this.metrics,
    required this.onChanged,
    required this.onCancel,
    required this.onNext,
    super.key,
  });

  /// Where the line is.
  final VisibleArea area;

  /// The panel's sizes.
  final VisibleAreaMetrics metrics;

  /// Called with the area a moved side makes; null while nothing can move.
  final ValueChanged<VisibleArea>? onChanged;

  /// Leaves, keeping the old area.
  final VoidCallback onCancel;

  /// Goes on to the touch targets; null until it can.
  final VoidCallback? onNext;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final m = metrics;
    const edge = VisibleAreaMetrics.edge;
    final centreX = (m.panel.width - m.pair) / 2;
    final centreY = (m.panel.height - m.arrow) / 2;
    return FittedBox(
      fit: BoxFit.fill,
      child: SizedBox.fromSize(
        size: m.panel,
        child: Stack(
          children: [
            Positioned.fill(
              child: CustomPaint(
                key: const Key('visible_area_line'),
                painter: VisibleAreaLinePainter(
                  area,
                  systemPalette: context.systemPalette,
                  stagePalette: context.stagePalette,
                ),
              ),
            ),
            Positioned(
              left: centreX,
              top: edge,
              child: _SideArrows(
                side: VisibleAreaSide.top,
                area: area,
                metrics: m,
                onChanged: onChanged,
              ),
            ),
            Positioned(
              left: centreX,
              bottom: edge,
              child: _SideArrows(
                side: VisibleAreaSide.bottom,
                area: area,
                metrics: m,
                onChanged: onChanged,
              ),
            ),
            Positioned(
              left: edge,
              top: centreY,
              child: _SideArrows(
                side: VisibleAreaSide.left,
                area: area,
                metrics: m,
                onChanged: onChanged,
              ),
            ),
            Positioned(
              right: edge,
              top: centreY,
              child: _SideArrows(
                side: VisibleAreaSide.right,
                area: area,
                metrics: m,
                onChanged: onChanged,
              ),
            ),
            Positioned(
              left: (m.panel.width - m.middle) / 2,
              width: m.middle,
              top: m.middleTop ?? 0,
              bottom: m.middleTop == null ? 0 : null,
              child: Column(
                mainAxisSize: m.middleTop == null
                    ? MainAxisSize.max
                    : MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  AppText(
                    l10n.visibleAreaQuestion,
                    key: const Key('visible_area_question'),
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: context.stagePalette.ink,
                      fontSize: m.title,
                      height: 1.21,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  // The app's text drops the space a line height adds above
                  // and below a paragraph; the board has it.
                  SizedBox(height: m.gap + m.help * 0.1),
                  AppText(
                    l10n.visibleAreaHelp,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: context.stagePalette.muted,
                      fontSize: m.help,
                      height: 1.4,
                    ),
                  ),
                  SizedBox(height: m.gap + 24 + m.help * 0.1),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 14,
                    children: [
                      SystemButton(
                        key: const Key('visible_area_cancel'),
                        label: l10n.cancel,
                        padding: 30,
                        onPressed: onCancel,
                      ),
                      SystemButton(
                        key: const Key('visible_area_next'),
                        label: l10n.visibleAreaNext,
                        padding: 30,
                        primary: true,
                        onPressed: onNext,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A side's two arrows, each pointing the way it moves that side's line.
class _SideArrows extends StatelessWidget {
  const new({
    required this.side,
    required this.area,
    required this.metrics,
    required this.onChanged,
  });

  final VisibleAreaSide side;
  final VisibleArea area;
  final VisibleAreaMetrics metrics;
  final ValueChanged<VisibleArea>? onChanged;

  /// The area with the side's inset [by] pixels larger, or null when it
  /// cannot go that way.
  VoidCallback? _step(int by) {
    final onChanged = this.onChanged;
    if (onChanged == null) return null;
    final (:left, :top, :right, :bottom) = area;
    final moved = clampVisibleArea(switch (side) {
      .left => (left: left + by, top: top, right: right, bottom: bottom),
      .top => (left: left, top: top + by, right: right, bottom: bottom),
      .right => (left: left, top: top, right: right + by, bottom: bottom),
      .bottom => (left: left, top: top, right: right, bottom: bottom + by),
    });
    return moved == area ? null : () => onChanged(moved);
  }

  @override
  Widget build(BuildContext context) {
    // Up and left first, as the board has them.
    final (first, second) = switch (side) {
      .top || .bottom => (AxisDirection.up, AxisDirection.down),
      .left || .right => (AxisDirection.left, AxisDirection.right),
    };
    // Down and right take the top and left lines in; up and left the others.
    final inward = side == .top || side == .left ? 1 : -1;
    return Row(
      spacing: metrics.arrowGap,
      children: [
        _ArrowButton(
          key: Key('visible_area_${side.name}_${first.name}'),
          side: side,
          direction: first,
          metrics: metrics,
          onStep: _step(-inward),
        ),
        _ArrowButton(
          key: Key('visible_area_${side.name}_${second.name}'),
          side: side,
          direction: second,
          metrics: metrics,
          onStep: _step(inward),
        ),
      ],
    );
  }
}

/// One arrow: a pixel on a tap, and while held one more each time, a little
/// faster every time. The encoder's press moves one.
class _ArrowButton extends StatefulWidget {
  const new({
    required this.side,
    required this.direction,
    required this.metrics,
    required this.onStep,
    super.key,
  });

  /// How long a hold waits before it repeats.
  static const Duration repeatDelay = Duration(milliseconds: 400);

  /// The first repeat's interval, what each next one is multiplied by, and
  /// the shortest.
  static const double firstInterval = 110;
  static const double quicken = 0.92;
  static const double shortestInterval = 28;

  final VisibleAreaSide side;
  final AxisDirection direction;
  final VisibleAreaMetrics metrics;

  /// One pixel; null while the side cannot go that way.
  final VoidCallback? onStep;

  @override
  State<_ArrowButton> createState() => _ArrowButtonState();
}

class _ArrowButtonState extends State<_ArrowButton> {
  Timer? _hold;
  double _interval = _ArrowButton.firstInterval;

  /// Whether the hold in progress has moved, so its release adds no step.
  bool _repeated = false;

  void _down(PointerDownEvent _) {
    _repeated = false;
    _hold?.cancel();
    if (widget.onStep == null) return;
    _interval = _ArrowButton.firstInterval;
    _hold = Timer(_ArrowButton.repeatDelay, _repeat);
  }

  void _repeat() {
    final step = widget.onStep;
    if (step == null) return _stop();
    _repeated = true;
    step();
    _hold = Timer(Duration(microseconds: (_interval * 1000).round()), _repeat);
    _interval = (_interval * _ArrowButton.quicken).clamp(
      _ArrowButton.shortestInterval,
      _ArrowButton.firstInterval,
    );
  }

  void _stop() {
    _hold?.cancel();
    _hold = null;
  }

  /// The release. The tap it makes, if it makes one, runs later in this same
  /// pointer event and reads [_repeated]; after it the hold is over.
  void _up(PointerUpEvent _) {
    _stop();
    if (_repeated) scheduleMicrotask(() => _repeated = false);
  }

  /// A cancelled touch makes no tap.
  void _cancel(PointerCancelEvent _) {
    _stop();
    _repeated = false;
  }

  /// A finger that slides off the button ends the hold.
  void _move(PointerMoveEvent event) {
    final side = widget.metrics.arrow;
    if (!Size.square(side).contains(event.localPosition)) _stop();
  }

  void _tap() {
    if (_repeated) {
      _repeated = false;
      return;
    }
    widget.onStep?.call();
  }

  @override
  void dispose() {
    _hold?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.metrics;
    return Listener(
      onPointerDown: _down,
      onPointerMove: _move,
      onPointerUp: _up,
      onPointerCancel: _cancel,
      child: BoardTappable(
        semanticLabel: context.l10n.visibleAreaMove(
          widget.side.name,
          widget.direction.name,
        ),
        radius: m.arrowRadius,
        onTap: widget.onStep == null ? null : _tap,
        builder: (context, pressed) => AnimatedContainer(
          duration: boardPressEase(pressed),
          curve: Curves.easeOut,
          width: m.arrow,
          height: m.arrow,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: pressed
                ? context.stagePalette.buttonPressed
                : context.systemPalette.choice,
            borderRadius: BorderRadius.circular(m.arrowRadius),
            border: Border.all(
              color: context.stagePalette.edgePressed,
              width: 2,
            ),
          ),
          child: RotatedBox(
            quarterTurns: widget.direction.index,
            child: CustomPaint(
              size: Size.square(m.glyph),
              painter: _ArrowPainter(stagePalette: context.stagePalette),
            ),
          ),
        ),
      ),
    );
  }
}

/// The board's arrow, pointing up: `M12 19V5M5.5 11.5L12 5l6.5 6.5` in 24
/// units, 2.6 thick.
class _ArrowPainter extends CustomPainter {
  const new({required this.stagePalette});

  final StagePalette stagePalette;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..scale(size.width / 24)
      ..drawPath(
        Path()
          ..moveTo(12, 19)
          ..lineTo(12, 5)
          ..moveTo(5.5, 11.5)
          ..lineTo(12, 5)
          ..lineTo(18.5, 11.5),
        Paint()
          ..color = stagePalette.ink
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.6
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
  }

  @override
  bool shouldRepaint(_ArrowPainter oldDelegate) =>
      oldDelegate.stagePalette != stagePalette;
}

/// The white line, 4 px just inside [area], with the outside hatched: 6 px
/// stripes every 14 along the 45° the board draws them at.
class VisibleAreaLinePainter extends CustomPainter {
  /// Creates a [VisibleAreaLinePainter].
  const new(
    this.area, {
    required this.systemPalette,
    required this.stagePalette,
  });

  final SystemPalette systemPalette;

  final StagePalette stagePalette;

  /// Where the line is, in the painter's own pixels.
  final VisibleArea area;

  static const double _line = 4;
  static const double _stripe = 6;
  static const double _period = 14;

  @override
  void paint(Canvas canvas, Size size) {
    const across = _period / 1.4142135623730951;
    const stop = _stripe / _period;
    final inside = Rect.fromLTRB(
      area.left.toDouble(),
      area.top.toDouble(),
      size.width - area.right,
      size.height - area.bottom,
    );
    canvas
      ..drawRect(
        Offset.zero & size,
        Paint()
          ..shader = ui.Gradient.linear(
            Offset(0, size.height),
            Offset(across, size.height - across),
            [
              systemPalette.line,
              systemPalette.line,
              systemPalette.ground,
              systemPalette.ground,
            ],
            const [0, stop, stop, 1],
            TileMode.repeated,
          ),
      )
      ..drawRect(inside, Paint()..color = stagePalette.ink)
      ..drawRect(inside.deflate(_line), Paint()..color = systemPalette.ground);
  }

  @override
  bool shouldRepaint(VisibleAreaLinePainter oldDelegate) =>
      oldDelegate.area != area ||
      oldDelegate.systemPalette != systemPalette ||
      oldDelegate.stagePalette != stagePalette;
}
