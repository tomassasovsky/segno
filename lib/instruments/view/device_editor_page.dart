import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/control/view/pedal_setup/pedal_choice_picker.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/instruments/cubit/device_editor_cubit.dart';
import 'package:segno/instruments/cubit/instruments_cubit.dart';
import 'package:segno/instruments/view/device_editor_layout.dart';
import 'package:segno/instruments/view/device_editor_layouts.dart';
import 'package:segno/instruments/view/instrument_keyboard.dart';
import 'package:segno/instruments/view/instrument_panel_widgets.dart';
import 'package:segno/instruments/view/silent_reasons.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_frame.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/theme/theme.dart';

/// The device editor (SEG-109 P6, pen 54 `Drift editor`): a full screen
/// reached from Edit sound, with the device's controls in tabs, the feedback
/// line, and the touch keyboard on demand. Back returns to the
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
  int _tab = 0;

  /// Whether More settings is on; it stays so from tab to tab.
  bool _more = false;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<DeviceEditorCubit>().state;
    final instrument = state.instrument;
    final sound = state.sound;
    final cubit = context.read<DeviceEditorCubit>();
    final layout = sound == null ? null : deviceEditorLayoutOf(sound.device);
    final rows =
        layout?.tabs[_tab].shownRows(all: _more) ?? const <EditorRow>[];
    // The page has room for five rows, three with the keyboard shown; a
    // longer tab scrolls in its panel.
    final room = state.keyboard ? 3 : 5;
    final panelHeight = DeviceEditorPage.panelHeight(
      math.min(rows.length, room),
    );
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
            if (instrument != null && sound != null && layout != null) ...[
              Positioned(
                left: DeviceEditorPage.panelLeft,
                top: 106,
                child: PanelText(
                  l10n.deviceEditorSubtitle(
                    abletonDeviceName(sound.device),
                    instrument.name,
                  ),
                  key: const Key('editor_subtitle'),
                  size: 20,
                  color: context.surface.frameCrumb,
                ),
              ),
              Positioned(
                right: 0,
                top: 44,
                child: PanelButton(
                  key: const Key('editor_keyboard'),
                  width: 200,
                  tone: state.keyboard
                      ? PanelButtonTone.selected
                      : PanelButtonTone.quiet,
                  selected: state.keyboard,
                  label: l10n.deviceEditorKeyboard,
                  onTap: cubit.toggleKeyboard,
                ),
              ),
              Positioned(
                left: DeviceEditorPage.panelLeft,
                top: 148,
                child: _Tabs(
                  tabs: layout.tabs,
                  selected: _tab,
                  onSelected: (tab) {
                    // A slider dragged on the tab being left would never be
                    // let go.
                    cubit.dropMove();
                    setState(() => _tab = tab);
                  },
                ),
              ),
              if (layout.tabs[_tab].hasMore)
                Positioned(
                  right: 0,
                  top: 148,
                  child: PanelButton(
                    key: const Key('editor_more'),
                    width: 240,
                    tone: _more
                        ? PanelButtonTone.selected
                        : PanelButtonTone.quiet,
                    label: _more
                        ? l10n.deviceEditorFewerSettings
                        : l10n.deviceEditorMoreSettings,
                    onTap: () {
                      // A slider it hides while dragged would never be let
                      // go.
                      cubit.dropMove();
                      setState(() => _more = !_more);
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
                  child: _PanelScroll(
                    child: _TabPanel(
                      layout: layout,
                      rows: rows,
                      more: _more,
                      state: state,
                    ),
                  ),
                ),
              ),
              Positioned(
                left: DeviceEditorPage.panelLeft + 33,
                right: 33 - DeviceEditorPage.panelLeft,
                top: panelBottom + (state.keyboard ? 14 : 26),
                height: 40,
                child: _EditorFeedback(
                  instrument: instrument,
                  state: state,
                  layout: layout,
                ),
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

/// The device's tabs, the selected one filled and focused.
class _Tabs extends StatefulWidget {
  const new({
    required this.tabs,
    required this.selected,
    required this.onSelected,
  });

  final List<EditorTab> tabs;

  /// The selected tab's place in [tabs].
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  State<_Tabs> createState() => _TabsState();
}

class _TabsState extends State<_Tabs> {
  final _focus = FocusNode(debugLabel: 'editor_tab');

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
        for (final (i, tab) in widget.tabs.indexed)
          Padding(
            padding: EdgeInsets.only(left: i == 0 ? 0 : 12),
            child: PanelButton(
              key: Key('editor_tab_${tab.name}'),
              padding: 30,
              focusNode: i == selected ? _focus : null,
              selected: i == selected,
              tone: i == selected
                  ? PanelButtonTone.selected
                  : PanelButtonTone.plain,
              label: l10n.deviceEditorTab(tab.name),
              onTap: () => widget.onSelected(i),
            ),
          ),
      ],
    );
  }
}

