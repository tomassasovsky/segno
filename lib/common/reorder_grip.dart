import 'package:material_ui/material_ui.dart';

/// Three lines at a row's start: a drag on them moves the row in the
/// [ReorderableListView] it is in, from the touch.
class ReorderGrip extends StatelessWidget {
  /// Creates a [ReorderGrip].
  const new({required this.index, required this.color, super.key});

  /// The row's place in the list.
  final int index;

  /// The lines' colour.
  final Color color;

  @override
  Widget build(BuildContext context) => ReorderableDragStartListener(
    index: index,
    child: ColoredBox(
      // The gaps between the lines take the touch too.
      color: Colors.transparent,
      child: SizedBox(
        width: 40,
        height: 64,
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 5,
          children: [
            for (var line = 0; line < 3; line++)
              Container(
                width: 24,
                height: 3,
                decoration: BoxDecoration(
                  color: color,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
          ],
        ),
      ),
    ),
  );
}
