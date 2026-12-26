import 'package:companion_ui/src/widgets/focus_ring.dart';
import 'package:material_ui/material_ui.dart';

/// Anything that a tap answers to: a tile, a row, a square of a grid. The
/// buttons and the tabs are made of it.
class CompanionTap extends StatelessWidget {
  /// Creates a [CompanionTap].
  const new({
    required this.onTap,
    required this.radius,
    required this.child,
    this.label,
    this.selected,
    this.toggled,
    this.ground = Colors.transparent,
    this.disabledOpacity = .38,
    this.minSize = const Size.square(44),
    super.key,
  });

  /// What a tap does. Null when it cannot be tapped now.
  final VoidCallback? onTap;

  /// What a screen reader says, in place of the text in [child].
  final String? label;

  /// Whether it is the chosen one of several. Null when nothing is chosen.
  final bool? selected;

  /// Whether what it switches is on. Null when it switches nothing.
  final bool? toggled;

  /// What it lies on.
  final Color ground;

  /// Its corner.
  final double radius;

  /// How much of it shows while it cannot be tapped.
  final double disabledOpacity;

  /// The least room it takes: 44 each way, unless what is around it gives more.
  final Size minSize;

  /// What is in it.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(radius),
    );
    return MergeSemantics(
      child: Semantics(
        button: true,
        enabled: onTap != null,
        selected: selected,
        toggled: toggled,
        label: label,
        child: FocusRing(
          radius: radius,
          child: Opacity(
            opacity: onTap == null ? disabledOpacity : 1,
            child: Material(
              color: ground,
              shape: shape,
              child: InkWell(
                customBorder: shape,
                onTap: onTap,
                // The ring says it.
                focusColor: Colors.transparent,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    minWidth: minSize.width,
                    minHeight: minSize.height,
                  ),
                  child: ExcludeSemantics(
                    excluding: label != null,
                    child: child,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
