import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/common/leave_guard.dart';
import 'package:segno/common/sheet_scroll_fade.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/instruments/cubit/controller_editor_cubit.dart';
import 'package:segno/instruments/view/board_keys.dart';
import 'package:segno/instruments/view/instrument_labels.dart';
import 'package:segno/instruments/view/note_range_strip.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/edit_panel/edit_panel_parts.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/theme/theme.dart';

/// Opens instrument [instrumentId]'s [kind] editor over the page: MIDI input
/// (board `InstrMidiInput`) or the computer keys (`InstrKeys`), with the
/// notes editor of one key or pad (`InstrKeyEdit`), or the notes the pedals
/// play (`InstrPedalNotes`, that editor without a key). Dismissing the popup
/// is Back, which goes back one page and asks about its edits first.
Future<void> showControllerEditor(
  BuildContext context, {
  required String instrumentId,
  required ControllerKind kind,
}) {
  final settings = context.read<InstrumentSettings>();
  final midi = context.read<MidiDeviceRepository>();
  final notices = context.read<NoticesCubit>();
  return showSystemSheet<void>(
    context,
    underBand: true,
    scrim: context.stagePalette.popupPageScrim,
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

/// The popup: one box whose pages (MIDI input, the list, the notes editor)
/// fade into each other.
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

  /// Leaves the page in view by Back or a tap outside: at once when nothing
  /// changed on it, else as the leave sheet is answered. A nested page's
  /// edits go into the popup's draft, so it asks to apply them.
  Future<void> _leavePage(ControllerEditorCubit cubit) async {
    final state = cubit.state;
    if (!state.changed) return cubit.back();
    // What is asked about stays as the player last saw it.
    cubit.stopLearn();
    final nested = state.page != state.sheet;
    final choice = await showLeaveSheet(
      context,
      canSave: state.canKeepPage,
      applies: nested,
    );
    if (!mounted) return;
    if (choice == LeaveChoice.save && !cubit.state.canKeepPage) return;
    switch (choice) {
      case LeaveChoice.save:
        switch (state.page) {
          case ControllerPage.main:
            await cubit.done();
          case ControllerPage.remaps:
            cubit.keepRemaps();
          case ControllerPage.mapping:
            cubit.keepMapping();
        }
      case LeaveChoice.discard when nested:
        cubit.back();
      case LeaveChoice.discard:
        Navigator.of(context).pop();
      case null:
    }
  }

  static bool _learningKey(ControllerEditorState state) =>
      state.kind == ControllerKind.keys &&
      state.editor?.learning == MappingLearn.source;

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<ControllerEditorCubit>();
    final state = context.watch<ControllerEditorCubit>().state;
    return MultiBlocListener(
      listeners: [
        BlocListener<ControllerEditorCubit, ControllerEditorState>(
          listenWhen: (a, b) => !a.finished && b.finished,
          listener: (context, _) => Navigator.of(context).pop(),
        ),
        BlocListener<ControllerEditorCubit, ControllerEditorState>(
          listenWhen: (a, b) => !a.dropped && b.dropped,
          listener: (context, _) {
            // Already closing: there is nothing left to close or to say.
            final popup = ModalRoute.of(context);
            if (popup == null || !popup.isActive) return;
            context.read<NoticesCubit>().show(
              Notice(
                id: AppNoticeId.instruments,
                title: (l10n) => l10n.instrumentsEditorClosed,
              ),
            );
            // The question about its edits closes with it.
            Navigator.of(context)
              ..popUntil((route) => route == popup)
              ..pop();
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
        // popup: the write would land after a close that reads as Cancel.
        canPop: state.page == state.sheet && !state.saving && !state.changed,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && !cubit.state.saving) unawaited(_leavePage(cubit));
        },
        child: Focus(
          focusNode: _learning,
          skipTraversal: true,
          onKeyEvent: (_, event) => _learnKey(cubit, event),
          child: IgnorePointer(
            // Edits made after Done would be lost when the popup closes.
            ignoring: state.saving,
            child: _PopupBox(
              kind: state.kind,
              // Each page draws the state it is given, so the one fading out
              // keeps what it showed.
              child: AnimatedSwitcher(
                duration: kSystemPageFade,
                switchInCurve: Curves.easeOut,
                switchOutCurve: Curves.easeOut,
                layoutBuilder: (current, previous) => Stack(
                  fit: StackFit.expand,
                  children: [
                    for (final page in [...previous, ?current])
                      IgnorePointer(
                        key: page.key,
                        ignoring: page != current,
                        child: ExcludeFocus(
                          excluding: page != current,
                          child: page,
                        ),
                      ),
                  ],
                ),
                child: switch (state.page) {
                  ControllerPage.main when state.kind == ControllerKind.midi =>
                    MidiInputPage(
                      key: const Key('instruments_midi_input_sheet'),
                      state: state,
                    ),
                  ControllerPage.main ||
                  ControllerPage.remaps => MappingListPage(
                    key: const Key('instruments_mapping_list'),
                    state: state,
                  ),
                  ControllerPage.mapping => NotesEditorPage(
                    key: const Key('instruments_mapping_editor'),
                    state: state,
                    draft: state.editor!,
                  ),
                },
              ),
            ),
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

/// The boards' popup box, 1240 wide. It keeps one height for all its pages:
/// the notes editor's, the tallest.
class _PopupBox extends StatelessWidget {
  const new({required this.kind, required this.child});

  final ControllerKind kind;
  final Widget child;

  static const double _width = 1240;

  /// The notes editor's height with its key row (`InstrKeyEdit`).
  static const double _height = 742;

  /// The notes editor's height without one (`InstrPedalNotes`).
  static const double _notesHeight = 650;

  @override
  Widget build(BuildContext context) => Material(
    type: MaterialType.transparency,
    child: Container(
      key: const Key('instruments_popup'),
      width: _width,
      height: kind == ControllerKind.buttons ? _notesHeight : _height,
      padding: const EdgeInsets.symmetric(horizontal: 52, vertical: 44),
      decoration: BoxDecoration(
        color: context.stagePalette.panel,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: context.stagePalette.edge, width: 2),
        boxShadow: [
          BoxShadow(
            color: context.stagePalette.popupPageShadow,
            offset: const Offset(0, 30),
            blurRadius: 80,
          ),
        ],
      ),
      child: child,
    ),
  );
}

/// A page's title (44/700) with an optional [help] line (24) under it.
class _PopupTitle extends StatelessWidget {
  const new(this.title, {this.help});

  final String title;
  final String? help;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    spacing: 8,
    children: [
      _Line(
        height: 48,
        child: BoardText(title, size: 44, weight: FontWeight.w700),
      ),
      if (help case final help?)
        _Line(
          height: 34,
          child: BoardText(help, size: 24, color: context.stagePalette.muted),
        ),
    ],
  );
}

/// One line of text centred in the boards' line [height], whatever its
/// font's own is.
class _Line extends StatelessWidget {
  const new({required this.height, required this.child});

  final double height;
  final Widget child;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: OverflowBox(
      alignment: Alignment.centerLeft,
      minHeight: 0,
      maxHeight: double.infinity,
      child: child,
    ),
  );
}

/// The MIDI input page (`InstrMidiInput`): the device, the channel, the
/// range of notes, and the way to the remaps.
class MidiInputPage extends StatelessWidget {
  /// Creates a [MidiInputPage].
  const new({required this.state, super.key});

  /// What it shows.
  final ControllerEditorState state;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<ControllerEditorCubit>();
    final midi = state.midi;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _PopupTitle(l10n.instrumentsMidiInput),
        const SizedBox(height: 28),
        BoardText(l10n.instrumentsKeyboard, size: 24, weight: FontWeight.w700),
        const SizedBox(height: 12),
        SizedBox(
          height: 76,
          child: state.ports.isEmpty
              ? Align(
                  alignment: Alignment.centerLeft,
                  child: BoardText(
                    l10n.instrumentsNoDevice,
                    size: 24,
                    color: context.stagePalette.muted,
                  ),
                )
              : _Devices(ports: state.ports, chosen: midi.deviceId),
        ),
        const SizedBox(height: 28),
        Row(
          spacing: 36,
          children: [
            Expanded(
              child: _Stepper(
                key: const Key('instruments_midi_channel'),
                label: l10n.instrumentsChannel,
                value: midi.channel == null
                    ? l10n.instrumentsAllChannels
                    : '${midi.channel}',
                onDown: midi.channel == null
                    ? null
                    : () => cubit.setChannel(midi.channel! - 1),
                onUp: midi.channel == 16
                    ? null
                    : () => cubit.setChannel((midi.channel ?? 0) + 1),
              ),
            ),
            Expanded(
              child: _Stepper(
                key: const Key('instruments_midi_low'),
                label: l10n.instrumentsLowestNote,
                value: noteName(midi.low),
                onDown: midi.low == 0 ? null : () => cubit.setLow(midi.low - 1),
                onUp: midi.low == midi.high
                    ? null
                    : () => cubit.setLow(midi.low + 1),
              ),
            ),
            Expanded(
              child: _Stepper(
                key: const Key('instruments_midi_high'),
                label: l10n.instrumentsHighestNote,
                value: noteName(midi.high),
                onDown: midi.high == midi.low
                    ? null
                    : () => cubit.setHigh(midi.high - 1),
                onUp: midi.high == 127
                    ? null
                    : () => cubit.setHigh(midi.high + 1),
              ),
            ),
          ],
        ),
        const SizedBox(height: 28),
        NoteRangeStrip(
          low: midi.low,
          high: midi.high,
          cells: 54,
          gap: 3,
          height: 44,
          off: context.stagePalette.tileEdge,
        ),
        const SizedBox(height: 28),
        SizedBox(
          height: 2,
          child: ColoredBox(color: context.stagePalette.divider),
        ),
        BoardLinkRow(
          key: const Key('instruments_midi_remapping'),
          label: l10n.instrumentsNoteAndPadRemapping,
          sub: l10n.instrumentsRemappingHelp,
          value: midi.remaps.isEmpty
              ? l10n.instrumentsRemapsNone
              : l10n.instrumentsKeyMappings(midi.remaps.length),
          last: true,
          onTap: cubit.openRemaps,
        ),
        const Spacer(),
        Row(
          spacing: 14,
          children: [
            BoardButton(
              key: const Key('instruments_editor_cancel'),
              label: l10n.cancel,
              onTap: state.saving ? null : () => Navigator.of(context).pop(),
            ),
            Expanded(
              child: state.layered.isEmpty
                  ? const SizedBox.shrink()
                  : BoardText(
                      l10n.instrumentsLayeredWith(state.layered.join(', ')),
                      key: const Key('instruments_midi_layer_hint'),
                      size: 22,
                      color: context.stagePalette.muted,
                      maxLines: 2,
                    ),
            ),
            BoardButton(
              key: const Key('instruments_editor_done'),
              label: l10n.done,
              primary: true,
              onTap: state.saving ? null : () => unawaited(cubit.done()),
            ),
          ],
        ),
      ],
    );
  }
}

