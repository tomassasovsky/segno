import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/common/sheet_scroll_fade.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_action_labels.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/control/view/action_chooser/action_chooser.dart';
import 'package:segno/l10n/l10n.dart';

/// One offered choice.
class PedalChoice<T> {
  /// Creates a [PedalChoice].
  const new({
    required this.value,
    required this.label,
    required this.id,
    this.detail,
  });

  /// What choosing this resolves to.
  final T value;

  /// What the button says.
  final String label;

  /// The short line under it, for a name that does not explain itself.
  final String? detail;

  /// The widget-key fragment for this choice, so a test can aim at a row
  /// without depending on its localized label.
  final String id;
}

/// A heading and the choices under it.
class PedalChoiceGroup<T> {
  /// Creates a [PedalChoiceGroup].
  const new({required this.label, required this.id, required this.choices});

  /// The heading. A picker with one group never draws it.
  final String label;

  /// The widget-key fragment for the heading's tab.
  final String id;

  /// The choices, in catalogue order.
  final List<PedalChoice<T>> choices;
}

/// What [showPedalChoicePicker] resolves to: a choice, or nothing when it was
/// dismissed.
///
/// A wrapper rather than a bare `T?`, because `null` is a legitimate choice
/// here — it is how "None" is spelled — and a picker that could not tell
/// "the user picked None" from "the user backed out" would clear an
/// assignment every time someone changed their mind.
class PedalChoiceResult<T> {
  /// Creates a [PedalChoiceResult].
  const new(this.value);

  /// The chosen value.
  final T value;
}

/// Opens a sheet of choices over the page, with a tile per group over them
/// when there is more than one. The sheet is as tall as its longest group
/// needs, so showing another group does not resize it.
Future<PedalChoiceResult<T>?> showPedalChoicePicker<T>(
  BuildContext context, {
  required String title,
  required List<PedalChoiceGroup<T>> groups,
  required T current,
}) => showSystemSheet<PedalChoiceResult<T>>(
  context,
  builder: (context) =>
      _PedalChoicePicker<T>(title: title, groups: groups, current: current),
);

class _PedalChoicePicker<T> extends StatefulWidget {
  const new({required this.title, required this.groups, required this.current});

  final String title;
  final List<PedalChoiceGroup<T>> groups;
  final T current;

  @override
  State<_PedalChoicePicker<T>> createState() => _PedalChoicePickerState<T>();
}

class _PedalChoicePickerState<T> extends State<_PedalChoicePicker<T>> {
  /// The open group. Seeded to the one holding the current choice, so a
  /// picker opens showing what the control already does rather than on a
  /// heading the user then has to leave.
  late int _group = math.max(
    0,
    widget.groups.indexWhere(
      (group) => group.choices.any((choice) => choice.value == widget.current),
    ),
  );

  static const double _width = 1400;
  static const int _columns = 3;
  static const double _rowHeight = 80;
  static const double _gap = 14;

  /// The rows shown at once; more scroll inside the sheet.
  static const int _shown = 6;

  @override
  Widget build(BuildContext context) {
    final groups = widget.groups;
    final choices = groups[_group].choices;
    final longest = groups
        .map((group) => group.choices.length)
        .reduce(math.max);
    final rows = math.min(_shown, (longest / _columns).ceil());
    return SystemSheet(
      key: const Key('pedal_choice_picker'),
      width: _width,
      title: widget.title,
      actions: [
        SystemButton(
          key: const Key('pedal_choice_close'),
          label: context.l10n.pedalSetupCancel,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 24,
        children: [
          if (groups.length > 1)
            SizedBox(
              height: 64,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: groups.length,
                separatorBuilder: (_, _) => const SizedBox(width: _gap),
                itemBuilder: (context, i) => SizedBox(
                  width: 260,
                  child: BoardOption(
                    key: Key('pedal_choice_group_${groups[i].id}'),
                    label: groups[i].label,
                    selected: i == _group,
                    onTap: () => setState(() => _group = i),
                  ),
                ),
              ),
            ),
          SizedBox(
            height: rows * _rowHeight + (rows - 1) * _gap,
            child: SheetScrollFade(
              child: GridView.builder(
                key: ValueKey(_group),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: _columns,
                  mainAxisSpacing: _gap,
                  crossAxisSpacing: _gap,
                  mainAxisExtent: _rowHeight,
                ),
                itemCount: choices.length,
                itemBuilder: (context, i) => BoardOption(
                  key: Key('pedal_choice_${choices[i].id}'),
                  label: choices[i].label,
                  sub: choices[i].detail,
                  selected: choices[i].value == widget.current,
                  minHeight: _rowHeight,
                  onTap: () =>
                      Navigator.of(context)
                          .pop(PedalChoiceResult<T>(choices[i].value)),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Opens the shared action catalogue on [current], in the action chooser
/// (CustomChooser), None its header button.
///
/// The one place the catalogue is turned into a picker, so the built-in map
/// and the external jacks offer the same actions in the same groups under the
/// same headings. A surface that built its own list would drift from this one
/// the first time an action was added. The instruments come from the rig
/// (#1197): each offers its notes and its sustain, While held or Latch.
///
/// Returns the chosen action wrapped, `null` inside the wrapper for None, and
/// `null` itself when the picker was dismissed.
Future<PedalChoiceResult<ControlAction?>?> showControlActionPicker(
  BuildContext context, {
  required String title,
  required ControlAction? current,
  required List<String> trackNames,
}) {
  final l10n = context.l10n;
  final rig = context.read<ControlCubit>().state.rig;
  final instruments = instrumentActions(rig.instrumentNotes);
  return showActionChooser<ControlAction>(
    context,
    title: title,
    current: current,
    groups: [
      for (final group in controlActionGroups())
        PedalChoiceGroup(
          label: controlActionGroupLabel(l10n, group),
          id: group.name,
          choices: [
            for (final action in controlActionsIn(group))
              PedalChoice(
                value: action,
                id: action.key,
                label: controlActionLabel(l10n, trackNames, action),
                detail: controlActionDetail(l10n, action),
              ),
          ],
        ),
      if (instruments.isNotEmpty)
        PedalChoiceGroup(
          label: controlActionGroupLabel(l10n, ControlActionGroup.instruments),
          id: ControlActionGroup.instruments.name,
          choices: [
            for (final action in instruments)
              PedalChoice(
                value: action,
                id: action.key,
                label: controlActionLabel(
                  l10n,
                  trackNames,
                  action,
                  instruments: rig.instrumentNames,
                ),
                detail: controlActionDetail(l10n, action),
              ),
          ],
        ),
    ],
  );
}
