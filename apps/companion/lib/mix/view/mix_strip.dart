import 'dart:math' as math;

import 'package:companion/common/name_text.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:material_ui/material_ui.dart';

/// One strip of the mixer: a column on a tablet, a row on a phone.
class const MixStrip({
  /// Over the fader, or beside it in a row.
  required final Widget top,

  /// How wide [top] is in a row.
  required final double topWidth,
  required final Widget level,

  /// Only a column has it. Its room stays free without one.
  required final Widget? pan,
  required final Widget name,
  super.key,
}) extends StatelessWidget {
  static const double _rowPadding = 5;

  /// How low a row may get: the two lines of its name have to fit, and a level
  /// that a finger can grab.
  static double minRowHeight(BuildContext context) =>
      math.max(
        MediaQuery.textScalerOf(context).scale(context.scale(40)),
        LevelFader.leastLyingHeightOf(context),
      ) +
      2 * _rowPadding;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: context.colors.column,
      borderRadius: BorderRadius.circular(context.spacing.tileCorner),
    ),
    child: context.isWide
        ? Padding(
            padding: const EdgeInsets.fromLTRB(8, 8, 8, 0),
            child: Column(
              spacing: 8,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(height: context.scale(50), child: top),
                Expanded(child: level),
                pan ?? SizedBox(height: PanSlider.heightOf(context)),
                name,
              ],
            ),
          )
        : Padding(
            padding: const EdgeInsets.all(_rowPadding),
            child: Row(
              spacing: 4,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(width: context.scale(80), child: name),
                Expanded(child: level),
                SizedBox(width: topWidth, child: top),
              ],
            ),
          ),
  );
}

/// The name of a strip and a word under it. It mutes the strip, and brings it
/// in.
class const MixStripName({
  required final String name,

  /// Whether the app gave the name, and not the player.
  final bool isOwnName = false,

  /// How it stands, and the colour of that. Without it nothing is said.
  final String? word,
  final Color? color,

  /// Whether nothing is heard of it, which dims its name.
  final bool isOff = false,

  /// What a tap does, for a screen reader.
  final String? label,

  /// Null when a tap does nothing.
  final VoidCallback? onTap,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final wide = context.isWide;
    return CompanionTap(
      onTap: onTap,
      label: label,
      toggled: onTap == null ? null : !isOff,
      // The word under the name says why it does nothing.
      disabledOpacity: 1,
      radius: 10,
      minSize: Size(44, context.scale(wide ? 62 : 44)),
      child: Center(
        widthFactor: 1,
        heightFactor: 1,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            NameText(
              name,
              isOwn: isOwnName,
              style: context.type.name.copyWith(
                color: isOff ? colors.dim : colors.ink,
                fontSize: wide ? null : context.scale(16),
              ),
            ),
            if (word case final word?)
              FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  word,
                  style: context.type.caption.copyWith(color: color),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
