import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/control/view/pedal_setup/pedal_choice_picker.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/instruments/cubit/device_editor_cubit.dart';
import 'package:segno/instruments/cubit/instruments_cubit.dart';
import 'package:segno/instruments/view/drift_editor_layout.dart';
import 'package:segno/instruments/view/instrument_keyboard.dart';
import 'package:segno/instruments/view/instrument_panel_widgets.dart';
import 'package:segno/instruments/view/silent_reasons.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_frame.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/theme/theme.dart';

/// The device editor (SEG-109 P6, pen 54 `Drift editor`): a full screen
/// reached from Edit sound, with Drift's controls in seven tabs, the
/// feedback line, and the touch keyboard on demand. Back returns to the
/// Instruments page.
class DeviceEditorPage extends StatefulWidget {
  /// Creates a [DeviceEditorPage].
  const new({super.key});

  /// The editor for instrument [instrumentId], over the Instruments page
  /// whose cubit [context] reads: its keyboard plays through it.
  static Route<void> route(BuildContext context, String instrumentId) {
    final instruments = context.read<InstrumentsCubit>();
    return MaterialPageRoute<void>(
      builder: (_) => MultiBlocProvider(
        providers: [
          BlocProvider.value(value: instruments),
          BlocProvider(
            create: (context) => DeviceEditorCubit(
              settings: context.read<InstrumentSettings>(),
              instrumentId: instrumentId,
            ),
          ),
        ],
        child: const DeviceEditorPage(),
      ),
    );
  }

  /// The panel's left edge in the frame's content box.
  static const double panelLeft = 0;

  /// The panel's top in the content box.
  static const double panelTop = 236;

  /// The panel's width.
  static const double panelWidth = 1848;

  /// One row's height, its label row included.
  static const double rowPitch = 124;

  /// The panel's height for [rows] rows.
  static double panelHeight(int rows) => 36 + rows * rowPitch;

  @override
  State<DeviceEditorPage> createState() => _DeviceEditorPageState();
}

class _DeviceEditorPageState extends State<DeviceEditorPage> {
  DriftTab _tab = DriftTab.oscillators;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<DeviceEditorCubit>().state;
    final instrument = state.instrument;
    final sound = state.sound;
    final cubit = context.read<DeviceEditorCubit>();
    final rows = driftRows(_tab);
    // With the keyboard shown a tab has room for three rows; a longer one
    // scrolls in its panel.
    final shownRows = state.keyboard && rows.length > 3 ? 3 : rows.length;
    final panelHeight = DeviceEditorPage.panelHeight(shownRows);
    final panelBottom = DeviceEditorPage.panelTop + panelHeight;
    return BlocListener<DeviceEditorCubit, DeviceEditorState>(
      listenWhen: (a, b) => a.instrument != null && b.instrument == null,
      // The instrument was removed or given another sound: nothing is
      // left to edit.
      // The editor's own route goes, with anything open over it (an option
      // list).
      listener: (context, _) {
        final route = ModalRoute.of(context);
        if (route == null || !route.isActive) return;
        Navigator.of(context)
          ..popUntil((r) => r == route)
          ..pop();
      },
      child: Scaffold(
        body: LoopSettingsFrame(
          crumb: l10n.settingsCrumb(l10n.instrumentsTitle),
          title: sound?.presetName ?? '',
          titleRight: 240,
          onBack: () => Navigator.of(context).maybePop(),
          onStage: () =>
              Navigator.of(context).popUntil((route) => route.isFirst),
          children: [
            if (instrument != null && sound != null) ...[
              Positioned(
                left: DeviceEditorPage.panelLeft,
                top: 106,
                child: PanelText(
                  l10n.driftEditorSubtitle(sound.device, instrument.name),
                  key: const Key('drift_subtitle'),
                  size: 20,
                  color: context.surface.frameCrumb,
                ),
              ),
              Positioned(
                right: 0,
                top: 44,
                child: PanelButton(
                  key: const Key('drift_keyboard'),
                  width: 200,
                  tone: state.keyboard
                      ? PanelButtonTone.selected
                      : PanelButtonTone.quiet,
                  selected: state.keyboard,
                  label: l10n.driftEditorKeyboard,
                  onTap: cubit.toggleKeyboard,
                ),
              ),
              Positioned(
                left: DeviceEditorPage.panelLeft,
                top: 148,
                child: _Tabs(
                  selected: _tab,
                  onSelected: (tab) {
                    // A slider dragged on the tab being left would never be
                    // let go.
                    cubit.dropMove();
                    setState(() => _tab = tab);
                  },
                ),
              ),
              Positioned(
                left: DeviceEditorPage.panelLeft,
                top: DeviceEditorPage.panelTop,
                child: PanelBox(
                  key: ValueKey(_tab),
                  width: DeviceEditorPage.panelWidth,
                  height: panelHeight,
                  child: SingleChildScrollView(
                    child: _TabPanel(rows: rows, state: state),
                  ),
                ),
              ),
              Positioned(
                left: DeviceEditorPage.panelLeft + 33,
                right: 33 - DeviceEditorPage.panelLeft,
                top: panelBottom + (state.keyboard ? 14 : 26),
                height: 40,
                child: _EditorFeedback(instrument: instrument, state: state),
              ),
              if (state.keyboard)
                Positioned(
                  left: 319,
                  top: panelBottom + 52,
                  child: const InstrumentKeyboard(drums: false),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The seven tabs, the selected one filled and focused.
class _Tabs extends StatefulWidget {
  const new({required this.selected, required this.onSelected});

  final DriftTab selected;
  final ValueChanged<DriftTab> onSelected;

  @override
  State<_Tabs> createState() => _TabsState();
}

class _TabsState extends State<_Tabs> {
  final _focus = FocusNode(debugLabel: 'drift_tab');

  @override
  void initState() {
    super.initState();
    _focusSoon();
  }

  @override
  void didUpdateWidget(_Tabs oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.selected != widget.selected) _focusSoon();
  }

  void _focusSoon() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) _focus.requestFocus();
  });

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final selected = widget.selected;
    return Row(
      children: [
        for (final (i, tab) in DriftTab.values.indexed)
          Padding(
            padding: EdgeInsets.only(left: i == 0 ? 0 : 12),
            child: PanelButton(
              key: Key('drift_tab_${tab.name}'),
              padding: 30,
              focusNode: tab == selected ? _focus : null,
              selected: tab == selected,
              tone: tab == selected
                  ? PanelButtonTone.selected
                  : PanelButtonTone.plain,
              label: l10n.driftTab(tab.name),
              onTap: () => widget.onSelected(tab),
            ),
          ),
      ],
    );
  }
}

/// One tab's rows: each named on the left, its controls in five columns.
class _TabPanel extends StatelessWidget {
  const new({required this.rows, required this.state});

  final List<DriftRow> rows;
  final DeviceEditorState state;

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
      width: DeviceEditorPage.panelWidth - 2,
      height: DeviceEditorPage.panelHeight(rows.length) - 2,
      child: Stack(
        children: [
          for (final (i, row) in rows.indexed) ...[
            Positioned(
              left: 32,
              top: 72 + i * DeviceEditorPage.rowPitch,
              height: LoopSlider.height,
              width: columnsLeft - 40,
              child: Align(
                alignment: Alignment.centerLeft,
                child: PanelText(
                  l10n.driftRow(row.label),
                  size: 24,
                  color: surface.panelQuiet,
                ),
              ),
            ),
            for (final control in row.controls)
              if (state.parameter(control.parameter) case final parameter?
                  when driftShows(control, state.values))
                Positioned(
                  left: columnsLeft - 1 + control.column * (columnWidth + gap),
                  top: 37 + i * DeviceEditorPage.rowPitch,
                  child: _ControlView(
                    key: Key('drift_control_${control.parameter}'),
                    control: control,
                    parameter: parameter,
                    value: state.values[control.parameter] ?? parameter.min,
                  ),
                ),
          ],
        ],
      ),
    );
  }
}

