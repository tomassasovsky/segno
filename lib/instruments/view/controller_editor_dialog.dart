import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/instruments/cubit/controller_editor_cubit.dart';
import 'package:segno/instruments/view/instrument_keyboard.dart';
import 'package:segno/instruments/view/instrument_labels.dart';
import 'package:segno/instruments/view/instrument_panel_widgets.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_frame.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/theme/theme.dart';

/// Opens instrument [instrumentId]'s [kind] editor over the page: MIDI input
/// (pen `kole9`) or the computer key mappings (pen `Uv25f`), with their
/// mapping editor (pen `t00H3H`), or the notes played by buttons (that
/// editor without a control). Dismissing the sheet is Cancel; Back on a
/// nested page goes back one page.
Future<void> showControllerEditor(
  BuildContext context, {
  required String instrumentId,
  required ControllerKind kind,
}) {
  final settings = context.read<InstrumentSettings>();
  final midi = context.read<MidiDeviceRepository>();
  final notices = context.read<NoticesCubit>();
  return showDialog<void>(
    context: context,
    barrierColor: context.surface.scrim.withValues(alpha: 0.79),
    builder: (_) => BlocProvider.value(
      value: notices,
      child: BlocProvider(
        create: (_) => ControllerEditorCubit(
          settings: settings,
          midi: midi,
          instrumentId: instrumentId,
          kind: kind,
        ),
        child: const ControllerEditorView(),
      ),
    ),
  );
}

/// The controller editor's pages on the pen's canvas: the sheet, the remap
/// list and the mapping editor.
class ControllerEditorView extends StatefulWidget {
  /// Creates a [ControllerEditorView].
  const new({super.key});

  @override
  State<ControllerEditorView> createState() => _ControllerEditorViewState();
}

class _ControllerEditorViewState extends State<ControllerEditorView> {
  /// Holds the focus while Learn waits for a computer key, so every key,
  /// Enter and Space included, reaches Learn before any button.
  final _learning = FocusNode(debugLabel: 'learn key');

  @override
  void dispose() {
    _learning.dispose();
    super.dispose();
  }

  static bool _learningKey(ControllerEditorState state) =>
      state.kind == ControllerKind.keys &&
      state.editor?.learning == MappingLearn.source;

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<ControllerEditorCubit>();
    final page = context.select<ControllerEditorCubit, ControllerPage>(
      (c) => c.state.page,
    );
    final saving = context.select<ControllerEditorCubit, bool>(
      (c) => c.state.saving,
    );
    return MultiBlocListener(
      listeners: [
        BlocListener<ControllerEditorCubit, ControllerEditorState>(
          listenWhen: (a, b) => !a.finished && b.finished,
          listener: (context, _) => Navigator.of(context).pop(),
        ),
        BlocListener<ControllerEditorCubit, ControllerEditorState>(
          listenWhen: (a, b) => !a.dropped && b.dropped,
          listener: (context, _) {
            context.read<NoticesCubit>().show(
              Notice(
                id: AppNoticeId.instruments,
                title: (l10n) => l10n.instrumentsEditorClosed,
              ),
            );
            Navigator.of(context).pop();
          },
        ),
        BlocListener<ControllerEditorCubit, ControllerEditorState>(
          listenWhen: (a, b) => b.failures > a.failures,
          listener: (context, _) =>
              showStorageFailed(context, AppNoticeId.instruments),
        ),
        BlocListener<ControllerEditorCubit, ControllerEditorState>(
          listenWhen: (a, b) => _learningKey(a) != _learningKey(b),
          listener: (context, state) => _learningKey(state)
              ? _learning.requestFocus()
              : _learning.unfocus(
                  disposition: UnfocusDisposition.previouslyFocusedChild,
                ),
        ),
      ],
      child: PopScope(
        // While Done's write runs, neither Back nor the barrier closes the
        // sheet: the write would land after a close that reads as Cancel.
        canPop: page == cubit.state.sheet && !saving,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && !cubit.state.saving) cubit.back();
        },
        child: Focus(
          focusNode: _learning,
          skipTraversal: true,
          onKeyEvent: (_, event) => _learnKey(cubit, event),
          child: InstrumentSheetOverlay(
            // Edits made after Done would be lost when the sheet closes.
            ignoring: saving,
            child: switch (page) {
              ControllerPage.main =>
                cubit.state.kind == ControllerKind.midi
                    ? const MidiInputSheet()
                    : const MappingListSheet(),
              ControllerPage.remaps => const MappingListSheet(),
              ControllerPage.mapping => const MappingEditorSheet(),
            },
          ),
        ),
      ),
    );
  }

  /// While Learn waits for a computer key, the next key down is the
  /// control (or is refused): it neither plays nor moves focus.
  static KeyEventResult _learnKey(ControllerEditorCubit cubit, KeyEvent event) {
    if (!_learningKey(cubit.state)) return KeyEventResult.ignored;
    // A key up always goes on, so a note held when Learn started ends.
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    if (event is! KeyDownEvent) return KeyEventResult.handled;
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      cubit.learnSource();
      return KeyEventResult.handled;
    }
    final keyboard = HardwareKeyboard.instance;
    final modified =
        keyboard.isMetaPressed ||
        keyboard.isControlPressed ||
        keyboard.isAltPressed;
    cubit.learnKey(modified ? '' : event.logicalKey.keyLabel);
    return KeyEventResult.handled;
  }
}

