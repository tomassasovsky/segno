import 'package:material_ui/material_ui.dart';
import 'package:segno/settings/view/setup_kit.dart';

/// One option of a [MidiChoiceGrid].
class MidiChoice<T> {
  /// Creates a [MidiChoice].
  const new({
    required this.value,
    required this.id,
    required this.label,
    this.detail,
  });

  /// What choosing it means.
  final T value;

  /// A stable key fragment.
  final String id;

  /// What it is called.
  final String label;

  /// A line under the name saying what it does, or `null`.
  final String? detail;
}

/// A whole-page grid of choices, three across, as Setup's option tiles: the
/// receive channel and the message format.
class MidiChoiceGrid<T> extends StatelessWidget {
  /// Creates a [MidiChoiceGrid].
  const new({
    required this.choices,
    required this.selected,
    required this.onPick,
    required this.keyPrefix,
    super.key,
  });

  /// The choices, in reading order.
  final List<MidiChoice<T>> choices;

  /// The current choice.
  final T selected;

  /// Makes a choice.
  final ValueChanged<T> onPick;

  /// Each choice's key is this prefix and its id.
  final String keyPrefix;

  @override
  Widget build(BuildContext context) => GridView.builder(
    padding: EdgeInsets.zero,
    gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: 3,
      mainAxisSpacing: 12,
      crossAxisSpacing: 12,
      mainAxisExtent: 100,
    ),
    itemCount: choices.length,
    itemBuilder: (context, index) {
      final choice = choices[index];
      return SetupOption(
        key: Key('${keyPrefix}_${choice.id}'),
        label: choice.label,
        sub: choice.detail,
        selected: choice.value == selected,
        autofocus: choice.value == selected,
        onTap: () => onPick(choice.value),
      );
    },
  );
}