/// The MIDI devices as option tiles: up to three share the width; more, or
/// names too long for their share, scroll sideways and fade at the edge.
class _Devices extends StatefulWidget {
  const new({required this.ports, required this.chosen});

  final List<MidiPort> ports;
  final String? chosen;

  @override
  State<_Devices> createState() => _DevicesState();
}

class _DevicesState extends State<_Devices> {
  /// The tile of the device chosen when the page opened.
  final GlobalKey _opened = GlobalKey();
  late final String? _openedOn;

  @override
  void initState() {
    super.initState();
    _openedOn = widget.chosen;
    // The chosen device is in view when the page opens.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final tile = _opened.currentContext;
      if (tile == null || !tile.mounted) return;
      Scrollable.ensureVisible(tile, alignment: 0.5);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<ControllerEditorCubit>();
    final ports = widget.ports;
    // The encoder starts on the chosen device, or on the first.
    final start = math.max(0, ports.indexWhere((p) => p.id == _openedOn));
    return LayoutBuilder(
      builder: (context, box) {
        final shown = math.min(ports.length, 3);
        final share = (box.maxWidth - 10 * (shown - 1)) / shown;
        return ScrollEdgeFade(
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              spacing: 10,
              children: [
                for (final (i, port) in ports.indexed)
                  ConstrainedBox(
                    key: port.id == _openedOn ? _opened : null,
                    constraints: BoxConstraints(
                      minWidth: share,
                      maxWidth: box.maxWidth,
                    ),
                    child: BoardOption(
                      key: Key('instruments_midi_port_${port.id}'),
                      label: port.name,
                      sub: port.online
                          ? null
                          : l10n.instrumentsDeviceNotConnected,
                      fontSize: 25,
                      minHeight: 76,
                      tickRoom: true,
                      autofocus: i == start,
                      selected: port.id == widget.chosen,
                      onTap: () => cubit.selectDevice(port.id),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// A named value between minus and plus; each is off (null) at its limit.
class _Stepper extends StatelessWidget {
  const new({
    required this.label,
    required this.value,
    required this.onDown,
    required this.onUp,
    super.key,
  });

  final String label;
  final String value;
  final VoidCallback? onDown;
  final VoidCallback? onUp;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        BoardText(label, size: 24, weight: FontWeight.w700),
        Row(
          spacing: 10,
          children: [
            _StepButton(
              key: const Key('step_down'),
              glyph: BoardGlyph.minus,
              semanticLabel: '$label, ${l10n.instrumentsStepDown}',
              onStep: onDown,
            ),
            Expanded(
              child: BoardText(
                value,
                size: 30,
                weight: FontWeight.w700,
                align: TextAlign.center,
              ),
            ),
            _StepButton(
              key: const Key('step_up'),
              glyph: BoardGlyph.plus,
              semanticLabel: '$label, ${l10n.instrumentsStepUp}',
              onStep: onUp,
            ),
          ],
        ),
      ],
    );
  }
}

/// A 72 px minus or plus: one step on a tap, and while held one more every
/// [repeatEvery] after [repeatDelay], the stage tempo's timing. The
/// encoder's press steps once.
class _StepButton extends StatefulWidget {
  const new({
    required this.glyph,
    required this.semanticLabel,
    required this.onStep,
    super.key,
  });

  static const Duration repeatDelay = Duration(milliseconds: 400);
  static const Duration repeatEvery = Duration(milliseconds: 100);

  final BoardGlyph glyph;
  final String semanticLabel;

  /// One step; null at the value's limit.
  final VoidCallback? onStep;

  @override
  State<_StepButton> createState() => _StepButtonState();
}

class _StepButtonState extends State<_StepButton> {
  Timer? _hold;

  /// Whether the hold in progress has stepped, so its release adds no step.
  bool _repeated = false;

  void _down(PointerDownEvent _) {
    _repeated = false;
    _stop();
    if (widget.onStep == null) return;
    _hold = Timer(_StepButton.repeatDelay, () {
      _repeat();
      if (_hold == null) return;
      _hold = Timer.periodic(_StepButton.repeatEvery, (_) => _repeat());
    });
  }

  void _repeat() {
    final step = widget.onStep;
    if (step == null) return _stop();
    _repeated = true;
    step();
  }

  void _stop() {
    _hold?.cancel();
    _hold = null;
  }

  /// The tap a release makes runs later in the same pointer event and reads
  /// [_repeated]; after it the hold is over.
  void _up(PointerUpEvent _) {
    _stop();
    if (_repeated) scheduleMicrotask(() => _repeated = false);
  }

  void _cancel(PointerCancelEvent _) {
    _stop();
    _repeated = false;
  }

  /// A finger that slides off the button ends the hold.
  void _move(PointerMoveEvent event) {
    if (!(Offset.zero & const Size.square(72)).contains(event.localPosition)) {
      _stop();
    }
  }

  void _tap() {
    if (!_repeated) widget.onStep?.call();
  }

  @override
  void didUpdateWidget(_StepButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The limit reached mid-hold ends the hold.
    if (widget.onStep == null) _stop();
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerDown: _down,
    onPointerMove: _move,
    onPointerUp: _up,
    onPointerCancel: _cancel,
    child: BoardTappable(
      semanticLabel: widget.semanticLabel,
      onTap: widget.onStep == null ? null : _tap,
      builder: (context, pressed) => AnimatedContainer(
        duration: boardPressEase(pressed),
        curve: Curves.easeOut,
        width: 72,
        height: 72,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: pressed
              ? context.stagePalette.buttonPressed
              : context.stagePalette.sheet,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: pressed
                ? context.stagePalette.edgePressed
                : context.stagePalette.edge,
            width: 2,
          ),
        ),
        child: BoardGlyphView(
          glyph: widget.glyph,
          color: context.stagePalette.ink,
          size: 28,
          stroke: 2.8,
        ),
      ),
    ),
  );
}

/// The list page (`InstrKeys`): the computer keys, or the MIDI note and pad
/// remaps, as keycaps with the notes each plays. More than fit scroll and
/// fade at the edge.
class MappingListPage extends StatelessWidget {
  /// Creates a [MappingListPage].
  const new({required this.state, super.key});

  /// What it shows.
  final ControllerEditorState state;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<ControllerEditorCubit>();
    final keys = state.kind == ControllerKind.keys;
    final sources = state.sources;
    final notes = state.rowNotes;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 28,
      children: [
        _PopupTitle(
          keys
              ? l10n.instrumentsComputerKeys
              : l10n.instrumentsNoteAndPadRemapping,
          help: keys ? l10n.instrumentsKeysHelp : l10n.instrumentsPadsHelp,
        ),
        Expanded(
          child: sources.isEmpty
              ? Align(
                  alignment: Alignment.topLeft,
                  child: BoardText(
                    l10n.instrumentsNoMappings,
                    size: 24,
                    color: context.stagePalette.muted,
                  ),
                )
              : SheetScrollFade(
                  child: GridView.builder(
                    // Back from the editor, the list is where it was.
                    key: const PageStorageKey('instruments_mapping_grid'),
                    padding: EdgeInsets.zero,
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 4,
                          mainAxisExtent: 96,
                          mainAxisSpacing: 10,
                          crossAxisSpacing: 10,
                        ),
                    itemCount: sources.length,
                    itemBuilder: (context, i) => _MappingTile(
                      key: Key('instruments_mapping_$i'),
                      source: sources[i],
                      device: _deviceName(state, null),
                      notes: notes[i],
                      onTap: () => cubit.editMapping(i),
                    ),
                  ),
                ),
        ),
        Row(
          spacing: 14,
          children: [
            BoardButton(
              key: const Key('instruments_editor_cancel'),
              label: l10n.cancel,
              onTap: state.saving
                  ? null
                  : keys
                  ? () => Navigator.of(context).pop()
                  : cubit.cancelRemaps,
            ),
            BoardButton(
              key: const Key('instruments_mapping_add'),
              label: keys ? l10n.instrumentsAddKey : l10n.instrumentsAddPad,
              autofocus: true,
              onTap: state.canAdd ? cubit.addMapping : null,
            ),
            const Spacer(),
            BoardButton(
              key: const Key('instruments_editor_done'),
              label: l10n.done,
              primary: true,
              onTap: state.saving
                  ? null
                  : keys
                  ? () => unawaited(cubit.done())
                  : cubit.keepRemaps,
            ),
          ],
        ),
      ],
    );
  }
}