/// Lays [child] out on the pen's canvas over the page, scaled the way the
/// page is, with nothing drawn behind it.
class InstrumentSheetOverlay extends StatelessWidget {
  /// Creates an [InstrumentSheetOverlay].
  const new({required this.child, this.ignoring = false, super.key});

  /// Whether the sheet takes no pointer input.
  final bool ignoring;

  /// The sheet, placed on the canvas.
  final Widget child;

  @override
  Widget build(BuildContext context) => Center(
    child: FittedBox(
      fit: BoxFit.scaleDown,
      child: SizedBox.fromSize(
        size: kLoopPenSize,
        child: IgnorePointer(
          ignoring: ignoring,
          child: Material(type: MaterialType.transparency, child: child),
        ),
      ),
    ),
  );
}

/// One page of the editor: the dialog box at [origin] on the canvas.
class InstrumentSheet extends StatelessWidget {
  /// Creates an [InstrumentSheet].
  const new({
    required this.sheetKey,
    required this.origin,
    required this.size,
    required this.children,
    super.key,
  });

  /// The box's key.
  final Key sheetKey;

  /// Its top left on the canvas.
  final Offset origin;

  /// Its size on the canvas.
  final Size size;

  /// What it holds, placed from its top left.
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Stack(
      children: [
        Positioned(
          left: origin.dx,
          top: origin.dy,
          child: Container(
            key: sheetKey,
            width: size.width,
            height: size.height,
            decoration: BoxDecoration(
              color: surface.frameControlFill,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: surface.panelDialogLine),
            ),
            child: Stack(children: children),
          ),
        ),
      ],
    );
  }
}

/// The pen's Cancel and primary buttons, bottom right of a sheet.
class _Actions extends StatelessWidget {
  const new({
    required this.top,
    required this.primaryLabel,
    required this.primaryWidth,
    required this.primaryKey,
    required this.onCancel,
    required this.onPrimary,
  });

  final double top;
  final String primaryLabel;
  final double primaryWidth;
  final Key primaryKey;
  final VoidCallback? onCancel;
  final VoidCallback? onPrimary;

  @override
  Widget build(BuildContext context) => Positioned(
    right: 41,
    top: top,
    child: Row(
      children: [
        PanelButton(
          key: const Key('instruments_editor_cancel'),
          width: 125,
          tone: PanelButtonTone.quiet,
          label: context.l10n.cancel,
          onTap: onCancel,
        ),
        const SizedBox(width: 16),
        PanelButton(
          key: primaryKey,
          width: primaryWidth,
          tone: PanelButtonTone.selected,
          label: primaryLabel,
          onTap: onPrimary,
        ),
      ],
    ),
  );
}

