import 'package:companion_ui/companion_ui.dart';
import 'package:material_ui/material_ui.dart';

/// A [title] with what it is about beside it, or under it on a phone.
class const TitledRow({
  required final String title,
  required final Widget child,

  /// Whether a screen reader says [title] before [child]. Something that has a
  /// name of its own does not need it.
  final bool isGroup = true,
  super.key,
}) extends StatelessWidget {
  static const double _titleWidth = 154;

  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final name = ExcludeSemantics(
      child: Text(
        title,
        style: context.type.label.copyWith(
          color: context.colors.label,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
    final what = isGroup
        ? Semantics(
            container: true,
            explicitChildNodes: true,
            label: title,
            child: child,
          )
        : child;
    return context.isWide
        ? Row(
            spacing: scale(16),
            children: [
              SizedBox(
                width: MediaQuery.textScalerOf(context)
                    .scale(scale(_titleWidth)),
                child: name,
              ),
              Expanded(child: what),
            ],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: scale(6),
            children: [name, what],
          );
  }
}
