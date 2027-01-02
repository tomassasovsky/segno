import 'package:companion/common/name_text.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:material_ui/material_ui.dart';

/// The number of a track, or the picture of anything else.
class const PlaceMark({
  /// That of a track, from 1. Null for what has an [icon].
  required final int? number,
  required final CompanionIcons? icon,
  required final Color color,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    return SizedBox(
      width: scale(36),
      child: Center(
        child: switch (icon) {
          final icon? => CompanionIcon(
            icon,
            size: scale(24),
            color: color,
            stroke: 1.8,
          ),
          null => Text(
            '${number ?? ''}',
            style: context.type.step.copyWith(
              color: color,
              fontSize: scale(20),
            ),
          ),
        },
      ),
    );
  }
}

/// An input, a track, an output or the like, to tap in a dialog.
class const PlaceTile({
  /// A [PlaceMark], in [color] or, where it [isOn], in the colour of words on
  /// it.
  required final Widget mark,
  required final String name,

  /// Whether [name] is the app's own.
  required final bool isOwn,
  required final Color color,
  required final VoidCallback onTap,

  /// Whether it is on. Null for a tile that switches nothing.
  final bool? isOn,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    final wide = context.isWide;
    final isOn = this.isOn;
    final isFilled = isOn ?? false;
    return CompanionTap(
      onTap: onTap,
      toggled: isOn,
      radius: context.spacing.tileCorner,
      ground: isFilled ? color : colors.option,
      minSize: Size(44, scale(60)),
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          scale(wide ? 12 : 6),
          scale(6),
          scale(wide ? 16 : 10),
          scale(6),
        ),
        child: Row(
          spacing: scale(10),
          children: [
            mark,
            Expanded(
              child: NameText(
                name,
                isOwn: isOwn,
                alignment: AlignmentDirectional.centerStart,
                maxLines: 2,
                style: context.type.button.copyWith(
                  color: isFilled ? colors.onInk : colors.ink,
                  fontSize: wide ? null : scale(14),
                ),
              ),
            ),
            if (isOn != null)
              SizedBox.square(
                dimension: scale(20),
                child: isOn
                    ? CompanionIcon(
                        CompanionIcons.check,
                        size: scale(20),
                        color: colors.onInk,
                        stroke: 2.6,
                      )
                    : null,
              ),
          ],
        ),
      ),
    );
  }
}