/// The panel's scrolling, with a scrollbar that stays while there is more
/// to see.
class _PanelScroll extends StatefulWidget {
  const new({required this.child});

  final Widget child;

  @override
  State<_PanelScroll> createState() => _PanelScrollState();
}

class _PanelScrollState extends State<_PanelScroll> {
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
class _TabPanel extends StatelessWidget {
  const new({
    required this.layout,
    required this.rows,
    required this.more,
    required this.state,
  });

  final DeviceEditorLayout layout;
  final List<EditorRow> rows;

  /// Whether the rows show what More settings adds.
  final bool more;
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
                  l10n.deviceEditorRow(row.label),
                  size: 24,
                  color: surface.panelQuiet,
                ),
              ),
            ),
            for (final control in row.shown(all: more))
              if (state.parameter(control.parameter) case final parameter?
                  when editorShows(control, state.values))
                Positioned(
                  left: columnsLeft - 1 + control.column * (columnWidth + gap),
                  top: 37 + i * DeviceEditorPage.rowPitch,
                  child: _ControlView(
                    key: Key('editor_control_${control.parameter}'),
                    layout: layout,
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
    required this.layout,
    required this.control,
    required this.parameter,
    required this.value,
    super.key,
  });

  final DeviceEditorLayout layout;
  final EditorControl control;
  final AbletonParameter parameter;
  final double value;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final width =
        control.span * _TabPanel.columnWidth +
        (control.span - 1) * _TabPanel.gap;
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
      onDoubleTap: () =>
          unawaited(cubit.commit(control.parameter, parameter.defaultValue)),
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
    if (chosen != null) await cubit.commit(control.parameter, chosen.value * 1);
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
      onSelected: (i) {
        // A mode hides the other modes' controls: one of them being
        // dragged would never be let go.
        if (cubit.state.moving case final moving?
            when layout.hides(control, i, moving)) {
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

/// The feedback line: the control being moved, or Saved, on the left; why
/// the instrument may be silent, else the hint, on the right.
class _EditorFeedback extends StatelessWidget {
  const new({
    required this.instrument,
    required this.state,
    required this.layout,
  });

  final DeviceEditorLayout layout;
  final Instrument instrument;
  final DeviceEditorState state;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final reasons = watchSilentReasons(context, instrument);
    final moving = state.moving;
    final control = moving == null ? null : layout.controls[moving]?.label;
    final status = control != null
        ? l10n.deviceEditorChanging(l10n.deviceEditorControl(control))
        : state.saveFailed
        ? l10n.deviceEditorNotSaved
        : l10n.deviceEditorSaved;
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
          key: const Key('editor_feedback'),
          size: 21,
          color: state.saveFailed && moving == null ? surface.warning : null,
        ),
        const SizedBox(width: 32),
        Expanded(
          child: PanelText(
            reasons.isEmpty
                ? l10n.deviceEditorHint
                : silentReasonsLine(context, instrument, reasons),
            key: const Key('editor_reasons'),
            size: 19,
            color: surface.frameCrumb,
            align: TextAlign.right,
          ),
        ),
      ],
    );
  }
}