/// The name of the device a remap plays from: the one [learned], or the
/// MIDI input's.
String _deviceName(ControllerEditorState state, String? learned) {
  final id = learned ?? state.midi.deviceId;
  return state.ports.where((p) => p.id == id).firstOrNull?.name ?? id ?? '';
}

/// What a keycap says for [source]: the key, the note's name, or the
/// controller.
String _capLabel(AppLocalizations l10n, MappingSource source) =>
    switch (source) {
      KeySource(:final key) => key,
      MidiSource(trigger: RemapTrigger.note, :final number) => noteName(number),
      MidiSource(:final number) => l10n.instrumentsMidiCcSource(number),
    };

/// Where [source] is heard: [device] and its channel, or null for a
/// computer key.
String? _sourceDetail(
  AppLocalizations l10n,
  MappingSource source,
  String device,
) => switch (source) {
  KeySource() => null,
  MidiSource(channel: null) => l10n.instrumentsMidiSourceAnyChannel(device),
  MidiSource(:final channel?) => l10n.instrumentsMidiSourceDetail(
    device,
    channel,
  ),
};

/// A key or pad of the list: its keycap and the notes it plays.
class _MappingTile extends StatelessWidget {
  const new({
    required this.source,
    required this.device,
    required this.notes,
    required this.onTap,
    super.key,
  });

