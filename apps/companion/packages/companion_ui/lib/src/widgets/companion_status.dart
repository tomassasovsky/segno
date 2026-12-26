import 'package:companion_ui/src/theme/companion_look.dart';
import 'package:companion_ui/src/widgets/companion_tap.dart';
import 'package:material_ui/material_ui.dart';

/// A dot that says whether something is on. The words beside it say it too.
class StatusDot extends StatelessWidget {
  /// Creates a [StatusDot].
  const new({required this.on, this.color, this.size = 9, super.key});

  /// Whether it is on.
  final bool on;

  /// Its colour in place of green or grey.
  final Color? color;

  /// Its width.
  final double size;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: color ?? (on ? colors.on : colors.off),
      ),
      child: SizedBox.square(dimension: context.scale(size)),
    );
  }
}

/// Whether the console is on, in words. A tap leads to the connection.
class ConsoleStatus extends StatelessWidget {
  /// Creates a [ConsoleStatus].
  const new({
    required this.on,
    required this.label,
    required this.onTap,
    super.key,
  });

  /// Whether it is on and answers.
  final bool on;

  /// The words.
  final String label;

  /// What a tap does.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => CompanionTap(
    onTap: onTap,
    radius: context.spacing.pill,
    child: Padding(
      padding: EdgeInsets.symmetric(horizontal: context.scale(17)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        spacing: context.scale(9),
        children: [
          StatusDot(on: on, size: 11),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodyMedium
                  ?.copyWith(color: context.colors.sub),
            ),
          ),
        ],
      ),
    ),
  );
}