/// One control: its label (and a slider's readout) over the control.
class _ControlView extends StatelessWidget {
  const new({
    required this.control,
    required this.parameter,
    required this.value,
    super.key,
  });

  final DriftControl control;
  final AbletonParameter parameter;
  final double value;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final width =
        control.span * _TabPanel.columnWidth +
        (control.span - 1) * _TabPanel.gap;
    final label = l10n.driftControl(control.label);
    return SizedBox(
      width: width,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 26,
            child: Row(
              children: [
                Expanded(child: PanelText(label, size: 21)),
                if (control.kind == DriftControlKind.slider)
                  PanelText(
                    driftReadout(control.unit, value),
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
              DriftControlKind.slider => _Slider(
                control: control,
                parameter: parameter,
                value: value,
                width: width,
                label: label,
              ),
              DriftControlKind.picker => _Picker(
                control: control,
                value: value,
                width: width,
                label: label,
              ),
              DriftControlKind.selector => _Selector(
                control: control,
                value: value,
                width: width,
              ),
              DriftControlKind.check => _Check(
                control: control,
                value: value,
                label: label,
              ),
              DriftControlKind.stepper => _Stepper(
                control: control,
                parameter: parameter,
                value: value,
                label: label,
              ),
            },
          ),
        ],
      ),
    );
  }
}

/// A number: the panel slider over the parameter's range, on its scale.
/// Moving drafts it, letting go writes it, Back mid-edit drops it.
class _Slider extends StatelessWidget {
  const new({
    required this.control,
    required this.parameter,
    required this.value,
    required this.width,
    required this.label,
  });

  final DriftControl control;
  final AbletonParameter parameter;
  final double value;
  final double width;
  final String label;

  double _valueAt(double position) =>
      driftValueAt(control, position, min: parameter.min, max: parameter.max);

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<DeviceEditorCubit>();
    return LoopSlider(
      tone: LoopSliderTone.panel,
      width: width,
      value: driftPosition(
        control,
        value,
        min: parameter.min,
        max: parameter.max,
      ),
      semanticLabel: label,
      semanticValueBuilder: (p) => driftReadout(control.unit, _valueAt(p)),
      onChanged: (p) => cubit.move(control.parameter, _valueAt(p)),
      onChangeEnd: (p) =>
          unawaited(cubit.commit(control.parameter, _valueAt(p))),
      onEditCancel: (_) => cubit.cancel(),
    );
  }
}