  final MappingSource source;
  final String device;
  final List<int> notes;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cap = _capLabel(l10n, source);
    final names = notes.map(noteName).join(' ');
    return BoardTappable(
      semanticLabel: [
        cap,
        ?_sourceDetail(l10n, source, device),
        names,
      ].join(', '),
      radius: 14,
      onTap: onTap,
      builder: (context, pressed) => AnimatedContainer(
        duration: boardPressEase(pressed),
        curve: Curves.easeOut,
        padding: const EdgeInsets.symmetric(horizontal: 18),
        decoration: BoxDecoration(
          color: pressed
              ? context.stagePalette.buttonPressed
              : context.stagePalette.sheet,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: context.stagePalette.tileEdge, width: 2),
        ),
        child: Row(
          children: [
            _KeyCap(cap),
            const SizedBox(width: 18),
            Expanded(child: _FittedNotes(names)),
            BoardGlyphView(
              glyph: BoardGlyph.chevron,
              color: context.stagePalette.dim,
              size: 26,
              stroke: 2.6,
            ),
          ],
        ),
      ),
    );
  }
}

/// A tile's notes, 26 px as drawn; a chord too long for the tile wraps and
/// takes the largest size that shows every note.
class _FittedNotes extends StatelessWidget {
  const new(this.names);

