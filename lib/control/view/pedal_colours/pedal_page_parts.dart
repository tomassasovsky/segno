import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:routing_graph/routing_graph.dart' show FocusableTapTarget;
import 'package:segno/common/pedal_color_display.dart';
import 'package:segno/common/press_dim.dart';
import 'package:segno/control/binding/pedal_button_legend.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

// What Setup › Pedal colours and Setup › Pedal lights are both built from.

/// The band of a pedal colour page: back, then [title].
class PedalPageHeader extends StatelessWidget {
  /// Creates a [PedalPageHeader].
  const new({required this.title, super.key});

  /// The page's name.
  final String title;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Container(
      height: 112,
      padding: const EdgeInsetsDirectional.only(start: 12, end: 24),
      decoration: BoxDecoration(
        border: Border(
          bottom: BorderSide(color: context.stagePalette.sectionEdge, width: 2),
        ),
      ),
      child: Row(
        spacing: 12,
        children: [
          PressDim(
            child: FocusableTapTarget(
              key: const Key('pedal_page_back'),
              semanticLabel: l10n.pedalColoursBack,
              focusColor: context.stagePalette.focus,
              onTap: () => Navigator.maybePop(context),
              child: SizedBox.square(
                dimension: 64,
                child: Center(
                  child: SizedBox.square(
                    dimension: 32,
                    child: CustomPaint(
                      painter: _BackChevron(stagePalette: context.stagePalette),
                    ),
                  ),
                ),
              ),
            ),
          ),
          AppText(
            title,
            maxLines: 1,
            style: const TextStyle(fontSize: 36, fontWeight: FontWeight.w800),
          ),
        ],
      ),
    );
  }
}

class _BackChevron extends CustomPainter {
  const new({required this.stagePalette});

  final StagePalette stagePalette;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..scale(size.width / 24, size.height / 24)
      ..drawPath(
        Path()
          ..moveTo(15, 5)
          ..lineTo(8, 12)
          ..lineTo(15, 19),
        Paint()
          ..color = stagePalette.ink
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.6
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
  }

  @override
  bool shouldRepaint(_BackChevron oldDelegate) =>
      oldDelegate.stagePalette != stagePalette;
}

/// One of a pedal colour page's cards: a title, a note, then [child].
class PedalPageSection extends StatelessWidget {
  /// Creates a [PedalPageSection].
  const new({
    required this.title,
    required this.child,
    this.note,
    this.highlighted = false,
    super.key,
  });

  /// What the card holds.
  final String title;

  /// The line under [title].
  final String? note;

  /// The card's content.
  final Widget child;

  /// Whether the card is the one being edited, ringed.
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final note = this.note;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
      decoration: BoxDecoration(
        color: context.stagePalette.well,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: highlighted
              ? context.stagePalette.focus
              : context.stagePalette.sectionEdge,
          width: highlighted ? 3 : 2,
        ),
        boxShadow: highlighted
            ? [
                BoxShadow(
                  color: context.stagePalette.focus.withValues(alpha: 0.25),
                  spreadRadius: 3,
                ),
              ]
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 14,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 4,
            children: [
              AppText(
                title,
                style: const TextStyle(
                  fontSize: 26,
                  height: 1.21,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (note != null)
                Padding(
                  // The board's line box is this much taller.
                  padding: const EdgeInsets.only(bottom: 2),
                  child: AppText(
                    note,
                    style: TextStyle(
                      fontSize: 19,
                      height: 1.3,
                      color: context.stagePalette.muted,
                    ),
                  ),
                ),
            ],
          ),
          child,
        ],
      ),
    );
  }
}

/// What [pedal]'s plate says, in the plate's own words whatever the
/// language: `REC/PLAY`, `1`.
String pedalFaceLabel(PedalButton pedal) => switch (pedal) {
  PedalButton.recPlay => 'REC/PLAY',
  _ when kTrackSwitches.contains(pedal) =>
    '${kTrackSwitches.indexOf(pedal) + 1}',
  _ => pedalButtonLegend(pedal),
};

/// A pedal as the boards draw it, 116 by 182: its light's bar, then the
/// pedal with its name.
class PedalBoardFace extends StatelessWidget {
  /// Creates a [PedalBoardFace].
  const new({
    required this.label,
    required this.colour,
    this.gradient,
    super.key,
  });

  /// The pedal's name on its plate.
  final String label;

  /// The bar's colour, or null for [gradient].
  final Color? colour;

  /// The bar of a pedal with no one colour.
  final Gradient? gradient;