/// The width of a MIDI input number field between its minus and plus: the
/// pen's 358 less the two buttons and their gaps.
const double _midiFieldWidth =
    358 - 2 * (PanelNumberStepper.buttonWidth + PanelNumberStepper.gap);

/// The MIDI input sheet (pen `kole9`): the device, the channel, the
/// range, what passes through, and the way to the remaps. Minus and plus
/// step each number for touch, through the same cubit calls as the field.
class MidiInputSheet extends StatelessWidget {
  /// Creates a [MidiInputSheet].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final state = context.watch<ControllerEditorCubit>().state;
    final cubit = context.read<ControllerEditorCubit>();
    final midi = state.midi;
    return InstrumentSheet(
      sheetKey: const Key('instruments_midi_input_sheet'),
      origin: const Offset(360, 172),
      size: const Size(1200, 737),
      children: [
        Positioned(
          left: 41,
          top: 41,
          child: PanelText(l10n.instrumentsMidiInputTitle, size: 34),
        ),
        Positioned(
          left: 41,
          top: 104,
          width: 1118,
          height: 64,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final (i, port) in state.ports.indexed)
                  Padding(
                    padding: EdgeInsets.only(left: i == 0 ? 0 : 16),
                    child: PanelButton(
                      key: Key('instruments_midi_port_${port.id}'),
                      width: 362,
                      autofocus: i == 0,
                      selected: port.id == midi.deviceId,
                      tone: port.id == midi.deviceId
                          ? PanelButtonTone.selected
                          : PanelButtonTone.plain,
                      label: port.online
                          ? port.name
                          : l10n.instrumentsPortDisconnected(port.name),
                      onTap: () => cubit.selectDevice(port.id),
                    ),
                  ),
              ],
            ),
          ),
        ),
        for (final (x, label) in [
          (41.0, l10n.instrumentsReceiveChannel),
          (421.0, l10n.instrumentsLowestNote),
          (801.0, l10n.instrumentsHighestNote),
        ])
          Positioned(left: x, top: 218, child: PanelText(label, size: 22)),
        Positioned(
          left: 41,
          top: 260,
          child: PanelNumberStepper(
            key: const Key('instruments_midi_channel_stepper'),
            value: midi.channel ?? 0,
            lowest: 0,
            highest: 16,
            semanticLabel: l10n.instrumentsReceiveChannel,
            onCommit: cubit.setChannel,
            child: PanelNumberField(
              key: const Key('instruments_midi_channel'),
              width: _midiFieldWidth,
              value: midi.channel ?? 0,
              min: 0,
              max: 16,
              semanticLabel: l10n.instrumentsReceiveChannel,
              display: (v) => v == 0 ? l10n.instrumentsAllChannels : '$v',
              trailingIcon: LucideIcons.chevronDown,
              onCommit: cubit.setChannel,
            ),
          ),
        ),
        Positioned(
          left: 421,
          top: 260,
          child: PanelNumberStepper(
            key: const Key('instruments_midi_low_stepper'),
            value: midi.low,
            lowest: 0,
            highest: midi.high,
            semanticLabel: l10n.instrumentsLowestNote,
            onCommit: cubit.setLow,
            child: PanelNumberField(
              key: const Key('instruments_midi_low'),
              width: _midiFieldWidth,
              value: midi.low,
              min: 0,
              max: 127,
              semanticLabel: l10n.instrumentsLowestNote,
              onCommit: cubit.setLow,
            ),
          ),
        ),
        Positioned(
          left: 801,
          top: 260,
          child: PanelNumberStepper(
            key: const Key('instruments_midi_high_stepper'),
            value: midi.high,
            lowest: midi.low,
            highest: 127,
            semanticLabel: l10n.instrumentsHighestNote,
            onCommit: cubit.setHigh,
            child: PanelNumberField(
              key: const Key('instruments_midi_high'),
              width: _midiFieldWidth,
              value: midi.high,
              min: 0,
              max: 127,
              semanticLabel: l10n.instrumentsHighestNote,
              onCommit: cubit.setHigh,
            ),
          ),
        ),
        Positioned(
          left: 41,
          top: 395,
          width: 1118,
          child: PanelText(
            state.layered.isEmpty
                ? l10n.instrumentsFullRange
                : l10n.instrumentsLayeredWith(state.layered.join(', ')),
            key: const Key('instruments_midi_layer_hint'),
            size: 19,
            color: surface.panelQuiet,
          ),
        ),
        Positioned(
          left: 41,
          top: 480,
          child: PanelText(
            l10n.instrumentsMidiExtras,
            size: 19,
            color: surface.panelQuiet,
          ),
        ),
        Positioned(
          left: 41,
          top: 547,
          child: PanelButton(
            key: const Key('instruments_midi_remapping'),
            width: 1118,
            height: 60,
            padding: 19,
            alignStart: true,
            trailingIcon: LucideIcons.chevronRight,
            label: l10n.instrumentsRemapping,
            onTap: cubit.openRemaps,
          ),
        ),
        _Actions(
          top: 631,
          primaryLabel: l10n.done,
          primaryWidth: 108,
          primaryKey: const Key('instruments_editor_done'),
          onCancel: state.saving ? null : () => Navigator.of(context).pop(),
          onPrimary: state.saving ? null : () => unawaited(cubit.done()),
        ),
      ],
    );
  }
}