  final String names;

  static const _sizes = [26.0, 22.0, 19.0, 16.0];

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final scaler = MediaQuery.textScalerOf(context);
      final base = DefaultTextStyle.of(context).style;
      bool fits(double size) {
        final painter = TextPainter(
          text: TextSpan(
            text: names,
            style: base.merge(
              TextStyle(
                fontSize: size,
                fontWeight: FontWeight.w700,
                height: 1.2,
                letterSpacing: 0,
              ),
            ),
          ),
          textDirection: Directionality.of(context),
          textScaler: scaler,
        )..layout(maxWidth: box.maxWidth);
        final fits =
            painter.minIntrinsicWidth <= box.maxWidth &&
            painter.height <= box.maxHeight;
        painter.dispose();
        return fits;
      }

      return BoardText(
        names,
        size: _sizes.firstWhere(fits, orElse: () => _sizes.last),
        weight: FontWeight.w700,
        height: 1.2,
        maxLines: 6,
      );
    },
  );
}

/// The boards' keycap: a 64 px key with a thicker foot, wider for a longer
/// label; empty before a key is chosen.
class _KeyCap extends StatelessWidget {
  const new(this.label, {super.key});

  final String label;

  @override
  Widget build(BuildContext context) => Container(
    constraints: const BoxConstraints(minWidth: 64),
    height: 64,
    padding: const EdgeInsets.symmetric(horizontal: 8),
    decoration: BoxDecoration(
      color: context.stagePalette.toast,
      borderRadius: BorderRadius.circular(12),
      border: Border(
        top: BorderSide(color: context.stagePalette.numberEdge, width: 2),
        left: BorderSide(color: context.stagePalette.numberEdge, width: 2),
        right: BorderSide(color: context.stagePalette.numberEdge, width: 2),
        bottom: BorderSide(color: context.stagePalette.numberEdge, width: 5),
      ),
    ),
    child: Center(
      widthFactor: 1,
      child: BoardText(
        label,
        size: label.length > 3 ? 20 : 28,
        weight: FontWeight.w800,
      ),
    ),
  );
}

