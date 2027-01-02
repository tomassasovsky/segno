import 'dart:math' as math;

import 'package:companion/l10n/l10n.dart';
import 'package:companion/pedals/board/board_plan.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:material_ui/material_ui.dart';

/// Says under the speaker of all tracks why nothing there turns.
class const OwnOutputsNote({super.key}) extends StatelessWidget {
  static const double _side = 16;

  static TextStyle _styleOf(BuildContext context) =>
      context.type.small.copyWith(color: context.colors.dim);

  /// The height it takes, in as many lines as it needs.
  static double heightOf(BuildContext context) {
    final painter = TextPainter(
      text: TextSpan(
        text: context.l10n.soundsOwnOutputs,
        style: DefaultTextStyle.of(context).style.merge(_styleOf(context)),
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
    )..layout(maxWidth: BoardPlan.speakerWidth - 2 * _side);
    final height = painter.height.ceilToDouble();
    painter.dispose();
    return math.max(context.scale(48), height);
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: _side),
    child: Center(
      child: Text(
        context.l10n.soundsOwnOutputs,
        textAlign: TextAlign.center,
        style: _styleOf(context),
      ),
    ),
  );
}
