import 'package:companion_ui/companion_ui.dart';
import 'package:material_ui/material_ui.dart';

/// The button under a speaker that leads to where something plays.
class const OutputsPill({
  /// For a screen reader.
  required final String label,
  required final VoidCallback onTap,

  /// What it says, from left to right.
  required final List<Widget> children,
  super.key,
}) extends StatelessWidget {
  /// The height it takes.
  static double heightOf(BuildContext context) => context.scale(44);

  @override
  Widget build(BuildContext context) => Center(
    child: DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(context.spacing.pill),
        border: Border.all(color: const Color(0x14FFFFFF)),
      ),
      child: CompanionTap(
        onTap: onTap,
        label: label,
        radius: context.spacing.pill,
        ground: context.colors.card,
        minSize: Size(44, heightOf(context)),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: context.scale(16)),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            spacing: context.scale(6),
            children: children,
          ),
        ),
      ),
    ),
  );
}