  /// The face's size, which leaves 6 around the pedal for a ring.
  static const Size size = Size(116, 182);

  @override
  Widget build(BuildContext context) => SizedBox.fromSize(
    size: size,
    child: Stack(
      children: [
        Positioned(
          left: 28,
          top: 0,
          width: 60,
          height: 10,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            decoration: BoxDecoration(
              color: colour,
              gradient: colour == null ? gradient : null,
              borderRadius: BorderRadius.circular(5),
            ),
          ),
        ),
        Positioned(
          // The board's 104 by 150, its 2 edge drawn half outside.
          left: 5,
          top: 25,
          width: 106,
          height: 152,
          child: Container(
            alignment: Alignment.topCenter,
            padding: const EdgeInsets.only(top: 11),
            decoration: BoxDecoration(
              color: context.stagePalette.tile,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: context.stagePalette.tickOn, width: 2),
            ),
            child: Container(
              width: 80,
              height: 34,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: context.stagePalette.previewTile,
                borderRadius: BorderRadius.circular(6),
              ),
              // REC/PLAY runs past its plate, as the board draws it.
              child: OverflowBox(
                maxWidth: 98,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: AppText(
                    label,
                    maxLines: 1,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

/// One of the twelve colours, ringed and checked when it is the chosen one,
/// with the name of another pedal that already uses it underneath.
class PedalSwatch extends StatelessWidget {
  /// Creates a [PedalSwatch].
  const new({
    required this.number,
    required this.colour,
    required this.chosen,
    required this.onTap,
    this.usedBy,
    super.key,
  });

  /// Its place in the palette, from 1.
  final int number;

  /// The colour it gives.
  final PedalColor colour;

  /// Whether it is the colour in use.
  final bool chosen;

  /// Another pedal that already uses it.
  final String? usedBy;

  /// Chooses it.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final usedBy = this.usedBy;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: PressDim(
            child: FocusableTapTarget(
              semanticLabel: context.l10n.a11yPedalColourSwatch(number),
              selected: chosen,
              focusColor: context.stagePalette.focus,
              borderRadius: 14,
              onTap: onTap,
              child: Container(
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: pedalColorDisplay(colour.r, colour.g, colour.b),
                  borderRadius: BorderRadius.circular(14),
                  boxShadow: chosen
                      ? [
                          // The first is painted lowest.
                          BoxShadow(
                            color: context.stagePalette.ink,
                            spreadRadius: 7,
                          ),
                          BoxShadow(
                            color: context.stagePalette.ground,
                            spreadRadius: 4,
                          ),
                        ]
                      : null,
                ),
                child: chosen
                    ? SizedBox.square(
                        dimension: 20,
                        child: CustomPaint(
                          painter: PedalPageCheck(
                            colour: context.stagePalette.ground,
                          ),
                        ),
                      )
                    : null,
              ),
            ),
          ),
        ),
        if (usedBy != null)
          Positioned(
            left: 0,
            right: 0,
            bottom: -26,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: AppText(
                usedBy,
                maxLines: 1,
                style: TextStyle(fontSize: 16, color: context.stagePalette.dim),
              ),
            ),
          ),
      ],
    );
  }
}

/// The board's check, `M5 12l5 5 9-10`, 3 wide.
class PedalPageCheck extends CustomPainter {
  /// Creates a [PedalPageCheck].
  const new({required this.colour});

  /// The stroke's colour.
  final Color colour;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..scale(size.width / 24, size.height / 24)
      ..drawPath(
        Path()
          ..moveTo(5, 12)
          ..lineTo(10, 17)
          ..lineTo(19, 7),
        Paint()
          ..color = colour
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
  }

  @override
  bool shouldRepaint(PedalPageCheck oldDelegate) =>
      oldDelegate.colour != colour;
}

/// Back to default.
class PedalDefaultButton extends StatelessWidget {
  /// Creates a [PedalDefaultButton].
  const new({required this.onTap, super.key});

  /// Puts the default colour back.
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final label = context.l10n.pedalColoursDefault;
    return PressDim(
      child: FocusableTapTarget(
        semanticLabel: label,
        focusColor: context.stagePalette.focus,
        borderRadius: 12,
        onTap: onTap,
        child: Container(
          height: 64,
          padding: const EdgeInsets.symmetric(horizontal: 24),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: context.stagePalette.edge, width: 2),
          ),
          child: Center(
            widthFactor: 1,
            child: AppText(
              label,
              maxLines: 1,
              style: TextStyle(
                fontSize: 23,
                fontWeight: FontWeight.w700,
                color: context.stagePalette.soft,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