/// The notes editor (`InstrKeyEdit`): the key or pad, the notes it plays,
/// learned by playing or tapped on the keyboard. For the notes the pedals
/// play (`InstrPedalNotes`) there is no key row and nothing to remove.
class NotesEditorPage extends StatelessWidget {
  /// Creates a [NotesEditorPage].
  const new({required this.state, required this.draft, super.key});

  /// What it shows.
  final ControllerEditorState state;

  /// The mapping edited.
  final MappingDraft draft;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<ControllerEditorCubit>();
    final pedals = state.kind == ControllerKind.buttons;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _PopupTitle(switch (state.kind) {
          ControllerKind.keys => l10n.instrumentsComputerKey,
          ControllerKind.midi => l10n.instrumentsPadOrNote,
          ControllerKind.buttons => l10n.instrumentsButtonNotes,
        }),
        const SizedBox(height: 28),
        if (!pedals) ...[
          _SourceRow(state: state, draft: draft),
          const SizedBox(height: 28),
        ],
        Row(
          spacing: 12,
          children: [
            _RowLabel(l10n.instrumentsMappingNotes),
            Expanded(
              child: SizedBox(height: 64, child: _NoteChips(draft.notes)),
            ),
            BoardButton(
              key: const Key('instruments_mapping_learn_notes'),
              label: draft.learning == MappingLearn.notes
                  ? l10n.instrumentsPlayNotesNow
                  : l10n.instrumentsLearnNotes,
              anchor: AlignmentDirectional.centerEnd,
              autofocus: pedals,
              onTap: cubit.learnNotes,
            ),
          ],
        ),
        const SizedBox(height: 28),
        Row(
          spacing: 12,
          children: [
            Expanded(
              child: BoardText(
                state.notesFull
                    ? l10n.instrumentsNotesFull(maxMappingNotes)
                    : l10n.instrumentsNotesToPlay,
                key: const Key('instruments_mapping_hint'),
                size: 24,
                color: context.stagePalette.muted,
                maxLines: 2,
              ),
            ),
            BoardButton(
              key: const Key('instruments_mapping_view_down'),
              label: l10n.instrumentsOctaveDown,
              onTap: draft.viewBase > 0 ? () => cubit.pageView(-1) : null,
            ),
            BoardButton(
              key: const Key('instruments_mapping_view_up'),
              label: l10n.instrumentsOctaveUp,
              onTap: draft.viewBase < 96 ? () => cubit.pageView(1) : null,
            ),
          ],
        ),
        const SizedBox(height: 14),
        SizedBox(
          height: 220,
          child: BoardKeys(
            base: draft.viewBase,
            held: draft.notes.toSet(),
            look: BoardKeysLook.sheet,
            onDown: (_, note) => cubit.toggleNote(note),
          ),
        ),
        const Spacer(),
        Row(
          spacing: 14,
          children: [
            BoardButton(
              key: const Key('instruments_editor_cancel'),
              label: l10n.cancel,
              onTap: state.saving ? null : cubit.cancelMapping,
            ),
            if (draft.index != null)
              BoardButton(
                key: const Key('instruments_mapping_remove'),
                label: l10n.instrumentsRemoveKey,
                ink: context.stagePalette.remove,
                onTap: cubit.removeMapping,
              ),
            const Spacer(),
            BoardButton(
              key: const Key('instruments_mapping_keep'),
              label: l10n.instrumentsUseNotes,
              primary: true,
              onTap: state.canKeep && !state.saving ? cubit.keepMapping : null,
            ),
          ],
        ),
      ],
    );
  }
}

