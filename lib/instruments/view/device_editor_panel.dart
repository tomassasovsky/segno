import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/control/view/pedal_setup/pedal_choice_picker.dart';
import 'package:segno/instruments/cubit/device_editor_cubit.dart';
import 'package:segno/instruments/view/device_editor_layout.dart';
import 'package:segno/instruments/view/instrument_panel_widgets.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/theme/theme.dart';

/// The panel's scrolling, with a scrollbar that stays while there is more
/// to see.
class EditorPanelScroll extends StatefulWidget {
  /// Creates an [EditorPanelScroll].
  const new({required this.child, super.key});

  /// What scrolls.
  final Widget child;

  @override
  State<EditorPanelScroll> createState() => _EditorPanelScrollState();
}

class _EditorPanelScrollState extends State<EditorPanelScroll> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ScrollbarTheme(
    // In the lane right of the last column, off the panel's border.
    data: ScrollbarTheme.of(context).copyWith(
      crossAxisMargin: 10,
      mainAxisMargin: 16,
      thickness: const WidgetStatePropertyAll(10),
      radius: const Radius.circular(5),
      thumbColor: WidgetStatePropertyAll(context.surface.panelSliderFill),
    ),
    child: Scrollbar(
      controller: _scroll,
      thumbVisibility: true,
      child: SingleChildScrollView(controller: _scroll, child: widget.child),
    ),
  );
}

/// One tab's rows: each named on the left, its controls in five columns.
class EditorRows extends StatelessWidget {
  /// Creates an [EditorRows].
  const new({
    required this.layout,
    required this.rows,
    required this.state,
    this.more = false,
    this.onRow,
    super.key,
  });

  /// The device's layout.
  final DeviceEditorLayout layout;

  /// The rows, top to bottom.
  final List<EditorRow> rows;

  /// Opens a row: its name is then a button. Null for plain names. A row
  /// without a name goes on from the one above.
  final ValueChanged<EditorRow>? onRow;

  /// Whether the rows show what More settings adds.
  final bool more;

  /// What the controls show.
  final DeviceEditorState state;

  /// The panel's width.
  static const double width = 1848;

  /// One row's height, its label row included.
  static const double rowPitch = 124;

  /// How far under the tabs' top the panel starts.
  static const double panelTop = 88;

  /// The left edge of column [column] in the panel.
  static double leftOf(int column) =>
      columnsLeft - 1 + column * (columnWidth + gap);

  /// The panel's height for [rows] rows.
  static double heightOf(int rows) => 36 + rows * rowPitch;

  /// The first column's left edge in the panel.
  static const double columnsLeft = 257;

  /// One column's width.
  static const double columnWidth = 292;

  /// The gap between columns.
  static const double gap = 24;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    return SizedBox(
      width: EditorRows.width - 2,
      height: EditorRows.heightOf(rows.length) - 2,
      child: Stack(
        children: [
          for (final (i, row) in rows.indexed) ...[
            Positioned(
              left: 32,
              top: 72 + i * EditorRows.rowPitch,
              height: LoopSlider.height,
              width: columnsLeft - (onRow == null ? 40 : 56),
              child: switch (onRow) {
                _ when row.label.isEmpty => const SizedBox.shrink(),
                null => Align(
                  alignment: Alignment.centerLeft,
                  child: PanelText(
                    l10n.deviceEditorRow(row.label),
                    size: 24,
                    color: surface.panelQuiet,
                  ),
                ),
                final onRow => PanelButton(
                  key: Key('editor_row_${row.label}'),
                  height: LoopSlider.height,
                  tone: PanelButtonTone.quiet,
                  padding: 14,
                  alignStart: true,
                  fontSize: 21,
                  label: l10n.deviceEditorRow(row.label),
                  onTap: () => onRow(row),
                ),
              },
            ),
            for (final control in row.shown(all: more))
              if (state.parameter(control.parameter) case final parameter?
                  when editorShows(control, state.values))
                Positioned(
                  left: leftOf(control.column),
                  top: 37 + i * EditorRows.rowPitch,
                  child: EditorControlView(
                    key: Key('editor_control_${control.parameter}'),
                    layout: layout,
                    control: control,
                    parameter: parameter,
                    value: state.valueOf(parameter),
                  ),
                ),
          ],
        ],
      ),
    );
  }
}

