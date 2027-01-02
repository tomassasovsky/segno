import 'package:companion_ui/companion_ui.dart';
import 'package:material_ui/material_ui.dart';

/// Some settings that belong together, under a [title].
class const LoopCard({
  required final String title,
  required final List<Widget> children,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: context.colors.card,
        borderRadius: BorderRadius.circular(scale(18)),
      ),
      child: Padding(
        padding: context.isWide
            ? EdgeInsets.all(scale(20)).copyWith(top: scale(18))
            : EdgeInsets.all(scale(16)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: scale(18),
          children: [
            Semantics(
              header: true,
              child: Text(
                title,
                style: context.type.dialog.copyWith(fontSize: scale(20)),
              ),
            ),
            ...children,
          ],
        ),
      ),
    );
  }
}

/// One setting: its [title], what sets it, and under it what that does.
class const LoopField({
  required final String title,
  required final List<Widget> children,
  final String? help,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: context.spacing.gap,
      children: [
        ExcludeSemantics(
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: scale(24)),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              heightFactor: 1,
              child: Text(
                title,
                style: context.type.label.copyWith(
                  fontSize: scale(15),
                  color: colors.sub,
                ),
              ),
            ),
          ),
        ),
        Semantics(
          container: true,
          explicitChildNodes: true,
          label: title,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: context.spacing.gap,
            children: children,
          ),
        ),
        if (help case final help?)
          Text(help, style: context.type.small.copyWith(color: colors.dim)),
      ],
    );
  }
}