/// A list of mappings (pen `Uv25f`): the computer key mappings, or the MIDI
/// note and pad remaps opened from MIDI input.
class MappingListSheet extends StatelessWidget {
  /// Creates a [MappingListSheet].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final state = context.watch<ControllerEditorCubit>().state;
    final cubit = context.read<ControllerEditorCubit>();
    final keys = state.kind == ControllerKind.keys;
    final sources = state.sources;
    final notes = state.rowNotes;
    final ports = {for (final p in state.ports) p.id: p.name};
    final device = ports[state.midi.deviceId] ?? state.midi.deviceId ?? '';
    return InstrumentSheet(
      sheetKey: const Key('instruments_mapping_list'),
      origin: const Offset(360, 181),
      size: const Size(1200, 718),
      children: [
        Positioned(
          left: 41,
          top: 53,
          child: PanelText(
            keys
                ? l10n.instrumentsKeyMappingsTitle
                : l10n.instrumentsMidiMappingsTitle,
            size: 34,
          ),
        ),
        Positioned(
          right: 41,
          top: 41,
          child: PanelButton(
            key: const Key('instruments_mapping_add'),
            width: 232,
            autofocus: true,
            tone: PanelButtonTone.selected,
            leadingIcon: LucideIcons.plus,
            label: l10n.instrumentsAddMapping,
            onTap: state.canAdd ? cubit.addMapping : null,
          ),
        ),
        Positioned(
          left: 41,
          top: 129,
          width: 1118,
          height: 460,
          child: sources.isEmpty
              ? Padding(
                  padding: const EdgeInsets.only(left: 6, top: 6),
                  child: PanelText(
                    l10n.instrumentsNoMappings,
                    size: 21,
                    color: surface.panelQuiet,
                  ),
                )
              : ListView(
                  padding: const EdgeInsets.only(top: 6),
                  children: [
                    for (final (i, source) in sources.indexed)
                      MappingRow(
                        key: Key('instruments_mapping_row_$i'),
                        index: i,
                        title: sourceTitle(l10n, source),
                        detail: sourceDetail(l10n, source, device),
                        notes: notes[i],
                      ),
                  ],
                ),
        ),
        _Actions(
          top: 613,
          primaryLabel: l10n.done,
          primaryWidth: 108,
          primaryKey: const Key('instruments_editor_done'),
          onCancel: state.saving
              ? null
              : () => keys ? Navigator.of(context).pop() : cubit.cancelRemaps(),
          onPrimary: keys
              ? (state.saving ? null : () => unawaited(cubit.done()))
              : cubit.keepRemaps,
        ),
      ],
    );
  }
}

