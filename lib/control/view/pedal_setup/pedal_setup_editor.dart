import 'package:material_ui/material_ui.dart';
import 'package:segno/theme/theme.dart';

/// The selected pedal group's name beside its colour fields, on LED colors.
///
/// The pen's `selected-editor`: the name on the left at a fixed place, the
/// fields filling the rest of the row.
class PedalSetupEditorFrame extends StatelessWidget {
  /// Creates a [PedalSetupEditorFrame].
  const new({
    required this.title,
    required this.top,
    required this.child,
    super.key,
  });

  /// What the selected control is called.
  final String title;

  /// Where the editing area starts inside the box. Its own, because the two
  /// contexts edit blocks of different heights.
  final double top;

  /// The editing area.
  final Widget child;

  /// The box's height. It takes its parent's width, the page's content box.
  static const double height = 212;

  /// The pen's inset before the fields, which take the rest of the width.
  static const double fieldsLeft = 332;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return SizedBox(
      height: height,
      child: Stack(
        children: [
          Positioned(
            left: 0,
            top: 96,
            width: fieldsLeft - 32,
            child: AppText(
              title,
              key: const Key('pedal_setup_selected'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: surface.textPrimary,
                fontSize: 34,
                height: 1,
              ),
            ),
          ),
          Positioned(left: fieldsLeft, right: 0, top: top, child: child),
        ],
      ),
    );
  }
}