/// One control: its label (and a slider's readout) over the control.
class EditorControlView extends StatelessWidget {
  /// Creates an [EditorControlView].
  const new({
    required this.layout,
    required this.control,
    required this.parameter,
    required this.value,
    super.key,
  });

  /// The device's layout.
  final DeviceEditorLayout layout;

  /// The control.
  final EditorControl control;

  /// The parameter it edits.
  final AbletonParameter parameter;

  /// What the parameter plays.
  final double value;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final width =
        control.span * EditorRows.columnWidth +
        (control.span - 1) * EditorRows.gap;
    final label = l10n.deviceEditorControl(control.label);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      // The encoder's focus brings the name into sight too, not only the
      // control under it.
      onFocusChange: (focused) {
        if (!focused) return;
        for (final edge in const [
          ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
          ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        ]) {
          Scrollable.ensureVisible(context, alignmentPolicy: edge);
        }
      },
      child: SizedBox(
        width: width,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              height: 26,
              child: Row(
                children: [
                  Expanded(child: PanelText(label, size: 21)),
                  if (control.kind == EditorControlKind.slider)
                    PanelText(
                      control.readout(value),
                      size: 20,
                      mono: true,
                      color: surface.panelValue,
                    ),
                ],
              ),
            ),
            const SizedBox(height: 9),
            SizedBox(
              height: LoopSlider.height,
              child: switch (control.kind) {
                EditorControlKind.slider => _Slider(
                  control: control,
                  parameter: parameter,
                  value: value,
                  width: width,
                  label: label,
                ),
                EditorControlKind.picker => _Picker(
                  layout: layout,
                  control: control,
                  value: value,
                  width: width,
                  label: label,
                ),
                EditorControlKind.selector => _Selector(
                  layout: layout,
                  control: control,
                  value: value,
                  width: width,
                ),
                EditorControlKind.check => _Check(
                  layout: layout,
                  control: control,
                  value: value,
                  label: label,
                ),
                EditorControlKind.stepper => _Stepper(
                  control: control,
                  parameter: parameter,
                  value: value,
                  label: label,
                ),
              },
            ),
          ],
        ),
      ),
    );
  }
}

/// A number: the panel slider over the parameter's range, on its scale.
/// Moving drafts it, letting go writes it, Back mid-edit drops it, and a
/// double tap writes the device's own default.
class _Slider extends StatelessWidget {
  const new({
    required this.control,
    required this.parameter,
    required this.value,
    required this.width,
    required this.label,
  });

  final EditorControl control;
  final AbletonParameter parameter;
  final double value;
  final double width;
  final String label;

  double _valueAt(double position) =>
      editorValueAt(control, position, min: parameter.min, max: parameter.max);

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<DeviceEditorCubit>();
    return LoopSlider(
      tone: LoopSliderTone.panel,
      width: width,
      value: editorPosition(
        control,
        value,
        min: parameter.min,
        max: parameter.max,
      ),
      semanticLabel: label,
      semanticValueBuilder: (p) => control.readout(_valueAt(p)),
      onChanged: (p) => cubit.move(control.parameter, _valueAt(p)),
      onChangeEnd: (p) =>
          unawaited(cubit.commit(control.parameter, _valueAt(p))),
      onEditCancel: (_) => cubit.cancel(),
      fillFrom: control.fromMiddle ? 0.5 : 0,
      keyboardStep: control.fromMiddle ? 0.005 : 0.01,
      onDoubleTap: () =>
          unawaited(cubit.commit(control.parameter, parameter.defaultValue)),
    );
  }
}

/// Sets [mode] to option [value]. A mode hides the other modes' controls: one
/// of them being dragged would never be let go.
void _setMode(
  DeviceEditorCubit cubit,
  DeviceEditorLayout layout,
  EditorControl mode,
  int value,
) {
  if (cubit.state.moving case final moving?
      when layout.hides(mode, value, moving)) {
    cubit.dropMove();
  }
  unawaited(cubit.commit(mode.parameter, value * 1));
}

/// A choice of more than four: the option's name, opening the list.
class _Picker extends StatelessWidget {
  const new({
    required this.layout,
    required this.control,
    required this.value,
    required this.width,
    required this.label,
  });

  final DeviceEditorLayout layout;
  final EditorControl control;
  final double value;
  final double width;
  final String label;