/// A choice of more than four: the option's name, opening the list.
class _Picker extends StatelessWidget {
  const new({
    required this.control,
    required this.value,
    required this.width,
    required this.label,
  });

  final DriftControl control;
  final double value;
  final double width;
  final String label;

  Future<void> _choose(BuildContext context) async {
    final l10n = context.l10n;
    final cubit = context.read<DeviceEditorCubit>();
    final chosen = await showPedalChoicePicker<int>(
      context,
      title: label,
      current: value.round(),
      groups: [
        PedalChoiceGroup(
          label: label,
          id: control.parameter,
          choices: [
            for (var i = 0; i < driftOptionCount(control); i++)
              PedalChoice(
                value: i,
                label: driftOptionName(l10n, control, i),
                id: '$i',
              ),
          ],
        ),
      ],
    );
    if (chosen != null) await cubit.commit(control.parameter, chosen.value * 1);
  }

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    final name = driftOptionName(context.l10n, control, value.round());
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
  const new({required this.control, required this.value, required this.width});

  final DriftControl control;
  final double value;
  final double width;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<DeviceEditorCubit>();
    final count = driftOptionCount(control);
    return PanelSegment<int>(
      height: LoopSlider.height,
      values: [for (var i = 0; i < count; i++) i],
      widths: [for (var i = 0; i < count; i++) (width - 10) / count],
      labelOf: (i) => driftOptionName(l10n, control, i),
      keyOf: (i) => Key('drift_option_${control.parameter}_$i'),
      selected: value.round(),
      onSelected: (i) {
        // A rate mode hides the other modes' controls: one of them being
        // dragged would never be let go.
        if (cubit.state.moving case final moving?
            when driftHides(control, i, moving)) {
          cubit.dropMove();
        }
        unawaited(cubit.commit(control.parameter, i * 1));
      },
    );
  }
}

/// A switch: the check square with On or Off.
class _Check extends StatelessWidget {
  const new({required this.control, required this.value, required this.label});

  final DriftControl control;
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
          onTap: () =>
              unawaited(cubit.commit(control.parameter, on ? 0.0 : 1.0)),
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

  final DriftControl control;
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
          key: const Key('drift_step_down'),
          width: 48,
          height: 48,
          tone: PanelButtonTone.quiet,
          icon: LucideIcons.minus,
          semanticLabel: '$label, ${l10n.driftStepDown}',
          onTap: step > parameter.min
              ? () => unawaited(cubit.commit(control.parameter, step - 1))
              : null,
        ),
        Expanded(
          child: PanelText(
            driftReadout(control.unit, value),
            size: 20,
            mono: true,
            color: surface.panelValue,
            align: TextAlign.center,
          ),
        ),
        PanelButton(
          key: const Key('drift_step_up'),
          width: 48,
          height: 48,
          tone: PanelButtonTone.quiet,
          icon: LucideIcons.plus,
          semanticLabel: '$label, ${l10n.driftStepUp}',
          onTap: step < parameter.max
              ? () => unawaited(cubit.commit(control.parameter, step + 1))
              : null,
        ),
      ],
    );
  }
}

/// The feedback line: the control being moved, or Saved, on the left; why
/// the instrument may be silent, else the hint, on the right.
class _EditorFeedback extends StatelessWidget {
  const new({required this.instrument, required this.state});

  final Instrument instrument;
  final DeviceEditorState state;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final reasons = watchSilentReasons(context, instrument);
    final moving = state.moving;
    final control = moving == null ? null : _labelOf(moving);
    final status = control != null
        ? l10n.driftEditorChanging(l10n.driftControl(control))
        : state.saveFailed
        ? l10n.driftEditorNotSaved
        : l10n.driftEditorSaved;
    return Row(
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: moving != null
                ? surface.panelSelectedLine
                : state.saveFailed
                ? surface.warning
                : surface.frameControlLine,
          ),
        ),
        const SizedBox(width: 12),
        PanelText(
          status,
          key: const Key('drift_feedback'),
          size: 21,
          color: state.saveFailed && moving == null ? surface.warning : null,
        ),
        const SizedBox(width: 32),
        Expanded(
          child: PanelText(
            reasons.isEmpty
                ? l10n.driftEditorHint
                : silentReasonsLine(context, instrument, reasons),
            key: const Key('drift_reasons'),
            size: 19,
            color: surface.frameCrumb,
            align: TextAlign.right,
          ),
        ),
      ],
    );
  }

  /// The label key of the control that edits [parameter].
  static String? _labelOf(String parameter) {
    for (final tab in DriftTab.values) {
      for (final row in driftRows(tab)) {
        for (final control in row.controls) {
          if (control.parameter == parameter) return control.label;
        }
      }
    }
    return null;
  }
}
