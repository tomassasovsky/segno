import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/board_page_route.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/instruments/cubit/device_editor_cubit.dart';
import 'package:segno/instruments/cubit/instruments_cubit.dart';
import 'package:segno/instruments/view/board_keys.dart';
import 'package:segno/instruments/view/device_editor_layout.dart';
import 'package:segno/instruments/view/device_editor_layouts.dart';
import 'package:segno/instruments/view/editor_controls.dart';
import 'package:segno/instruments/view/editor_pictures.dart';
import 'package:segno/instruments/view/editor_sections.dart';
import 'package:segno/instruments/view/modulate_sheet.dart';
import 'package:segno/instruments/view/modulation_panel.dart';
import 'package:segno/instruments/view/operator_wave_panel.dart';
import 'package:segno/instruments/view/oscillator_cards.dart';
import 'package:segno/instruments/view/silent_reasons.dart';
import 'package:segno/instruments/view/slots_panel.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// The instrument editor (InstrMain and its tabs): reached from Edit sound,
/// the device's controls in tabs after Main, the encoder strip, and the
/// keys at the bottom the whole time so every change is heard. Changes are
/// kept as they are made; Revert puts the sound back as it opened, Done
/// returns to the Instruments page.
class DeviceEditorPage extends StatefulWidget {
  /// Creates a [DeviceEditorPage].
  const new({super.key});