  Future<void> _choose(BuildContext context) async {
    final l10n = context.l10n;
    final cubit = context.read<DeviceEditorCubit>();
    final names = control.options(l10n);
    final chosen = await showPedalChoicePicker<int>(
      context,
      title: label,
      current: value.round(),
      groups: [
        PedalChoiceGroup(
          label: label,
          id: control.parameter,
          choices: [
            for (var i = 0; i < names.length; i++)
              PedalChoice(value: i, label: names[i], id: '$i'),
          ],
        ),
      ],
    );
    if (chosen != null) _setMode(cubit, layout, control, chosen.value);
  }

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final names = control.options(context.l10n);
    final name = names[value.round().clamp(0, names.length - 1)];
    return PanelButton(
      width: width,
      height: LoopSlider.height,
      padding: 20,
      alignStart: true,
      semanticLabel: '$label, $name',
      onTap: () => unawaited(_choose(context)),
      child: Row(
        children: [
          Expanded(child: PanelText(name, size: 22)),
          Icon(LucideIcons.chevronRight, size: 22, color: surface.frameText),
        ],
      ),
    );
  }
}

/// A choice of four or fewer: the segmented selector.
class _Selector extends StatelessWidget {
  const new({
    required this.layout,
    required this.control,
    required this.value,
    required this.width,
  });

  final DeviceEditorLayout layout;
  final EditorControl control;
  final double value;
  final double width;

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<DeviceEditorCubit>();
    final names = control.options(context.l10n);
    final count = names.length;
    return PanelSegment<int>(
      height: LoopSlider.height,
      values: [for (var i = 0; i < count; i++) i],
      widths: [for (var i = 0; i < count; i++) (width - 10) / count],
      labelOf: (i) => names[i],
      keyOf: (i) => Key('editor_option_${control.parameter}_$i'),
      selected: value.round(),
      onSelected: (i) => _setMode(cubit, layout, control, i),
    );
  }
}

/// A switch: the check square with On or Off.
class _Check extends StatelessWidget {
  const new({
    required this.layout,
    required this.control,
    required this.value,
    required this.label,
  });

  final DeviceEditorLayout layout;
  final EditorControl control;
  final double value;
  final String label;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final cubit = context.read<DeviceEditorCubit>();
    final on = value >= 0.5;
    return Row(
      children: [
        PanelButton(
          width: LoopSlider.height,
          height: LoopSlider.height,
          tone: on ? PanelButtonTone.selected : PanelButtonTone.quiet,
          selected: on,
          icon: on ? LucideIcons.check : null,
          semanticLabel: label,
          onTap: () => _setMode(cubit, layout, control, on ? 0 : 1),
        ),
        const SizedBox(width: 16),
        PanelText(
          on ? l10n.toggleOn : l10n.toggleOff,
          size: 21,
          color: on ? surface.frameText : surface.panelQuiet,
        ),
      ],
    );
  }
}

/// A whole number: minus and plus with the value between them.
class _Stepper extends StatelessWidget {
  const new({
    required this.control,
    required this.parameter,
    required this.value,
    required this.label,
  });

  final EditorControl control;
  final AbletonParameter parameter;
  final double value;
  final String label;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final cubit = context.read<DeviceEditorCubit>();
    final step = value.roundToDouble();
    return Row(
      children: [
        PanelButton(
          key: const Key('editor_step_down'),
          width: 48,
          height: 48,
          tone: PanelButtonTone.quiet,
          icon: LucideIcons.minus,
          semanticLabel: '$label, ${l10n.deviceEditorStepDown}',
          onTap: step > parameter.min
              ? () => unawaited(cubit.commit(control.parameter, step - 1))
              : null,
        ),
        Expanded(
          child: PanelText(
            control.readout(value),
            size: 20,
            mono: true,
            color: surface.panelValue,
            align: TextAlign.center,
          ),
        ),
        PanelButton(
          key: const Key('editor_step_up'),
          width: 48,
          height: 48,
          tone: PanelButtonTone.quiet,
          icon: LucideIcons.plus,
          semanticLabel: '$label, ${l10n.deviceEditorStepUp}',
          onTap: step < parameter.max
              ? () => unawaited(cubit.commit(control.parameter, step + 1))
              : null,
        ),
      ],
    );
  }
}