/// An editor row's name, 130 px wide (24/700).
class _RowLabel extends StatelessWidget {
  const new(this.label);

  final String label;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: 130,
    child: BoardText(label, size: 24, weight: FontWeight.w700),
  );
}

/// The editor's key or pad: its keycap, what Learn waits for or why the key
/// cannot be used, and the button that learns another.
class _SourceRow extends StatelessWidget {
  const new({required this.state, required this.draft});

  final ControllerEditorState state;
  final MappingDraft draft;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<ControllerEditorCubit>();
    final keys = state.kind == ControllerKind.keys;
    final source = draft.source;
    final learning = draft.learning == MappingLearn.source;
    final refused = draft.keyRefused;
    final String? message;
    if (refused) {
      message = l10n.instrumentsKeyRefused;
    } else if (learning) {
      message = keys
          ? l10n.instrumentsLearnKeyHint
          : l10n.instrumentsLearnMidiHint;
    } else if (state.conflict) {
      message = l10n.instrumentsMappingConflict;
    } else if (source != null) {
      message = _sourceDetail(l10n, source, _deviceName(state, draft.device));
    } else {
      message = null;
    }
    final warns = refused || (state.conflict && !learning);
    return Row(
      spacing: 12,
      children: [
        _RowLabel(keys ? l10n.instrumentsKeyLabel : l10n.instrumentsPadLabel),
        _KeyCap(
          source == null ? '' : _capLabel(l10n, source),
          key: const Key('instruments_mapping_cap'),
        ),
        Expanded(
          child: message == null
              ? const SizedBox.shrink()
              : Semantics(
                  liveRegion: true,
                  child: BoardText(
                    message,
                    key: const Key('instruments_mapping_message'),
                    size: 24,
                    color: warns
                        ? context.stagePalette.amber
                        : context.stagePalette.muted,
                    maxLines: 2,
                  ),
                ),
        ),
        BoardButton(
          key: const Key('instruments_mapping_learn'),
          label: switch ((keys, learning, source == null)) {
            (true, true, _) => l10n.instrumentsPressAKey,
            (false, true, _) => l10n.instrumentsWaitingForMidi,
            (true, false, true) => l10n.instrumentsChooseKey,
            (false, false, true) => l10n.instrumentsChoosePad,
            (true, false, false) => l10n.instrumentsUseAnotherKey,
            (false, false, false) => l10n.instrumentsUseAnotherPad,
          },
          anchor: AlignmentDirectional.centerEnd,
          autofocus: true,
          onTap: cubit.learnSource,
        ),
      ],
    );
  }
}

/// The notes chosen, lowest first; a tap takes one out. More than fit
/// scroll sideways and fade at the edge.
class _NoteChips extends StatelessWidget {
  const new(this.notes);

  final List<int> notes;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<ControllerEditorCubit>();
    return ScrollEdgeFade(
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          spacing: 12,
          children: [
            for (final note in notes)
              BoardTappable(
                key: Key('instruments_mapping_chip_$note'),
                semanticLabel: l10n.instrumentsRemoveNote(noteName(note)),
                onTap: () => cubit.toggleNote(note),
                builder: (context, pressed) => AnimatedContainer(
                  duration: boardPressEase(pressed),
                  curve: Curves.easeOut,
                  height: 64,
                  padding: const EdgeInsets.symmetric(horizontal: 22),
                  decoration: BoxDecoration(
                    color: pressed
                        ? context.stagePalette.edge
                        : context.stagePalette.tag,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Center(
                    widthFactor: 1,
                    child: BoardText(
                      noteName(note),
                      size: 26,
                      weight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