  /// The editor for instrument [instrumentId], over the Instruments page
  /// whose cubit [context] reads: its keys play through it.
  static Route<void> route(BuildContext context, String instrumentId) {
    final instruments = context.read<InstrumentsCubit>();
    return BoardPageRoute<void>(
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

  @override
  State<DeviceEditorPage> createState() => _DeviceEditorPageState();
}

/// A tab of the editor: Main, or one of the device's.
typedef _Tab = ({String name, EditorTab? tab});

class _DeviceEditorPageState extends State<DeviceEditorPage> {
  final _encoder = EditorEncoder();
  int _tab = 0;

  /// Whether More settings is on; it stays so from tab to tab.
  bool _more = false;

  @override
  void dispose() {
    _encoder.dispose();
    super.dispose();
  }

  void _select(int tab) {
    // A control dragged on the tab being left would never be let go.
    // The encoder's unsaved turns are saved before the drag is dropped.
    _encoder.flush();
    context.read<DeviceEditorCubit>().dropMove();
    setState(() => _tab = tab);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<DeviceEditorCubit>().state;
    final instrument = state.instrument;
    final sound = state.sound;
    final cubit = context.read<DeviceEditorCubit>();
    final layout = sound == null ? null : deviceEditorLayoutOf(sound.device);
    final main = layout == null
        ? const <EditorMainControl>[]
        : editorMainControls(layout);
    final tabs = <_Tab>[
      if (main.isNotEmpty) (name: 'main', tab: null),
      for (final tab in layout?.tabs ?? const <EditorTab>[])
        (name: tab.name, tab: tab),
    ];
    final selected = tabs.isEmpty
        ? null
        : tabs[math.min(_tab, tabs.length - 1)];
    final hasMore = selected?.tab?.hasMore ?? false;
    final held = context
        .select<InstrumentsCubit, Map<int, int>>((cubit) => cubit.state.held)
        .values
        .toSet();
    final instruments = context.read<InstrumentsCubit>();
    return BlocListener<DeviceEditorCubit, DeviceEditorState>(
      listenWhen: (a, b) => a.instrument != null && b.instrument == null,
      // The instrument was removed or given another sound: nothing is
      // left to edit. The editor's own route goes, with anything open over
      // it (an option list).
      listener: (context, _) {
        final route = ModalRoute.of(context);
        if (route == null || !route.isActive) return;
        Navigator.of(context)
          ..popUntil((r) => r == route)
          ..pop();
      },
      child: Scaffold(
        backgroundColor: context.stagePalette.editor,
        body: EditorEncoderScope(
          encoder: _encoder,
          child: Actions(
            actions: {
              EncoderTurnIntent: EncoderDraftAction(
                isDrafting: () => _encoder.value != null,
                onTurn: _encoder.turn,
              ),
              // The push puts back what the strip shows, when the control
              // that took the encoder has no focus of its own (the
              // picture, the harmonic bars).
              ActivateIntent: CallbackAction<ActivateIntent>(
                onInvoke: (_) {
                  _encoder.push();
                  return null;
                },
              ),
            },
            child: Focus(
              focusNode: _encoder.focus,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(24, 20, 24, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (instrument != null &&
                        sound != null &&
                        layout != null) ...[
                      _Header(
                        title: sound.presetName,
                        subtitle: state.saveFailed
                            ? l10n.deviceEditorNotSaved
                            : state.edited
                            ? l10n.deviceEditorEdited(
                                abletonDeviceName(sound.device),
                              )
                            : l10n.deviceEditorSubtitle(
                                abletonDeviceName(sound.device),
                                instrument.name,
                              ),
                        warning: state.saveFailed,
                        tabs: [for (final tab in tabs) tab.name],
                        selected: math.min(_tab, tabs.length - 1),
                        onTab: _select,
                        more: hasMore ? _more : null,
                        onMore: () {
                          // A control it hides while dragged would never be
                          // let go. The encoder's turns are saved first.
                          _encoder.flush();
                          cubit.dropMove();
                          setState(() => _more = !_more);
                        },
                        onRevert: state.edited
                            ? () {
                                _encoder.flush();
                                unawaited(cubit.revert());
                              }
                            : null,
                        savedAs: state.savedAs,
                        onSaveAs: () {
                          // The turns still settling are part of the copy.
                          _encoder.flush();
                          unawaited(cubit.saveAsSound());
                        },
                      ),
                      // Seven tabs do not fit beside the header's buttons at
                      // the board's type: they take a row of their own, out
                      // of the controls' room (the keys keep theirs).
                      if (tabs.length > _Header.maxTabs) ...[
                        const SizedBox(height: 18),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: _Tabs(
                            tabs: [for (final tab in tabs) tab.name],
                            selected: math.min(_tab, tabs.length - 1),
                            onSelected: _select,
                          ),
                        ),
                      ],
                      const SizedBox(height: 18),
                      Expanded(
                        child: _Body(
                          key: ValueKey(selected!.name),
                          layout: layout,
                          tab: selected.tab,
                          main: main,
                          more: _more,
                          state: state,
                        ),
                      ),
                      const SizedBox(height: 18),
                      _EncoderStrip(
                        instrument: instrument,
                        state: state,
                        layout: layout,
                      ),
                    ] else
                      const Spacer(),
                    const SizedBox(height: 20),
                    SizedBox(
                      height: 244,
                      child: BoardKeys(
                        base: 60,
                        look: BoardKeysLook.page,
                        held: held,
                        onDown: instruments.press,
                        onUp: instruments.release,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The editor's head (InstrMain): Back, the sound's name over the device
/// and whether it is edited, the tabs, More settings, Revert and Done.
class _Header extends StatelessWidget {
  const new({
    required this.title,
    required this.subtitle,
    required this.warning,
    required this.tabs,
    required this.selected,
    required this.onTab,
    required this.more,
    required this.onMore,
    required this.onRevert,
    required this.savedAs,
    required this.onSaveAs,
  });

  final String title;
  final String subtitle;
  final bool warning;
  final List<String> tabs;
  final int selected;
  final ValueChanged<int> onTab;

  /// The most tabs the header holds beside its buttons (the board's
  /// strip); more go on their own row under it.
  static const int maxTabs = 6;

  /// Whether More settings is on, or null when the tab has nothing more.
  final bool? more;
  final VoidCallback onMore;
  final VoidCallback? onRevert;

  /// How the last Save as sound went, shown on its button for a moment.
  final SavedAsSound? savedAs;
  final VoidCallback onSaveAs;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final more = this.more;
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 64),
      child: Row(
        children: [
          BoardTappable(
            key: const Key('editor_back'),
            semanticLabel: l10n.instrumentsBack,
            radius: 14,
            onTap: () => Navigator.of(context).maybePop(),
            builder: (context, pressed) => AnimatedContainer(
              duration: boardPressEase(pressed),
              curve: Curves.easeOut,
              width: 64,
              height: 64,
              decoration: BoxDecoration(
                color: pressed ? context.stagePalette.buttonPressed : null,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: context.stagePalette.edge, width: 2),
              ),
              child: Center(
                child: BoardGlyphView(
                  glyph: BoardGlyph.back,
                  color: context.stagePalette.ink,
                  size: 28,
                ),
              ),
            ),
          ),
          const SizedBox(width: 16),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 300),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                BoardText(
                  title,
                  key: const Key('editor_title'),
                  size: 34,
                  weight: FontWeight.w700,
                ),
                BoardText(
                  subtitle,
                  key: const Key('editor_subtitle'),
                  size: 20,
                  color: warning
                      ? context.stagePalette.record
                      : context.stagePalette.muted,
                ),
              ],
            ),
          ),
          const SizedBox(width: 36),
          Expanded(
            child: Row(
              children: [
                if (tabs.length > maxTabs)
                  const Spacer()
                else
                  Flexible(
                    child: _Tabs(
                      tabs: tabs,
                      selected: selected,
                      onSelected: onTab,
                    ),
                  ),
                if (more != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 18),
                    child: BoardTappable(
                      key: const Key('editor_more'),
                      semanticLabel: more
                          ? l10n.deviceEditorFewerSettings
                          : l10n.deviceEditorMoreSettings,
                      selected: more,
                      onTap: onMore,
                      builder: (context, pressed) => BoardMorphLabel(
                        label: more
                            ? l10n.deviceEditorFewerSettings
                            : l10n.deviceEditorMoreSettings,
                        size: 22,
                        weight: FontWeight.w700,
                        color: more
                            ? context.stagePalette.ink
                            : context.stagePalette.buttonInk,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 18),
          BoardButton(
            key: const Key('editor_revert'),
            label: l10n.deviceEditorRevert,
            onTap: onRevert,
          ),
          const SizedBox(width: 16),
          // One button: its label turns to Saved (or Not saved) for a
          // moment, and back.
          BoardButton(
            key: const Key('editor_save_as'),
            label: switch (savedAs) {
              SavedAsSound.saved => l10n.deviceEditorSavedAsSound,
              SavedAsSound.failed => l10n.deviceEditorSaveAsFailed,
              null => l10n.deviceEditorSaveAsSound,
            },
            anchor: AlignmentDirectional.centerEnd,
            onTap: savedAs == null ? onSaveAs : null,
          ),
          const SizedBox(width: 16),
          BoardButton(
            key: const Key('editor_done'),
            label: l10n.deviceEditorDone,
            primary: true,
            onTap: () => Navigator.of(context).maybePop(),
          ),
        ],
      ),
    );
  }
}

/// The tabs in their dark well, the selected one white (InstrMain). They
/// scroll when a device has more than the row holds.
class _Tabs extends StatefulWidget {
  const new({
    required this.tabs,
    required this.selected,
    required this.onSelected,
  });

  final List<String> tabs;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  State<_Tabs> createState() => _TabsState();
}

class _TabsState extends State<_Tabs> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Container(
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
        color: context.stagePalette.block,
        borderRadius: BorderRadius.circular(16),
      ),
      child: SingleChildScrollView(
        controller: _scroll,
        scrollDirection: Axis.horizontal,
        child: Row(
          spacing: 6,
          children: [
            for (final (i, name) in widget.tabs.indexed)
              BoardTappable(
                key: Key('editor_tab_$name'),
                semanticLabel: l10n.deviceEditorTab(name),
                selected: i == widget.selected,
                radius: 11,
                onTap: () => widget.onSelected(i),
                builder: (context, pressed) => AnimatedContainer(
                  duration: pressed
                      ? Duration.zero
                      : const Duration(milliseconds: 160),
                  curve: Curves.easeOut,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 22,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: i == widget.selected
                        ? context.stagePalette.ink
                        : pressed
                        ? context.stagePalette.buttonPressed
                        : null,
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: BoardText(
                    l10n.deviceEditorTab(name),
                    size: 24,
                    weight: FontWeight.w800,
                    color: i == widget.selected
                        ? context.stagePalette.band
                        : context.stagePalette.muted,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// One tab's body: Main's drawing and eight tiles, a tab's drawing and
/// sections, or the device's own panel (modulation, drawn wave, slots).
class _Body extends StatelessWidget {
  const new({
    required this.layout,
    required this.tab,
    required this.main,
    required this.more,
    required this.state,
    super.key,
  });

  final DeviceEditorLayout layout;

  /// The device's tab, or null for Main.
  final EditorTab? tab;
  final List<EditorMainControl> main;
  final bool more;
  final DeviceEditorState state;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final focused = EditorEncoderScope.of(context).value?.id;
    final tab = this.tab;
    switch (tab?.panel) {
      case EditorTabPanel.modulation:
        return ModulationPanel(
          layout: layout,
          matrix: tab!.matrix!,
          state: state,
        );
      case EditorTabPanel.drawnWave:
        return OperatorWavePanel(layout: layout, state: state);
      case EditorTabPanel.slots:
        return SlotsPanel(layout: layout, slots: tab!.slots!, state: state);
      case EditorTabPanel.rows || null:
        break;
    }
    final List<EditorSection> sections;
    final EditorSection? drawn;
    final Map<String, String> sectionOf;
    if (tab == null) {
      sections = [
        EditorSection('', [for (final m in main) m.control]),
      ];
      sectionOf = {for (final m in main) m.control.parameter: m.section};
      final cutoff = main
          .where((m) => editorRoleOf(m.control) == EditorRole.cutoff)
          .firstOrNull;
      drawn = cutoff == null
          ? null
          : EditorSection(cutoff.section, [
              for (final m in main)
                if (m.section == cutoff.section) m.control,
            ]);
    } else {
      sections = editorSections(tab.rows, more: more, values: state.values);
      sectionOf = const {};
      // The oscillators as cards (InstrOsc).
      if (tab.name == 'oscillators') {
        return EditorOscillatorCards(
          layout: layout,
          sections: sections,
          state: state,
        );
      }
      final drawable = [
        for (final section in sections)
          if (editorPictureOf(editorRoles(section.controls)) != null) section,
      ];
      drawn =
          drawable
              .where((s) => s.controls.any((c) => c.parameter == focused))
              .firstOrNull ??
          drawable.firstOrNull;
    }
    final roles = drawn == null ? null : editorRoles(drawn.controls);
    final picture = roles == null ? null : editorPictureOf(roles);
    final name = drawn == null || drawn.label.isEmpty
        ? l10n.deviceEditorTab(tab?.name ?? 'filter')
        : l10n.deviceEditorRow(drawn.label);
    final columns = picture == null ? 5 : 4;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        if (picture != null && roles != null && drawn != null)
          EditorPictureView(
            key: ValueKey(('editor_picture', drawn.label)),
            picture: picture,
            roles: {
              for (final MapEntry(key: role, value: control) in roles.entries)
                if (picture == EditorPicture.envelope ||
                    role == EditorRole.cutoff ||
                    role == EditorRole.resonance)
                  role: control,
            },
            section: drawn.label,
            caption: tab == null
                ? name
                : picture == EditorPicture.envelope
                ? l10n.deviceEditorDragCaption(name)
                : l10n.deviceEditorDragPointCaption(name),
            state: state,
          ),
        Expanded(
          child: EditorSections(
            layout: layout,
            sections: sections,
            state: state,
            columns: columns,
            fill: EditorSections.fits(sections, columns),
            named: tab == null,
            sectionOf: sectionOf,
          ),
        ),
      ],
    );
  }
}

/// The encoder strip (InstrMain): the ring at where the control stands,
/// its name, and how to turn it; before a control is touched, why the
/// instrument may be silent.
class _EncoderStrip extends StatelessWidget {
  const new({
    required this.instrument,
    required this.state,
    required this.layout,
  });

  final Instrument instrument;
  final DeviceEditorState state;
  final DeviceEditorLayout layout;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final target = EditorEncoderScope.of(context).value;
    final reasons = watchSilentReasons(context, instrument);
    final hint =
        target?.hint ??
        (reasons.isEmpty
            ? ''
            : silentReasonsLine(context, instrument, reasons));
    final action = target?.action;
    // The sources that can move the control: Segno's own, and any other a
    // preset already set. Those that move it come first, as the board
    // lists them.
    bool moves(EditorModulation source) =>
        (state.values[source.amount.parameter] ?? 0) != 0;
    final candidates = [
      for (final source
          in layout.modulation[target?.id] ?? const <EditorModulation>[])
        if (source.offered || moves(source)) source,
    ];
    final sources = [
      ...candidates.where(moves),
      ...candidates.where((source) => !moves(source)),
    ];
    return Container(
      key: const Key('editor_encoder'),
      height: 72,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      decoration: BoxDecoration(
        color: context.stagePalette.focusFill,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.stagePalette.accent, width: 2),
      ),
      child: Row(
        spacing: 18,
        children: [
          SizedBox.square(
            dimension: 44,
            child: CustomPaint(
              painter: _RingPainter(
                target == null ? 0 : target.positionOf(state),
                stagePalette: context.stagePalette,
              ),
            ),
          ),
          BoardText(
            l10n.deviceEditorEncoder,
            size: 24,
            color: context.stagePalette.muted,
          ),
          Flexible(
            child: BoardText(
              target?.label ?? l10n.deviceEditorNoTarget,
              key: const Key('editor_feedback'),
              size: 28,
              weight: FontWeight.w700,
              color: target == null
                  ? context.stagePalette.muted
                  : context.stagePalette.ink,
            ),
          ),
          Expanded(
            child: BoardText(
              hint,
              key: const Key('editor_reasons'),
              size: 22,
              color: context.stagePalette.muted,
              align: TextAlign.end,
            ),
          ),
          ?action,
          if (target != null && sources.isNotEmpty)
            BoardButton(
              key: const Key('editor_modulate'),
              label: l10n.deviceEditorModulate,
              height: 52,
              onTap: () => unawaited(
                showModulateSheet(context, control: target, sources: sources),
              ),
            ),
        ],
      ),
    );
  }
}

/// The encoder's ring: a 6 px track with the arc to [position].
class _RingPainter extends CustomPainter {
  const new(this.position, {required this.stagePalette});

  final StagePalette stagePalette;

  final double position;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromCircle(center: size.center(Offset.zero), radius: 17);
    canvas.drawCircle(
      rect.center,
      17,
      Paint()
        ..color = stagePalette.focusTrack
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6,
    );
    if (position <= 0) return;
    canvas.drawArc(
      rect,
      -math.pi / 2,
      2 * math.pi * position.clamp(0.0, 1.0),
      false,
      Paint()
        ..color = stagePalette.accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 6
        ..strokeCap = StrokeCap.round,
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.position != position || old.stagePalette != stagePalette;
}
