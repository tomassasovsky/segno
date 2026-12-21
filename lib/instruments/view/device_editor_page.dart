import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/instruments/cubit/device_editor_cubit.dart';
import 'package:segno/instruments/cubit/instruments_cubit.dart';
import 'package:segno/instruments/view/device_editor_layout.dart';
import 'package:segno/instruments/view/device_editor_layouts.dart';
import 'package:segno/instruments/view/device_editor_panel.dart';
import 'package:segno/instruments/view/instrument_keyboard.dart';
import 'package:segno/instruments/view/instrument_panel_widgets.dart';
import 'package:segno/instruments/view/modulation_panel.dart';
import 'package:segno/instruments/view/operator_wave_panel.dart';
import 'package:segno/instruments/view/silent_reasons.dart';
import 'package:segno/instruments/view/slots_panel.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_frame.dart';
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
    final tab = layout?.tabs[_tab];
    final rows =
        tab?.shownRows(all: _more, values: state.values) ?? const <EditorRow>[];
    // The page has room for five rows, three with the keyboard shown; a
    // longer tab scrolls in its panel.
    final room = state.keyboard ? 3 : 5;
    final panelHeight = EditorRows.heightOf(
      tab?.panel == EditorTabPanel.rows ? math.min(rows.length, room) : room,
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
                top: DeviceEditorPage.panelTop - EditorRows.panelTop,
                width: EditorRows.width,
                height: EditorRows.panelTop + panelHeight,
                child: switch (layout.tabs[_tab].panel) {
                  EditorTabPanel.rows => Padding(
                    padding: const EdgeInsets.only(top: EditorRows.panelTop),
                    child: PanelBox(
                      key: ValueKey(_tab),
                      width: EditorRows.width,
                      height: panelHeight,
                      child: EditorPanelScroll(
                        child: EditorRows(
                          layout: layout,
                          rows: rows,
                          more: _more,
                          state: state,
                        ),
                      ),
                    ),
                  ),
                  EditorTabPanel.modulation => ModulationPanel(
                    layout: layout,
                    matrix: layout.tabs[_tab].matrix!,
                    state: state,
                    rows: room,
                  ),
                  EditorTabPanel.drawnWave => OperatorWavePanel(
                    layout: layout,
                    state: state,
                    rows: room,
                  ),
                  EditorTabPanel.slots => SlotsPanel(
                    layout: layout,
                    slots: layout.tabs[_tab].slots!,
                    state: state,
                    rows: room,
                  ),
                },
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