/// The words for a mapping's source: the key, or the MIDI note or
/// controller.
String sourceTitle(AppLocalizations l10n, MappingSource source) =>
    switch (source) {
      KeySource(:final key) => key,
      MidiSource(trigger: RemapTrigger.note, :final number) =>
        l10n.instrumentsMidiNoteSource(noteName(number)),
      MidiSource(:final number) => l10n.instrumentsMidiCcSource(number),
    };

/// The line under a mapping's source: the computer keyboard, or the device
/// and channel.
String sourceDetail(
  AppLocalizations l10n,
  MappingSource source,
  String device,
) => switch (source) {
  KeySource() => l10n.instrumentsComputerKeyboard,
  MidiSource(channel: null) => l10n.instrumentsMidiSourceAnyChannel(device),
  MidiSource(:final channel?) => l10n.instrumentsMidiSourceDetail(
    device,
    channel,
  ),
};

/// One row of a mapping list: its source (tap to edit), the notes it
/// plays, and its remove button.
class MappingRow extends StatelessWidget {
  /// Creates a [MappingRow].
  const new({
    required this.index,
    required this.title,
    required this.detail,
    required this.notes,
    super.key,
  });

  /// The row's place in the list.
  final int index;

  /// The source's title.
  final String title;

  /// The source's detail line.
  final String detail;

  /// The notes it plays.
  final List<int> notes;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final cubit = context.read<ControllerEditorCubit>();
    return SizedBox(
      height: 95,
      child: Stack(
        children: [
          Positioned(
            left: 6,
            top: 0,
            child: PanelButton(
              key: Key('instruments_mapping_edit_$index'),
              width: 468,
              height: 83,
              radius: 8,
              padding: 25,
              alignStart: true,
              semanticLabel: '$title, $detail',
              onTap: () => cubit.editMapping(index),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  PanelText(title, size: 23),
                  const SizedBox(height: 6),
                  PanelText(detail, size: 18, color: surface.panelValue),
                ],
              ),
            ),
          ),
          Positioned(
            left: 494,
            top: 29,
            child: Icon(
              LucideIcons.chevronRight,
              size: 24,
              color: surface.frameText,
            ),
          ),
          Positioned(
            left: 546,
            top: 27,
            width: 470,
            child: PanelText(
              notes.map(noteName).join(' '),
              size: 23,
              mono: true,
            ),
          ),
          Positioned(
            left: 1034,
            top: 9,
            child: PanelButton(
              key: Key('instruments_mapping_remove_$index'),
              width: 64,
              tone: PanelButtonTone.quiet,
              radius: 8,
              icon: LucideIcons.x,
              semanticLabel: l10n.instrumentsRemoveMapping(index + 1),
              onTap: () => cubit.removeMapping(index),
            ),
          ),
        ],
      ),
    );
  }
}

/// The mapping editor (pen `t00H3H`): Learn the control, choose the notes
/// by Learn, number or the keyboard, and keep the mapping.
class MappingEditorSheet extends StatelessWidget {
  /// Creates a [MappingEditorSheet].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final state = context.watch<ControllerEditorCubit>().state;
    final cubit = context.read<ControllerEditorCubit>();
    final draft = state.editor;
    if (draft == null) return const SizedBox.shrink();
    final keys = state.kind == ControllerKind.keys;
    final ports = {for (final p in state.ports) p.id: p.name};
    final deviceId = draft.device ?? state.midi.deviceId;
    final device = ports[deviceId] ?? deviceId ?? '';
    final source = draft.source;
    final learningSource = draft.learning == MappingLearn.source;
    final buttons = state.kind == ControllerKind.buttons;
    final title = switch ((keys, draft.index == null)) {
      _ when buttons => l10n.instrumentsButtonNotes,
      (true, true) => l10n.instrumentsAddKeyMapping,
      (true, false) => l10n.instrumentsEditKeyMapping,
      (false, true) => l10n.instrumentsAddMidiMapping,
      (false, false) => l10n.instrumentsEditMidiMapping,
    };
    final message = state.conflict
        ? l10n.instrumentsMappingConflict
        : draft.keyRefused
        ? l10n.instrumentsKeyRefused
        : null;
    return InstrumentSheet(
      sheetKey: const Key('instruments_mapping_editor'),
      origin: const Offset(360, 160),
      size: const Size(1200, 761),
      children: [
        Positioned(left: 41, top: 41, child: PanelText(title, size: 34)),
        if (!buttons)
          Positioned(
            left: 41,
            top: 104,
            child: _Field(
              children: [
                Positioned(
                  left: 23,
                  top: 22,
                  child: PanelText(
                    l10n.instrumentsMappingControl,
                    size: 22,
                    color: surface.panelValue,
                  ),
                ),
                Positioned(
                  left: 23,
                  top: 64,
                  child: PanelText(
                    keys
                        ? l10n.instrumentsComputerKey
                        : l10n.instrumentsMidiNoteOrButton,
                    size: 22,
                  ),
                ),
                Positioned(
                  left: 23,
                  top: 107,
                  child: PanelButton(
                    key: const Key('instruments_mapping_learn'),
                    width: 501,
                    autofocus: true,
                    tone: learningSource
                        ? PanelButtonTone.selected
                        : PanelButtonTone.plain,
                    selected: learningSource,
                    label: learningSource
                        ? (keys
                              ? l10n.instrumentsPressAKey
                              : l10n.instrumentsWaitingForMidi)
                        : source != null
                        ? sourceTitle(l10n, source)
                        : l10n.instrumentsLearnControl,
                    onTap: cubit.learnSource,
                  ),
                ),
                Positioned(
                  left: 23,
                  top: 186,
                  width: 501,
                  child: PanelText(
                    source != null
                        ? sourceDetail(l10n, source, device)
                        : keys
                        ? l10n.instrumentsLearnKeyHint
                        : l10n.instrumentsLearnMidiHint,
                    size: 19,
                    color: surface.panelValue,
                    align: TextAlign.center,
                  ),
                ),
              ],
            ),
          ),
        Positioned(
          // The notes alone take the whole width.
          left: buttons ? 41 : 612,
          top: 104,
          child: _Field(
            width: buttons ? 1118 : 547,
            children: [
              Positioned(
                left: 23,
                top: 22,
                child: PanelText(
                  l10n.instrumentsMappingNotes,
                  size: 22,
                  color: surface.panelValue,
                ),
              ),
              Positioned(
                left: 27,
                top: 69,
                width: buttons ? 1068 : 497,
                height: 66,
                child: draft.notes.isEmpty
                    ? Align(
                        alignment: Alignment.centerLeft,
                        child: PanelText(
                          l10n.instrumentsChooseBelow,
                          size: 19,
                          color: surface.panelQuiet,
                        ),
                      )
                    : ListView(
                        scrollDirection: Axis.horizontal,
                        children: [
                          for (final note in draft.notes)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: PanelButton(
                                key: Key('instruments_mapping_chip_$note'),
                                height: 66,
                                padding: 17,
                                tone: PanelButtonTone.selected,
                                semanticLabel: l10n.instrumentsRemoveNote(
                                  noteName(note),
                                ),
                                onTap: () => cubit.toggleNote(note),
                                child: PanelText(
                                  noteName(note),
                                  size: 28,
                                  mono: true,
                                ),
                              ),
                            ),
                        ],
                      ),
              ),
              Positioned(
                left: 23,
                top: 173,
                child: Row(
                  children: [
                    PanelButton(
                      key: const Key('instruments_mapping_learn_notes'),
                      width: 140,
                      fontSize: 20,
                      tone: draft.learning == MappingLearn.notes
                          ? PanelButtonTone.selected
                          : PanelButtonTone.plain,
                      selected: draft.learning == MappingLearn.notes,
                      label: draft.learning == MappingLearn.notes
                          ? l10n.instrumentsPlayNotesNow
                          : l10n.instrumentsLearnNotes,
                      onTap: cubit.learnNotes,
                    ),
                    const SizedBox(width: 12),
                    PanelNumberStepper(
                      key: const Key('instruments_mapping_entry_stepper'),
                      value: draft.entry,
                      lowest: 0,
                      highest: 127,
                      semanticLabel: l10n.instrumentsNoteNumber,
                      onCommit: cubit.setEntry,
                      child: PanelNumberField(
                        key: const Key('instruments_mapping_entry'),
                        width: 105,
                        value: draft.entry,
                        min: 0,
                        max: 127,
                        semanticLabel: l10n.instrumentsNoteNumber,
                        onCommit: cubit.setEntry,
                      ),
                    ),
                    const SizedBox(width: 12),
                    PanelButton(
                      key: const Key('instruments_mapping_add_note'),
                      width: 115,
                      fontSize: 20,
                      label: l10n.instrumentsAddNote,
                      onTap: draft.notes.length < maxMappingNotes
                          ? cubit.addEntry
                          : null,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        Positioned(
          left: 41,
          top: 398,
          child: PanelText(
            l10n.instrumentsNotesToPlay,
            size: 21,
            color: surface.panelValue,
          ),
        ),
        Positioned(
          left: 879,
          top: 388,
          child: PanelButton(
            key: const Key('instruments_mapping_view_down'),
            width: 62,
            height: 48,
            tone: PanelButtonTone.quiet,
            icon: LucideIcons.minus,
            semanticLabel: l10n.instrumentsLowerOctave,
            onTap: draft.viewBase > 0 ? () => cubit.pageView(-1) : null,
          ),
        ),
        Positioned(
          left: 941,
          top: 388,
          width: 156,
          height: 48,
          child: Center(
            child: PanelText(
              l10n.instrumentsViewRange(
                noteName(draft.viewBase),
                noteName(draft.viewBase + 24),
              ),
              key: const Key('instruments_mapping_view'),
              size: 21,
            ),
          ),
        ),
        Positioned(
          left: 1097,
          top: 388,
          child: PanelButton(
            key: const Key('instruments_mapping_view_up'),
            width: 62,
            height: 48,
            tone: PanelButtonTone.quiet,
            icon: LucideIcons.plus,
            semanticLabel: l10n.instrumentsHigherOctave,
            onTap: draft.viewBase < 96 ? () => cubit.pageView(1) : null,
          ),
        ),
        Positioned(
          left: 41,
          top: 456,
          width: 1118,
          height: 176,
          child: Container(
            padding: const EdgeInsets.all(4),
            decoration: BoxDecoration(
              color: surface.panelWell,
              borderRadius: BorderRadius.circular(6),
            ),
            child: PianoKeys(
              base: draft.viewBase,
              marked: draft.notes.toSet(),
              keyPrefix: 'instruments_mapping_key_',
              blackSize: const Size(49, 107),
              markedWhite: chosenWhiteKey,
              markedBlack: chosenBlackKey,
              labelColor: chosenKeyLabel,
              onDown: (_, note) => cubit.toggleNote(note),
            ),
          ),
        ),
        if (message != null)
          Positioned(
            left: 41,
            top: 677,
            width: 700,
            child: PanelText(
              message,
              key: const Key('instruments_mapping_message'),
              size: 19,
              color: surface.warning,
            ),
          ),
        _Actions(
          top: 656,
          primaryLabel: buttons
              ? l10n.instrumentsUseNotes
              : l10n.instrumentsUseMapping,
          primaryWidth: 192,
          primaryKey: const Key('instruments_mapping_keep'),
          onCancel: cubit.cancelMapping,
          onPrimary: state.canKeep ? cubit.keepMapping : null,
        ),
      ],
    );
  }
}

/// One of the mapping editor's two fields: an outlined box.
class _Field extends StatelessWidget {
  const new({required this.children, this.width = 547});

  final double width;

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: 260,
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(8),
      border: Border.all(color: context.surface.menuArtLine),
    ),
    child: Stack(children: children),
  );
}
