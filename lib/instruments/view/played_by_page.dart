import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/appliance/appliance_host.dart';
import 'package:segno/common/board_page_route.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/control/view/instrument_assignments.dart';
import 'package:segno/instruments/cubit/controller_editor_state.dart';
import 'package:segno/instruments/cubit/instruments_cubit.dart';
import 'package:segno/instruments/view/controller_editor_dialog.dart';
import 'package:segno/instruments/view/instrument_labels.dart';
import 'package:segno/instruments/view/note_range_strip.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// Opens instrument [instrumentId]'s Played by page over the Instruments
/// page (board `InstrControls`).
Future<void> showPlayedBy(BuildContext context, String instrumentId) {
  final cubit = context.read<InstrumentsCubit>();
  return Navigator.of(context).push(
    BoardPageRoute<void>(
      builder: (_) => BlocProvider.value(
        value: cubit,
        child: PlayedByPage(instrumentId: instrumentId),
      ),
    ),
  );
}

/// What plays an instrument (board `InstrControls`): its MIDI input (the
/// device, the notes it takes, the remaps) and, on a desktop build, the
/// computer keys; beside them, every pedal and control set to play it.
class PlayedByPage extends StatelessWidget {
  /// Creates a [PlayedByPage].
  const new({required this.instrumentId, super.key});

  /// The instrument shown.
  final String instrumentId;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final instrument = context.select<InstrumentsCubit, Instrument?>(
      (cubit) => cubit.state.instruments
          .where((i) => i.id == instrumentId)
          .firstOrNull,
    );
    return Material(
      color: context.stagePalette.band,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          BoardHeader(
            title: instrument == null
                ? l10n.instrumentsPlayedBy
                : l10n.instrumentsPlayedByTitle(instrument.name),
            leadingLabel: l10n.instrumentsBack,
            onLeading: () => Navigator.of(context).maybePop(),
          ),
          // Many assigned controls run past the screen: the blocks scroll
          // under the header.
          if (instrument != null)
            Expanded(
              child: SingleChildScrollView(
                key: const Key('instruments_played_by_scroll'),
                padding: const EdgeInsets.fromLTRB(24, 14, 24, 18),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  spacing: 12,
                  children: [
                    Expanded(child: _MidiInputBlock(instrument: instrument)),
                    Expanded(child: _ControlsBlock(instrument: instrument)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// The MIDI input block: the device with its channel, the range of notes
/// it plays, and the remaps; a desktop build adds the computer keys.
class _MidiInputBlock extends StatelessWidget {
  const new({required this.instrument});

  final Instrument instrument;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<InstrumentsCubit>();
    final names = context.select<InstrumentsCubit, Map<String, String>>(
      (cubit) => cubit.state.deviceNames,
    );
    final midi = instrument.midi;
    final device = midi.deviceId;
    final keys = !context.read<ApplianceHost>().isConsole;
    void edit(ControllerKind kind) => unawaited(
      showControllerEditor(context, instrumentId: instrument.id, kind: kind),
    );
    return BoardBlock(
      title: l10n.instrumentsMidiInput,
      help: l10n.instrumentsMidiInputHelp(instrument.name),
      gap: 16,
      headRight: BoardToggle(
        key: const Key('instruments_source_toggle'),
        on: midi.enabled,
        semanticLabel: l10n.instrumentsUseMidi,
        onTap: () => unawaited(cubit.setMidiEnabled(enabled: !midi.enabled)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          BoardRow(
            key: const Key('instruments_midi_device'),
            name: device == null
                ? l10n.instrumentsNoDevice
                : names[device] ?? device,
            sub: device == null
                ? l10n.instrumentsChooseDevice
                : names.containsKey(device)
                ? l10n.instrumentsDeviceConnected
                : l10n.instrumentsDeviceNotConnected,
            trailing: BoardTag(
              midi.channel == null
                  ? l10n.instrumentsMidiAllChannels
                  : l10n.instrumentsMidiChannel(midi.channel!),
            ),
            height: 84,
            onTap: () => edit(ControllerKind.midi),
          ),
          _NoteRange(
            low: midi.low,
            high: midi.high,
            onTap: () => edit(ControllerKind.midi),
          ),
          _LayerRow(layer: midi.layer),
          BoardLinkRow(
            key: const Key('instruments_remapping'),
            label: l10n.instrumentsNoteAndPadRemapping,
            value: midi.remaps.isEmpty
                ? l10n.instrumentsRemapsNone
                : l10n.instrumentsKeyMappings(midi.remaps.length),
            last: !keys,
            onTap: () => edit(ControllerKind.midi),
          ),
          if (keys)
            Row(
              spacing: 16,
              children: [
                Expanded(
                  child: BoardLinkRow(
                    key: const Key('instruments_keys_mappings'),
                    label: l10n.instrumentsComputerKeys,
                    value: l10n.instrumentsKeyMappings(
                      instrument.keys.mappings.length,
                    ),
                    last: true,
                    onTap: () => edit(ControllerKind.keys),
                  ),
                ),
                BoardToggle(
                  key: const Key('instruments_keys_toggle'),
                  on: instrument.keys.enabled,
                  semanticLabel: l10n.instrumentsUseComputerKeys,
                  onTap: () => unawaited(
                    cubit.setComputerKeysEnabled(
                      enabled: !instrument.keys.enabled,
                    ),
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}

/// Whether the instrument is a layer: always played, or only while it is the
/// one the keyboard plays.
class _LayerRow extends StatelessWidget {
  const new({required this.layer});

  final bool layer;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final rule = BorderSide(color: context.stagePalette.bandRule, width: 2);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 16),
      decoration: BoxDecoration(
        border: Border(top: rule, bottom: rule),
      ),
      child: Row(
        spacing: 24,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 6,
              children: [
                BoardText(
                  l10n.instrumentsLayer,
                  size: 25,
                  weight: FontWeight.w700,
                ),
                BoardText(
                  layer ? l10n.instrumentsLayerOn : l10n.instrumentsLayerOff,
                  key: const Key('instruments_layer_help'),
                  size: 20,
                  color: context.stagePalette.muted,
                ),
              ],
            ),
          ),
          BoardToggle(
            key: const Key('instruments_layer_toggle'),
            on: layer,
            semanticLabel: l10n.instrumentsLayer,
            onTap: () => unawaited(
              context.read<InstrumentsCubit>().setLayer(layer: !layer),
            ),
          ),
        ],
      ),
    );
  }
}

/// The notes the device plays: the lowest and highest named over a
/// [NoteRangeStrip].
class _NoteRange extends StatelessWidget {
  const new({required this.low, required this.high, required this.onTap});

  final int low;
  final int high;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    TextSpan named(String label, int note) => TextSpan(
      children: [
        TextSpan(text: '$label '),
        TextSpan(
          text: noteName(note),
          style: TextStyle(
            color: context.stagePalette.ink,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
    final style = TextStyle(color: context.stagePalette.muted, fontSize: 20);
    return BoardTappable(
      key: const Key('instruments_note_range'),
      semanticLabel:
          '${l10n.instrumentsLowestNote} ${noteName(low)}, '
          '${l10n.instrumentsHighestNote} ${noteName(high)}',
      radius: 4,
      onTap: onTap,
      builder: (context, pressed) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 10,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              AppText.rich(
                named(l10n.instrumentsLowestNote, low),
                style: style,
              ),
              AppText.rich(
                named(l10n.instrumentsHighestNote, high),
                style: style,
              ),
            ],
          ),
          NoteRangeStrip(low: low, high: high),
        ],
      ),
    );
  }
}

/// The Pedals and controls block: each control set to play the instrument,
/// what kind it is and what it does, then the notes buttons play, and
/// Learn a control.
class _ControlsBlock extends StatelessWidget {
  const new({required this.instrument});

  final Instrument instrument;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final control = context.read<ControlCubit?>() == null
        ? null
        : context.watch<ControlCubit>().state;
    final assignments = control == null
        ? const <InstrumentAssignment>[]
        : instrumentAssignments(l10n, control, instrument.id);
    final notes = control?.rig.instrumentNotes[instrument.id];
    return BoardBlock(
      title: l10n.instrumentsPedalsAndControls,
      help: l10n.instrumentsPedalsAndControlsHelp,
      gap: 6,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (assignments.isEmpty)
            SizedBox(
              height: 76,
              child: Align(
                alignment: Alignment.centerLeft,
                child: BoardText(
                  l10n.instrumentsNoAssignments,
                  key: const Key('instruments_no_assignments'),
                  size: 22,
                  color: context.stagePalette.muted,
                ),
              ),
            ),
          for (final assignment in assignments)
            _AssignmentRow(
              assignment: assignment,
              onTap: () => unawaited(switch (assignment.source) {
                AssignmentSource.midi => openMidiControls(),
                AssignmentSource.external => openExternalPedals(
                  jack: assignment.jack,
                ),
                AssignmentSource.builtIn => openCustomSetup(),
              }),
            ),
          BoardLinkRow(
            key: const Key('instruments_button_notes'),
            label: l10n.instrumentsButtonNotes,
            value: (notes ?? const []).map(noteName).join(' '),
            last: true,
            // Null once the instrument is gone, such as by a session load.
            onTap: notes == null
                ? null
                : () => unawaited(
                    showControllerEditor(
                      context,
                      instrumentId: instrument.id,
                      kind: ControllerKind.buttons,
                    ),
                  ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              BoardButton(
                key: const Key('instruments_learn_control'),
                label: l10n.instrumentsLearnControl,
                onTap: () => unawaited(openMidiControls()),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// One assigned control: where it is, its kind as a tag, what it does.
class _AssignmentRow extends StatelessWidget {
  const new({required this.assignment, required this.onTap});

  final InstrumentAssignment assignment;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return BoardTappable(
      semanticLabel: '${assignment.control}, ${assignment.does}',
      radius: 4,
      onTap: onTap,
      builder: (context, pressed) => AnimatedContainer(
        duration: boardPressEase(pressed),
        curve: Curves.easeOut,
        constraints: const BoxConstraints(minHeight: 76),
        decoration: BoxDecoration(
          color: pressed ? context.stagePalette.buttonPressed : null,
          border: Border(
            bottom: BorderSide(color: context.stagePalette.bandRule, width: 2),
          ),
        ),
        child: Row(
          spacing: 16,
          children: [
            SizedBox(
              width: 230,
              child: BoardText(
                assignment.control,
                size: 23,
                weight: FontWeight.w700,
                maxLines: 2,
              ),
            ),
            SizedBox(
              width: 160,
              child: Align(
                alignment: Alignment.centerLeft,
                child: BoardTag(switch (assignment.source) {
                  AssignmentSource.builtIn => l10n.instrumentsSourceBuiltIn,
                  AssignmentSource.external => l10n.instrumentsSourceExternal,
                  AssignmentSource.midi => l10n.instrumentsSourceMidi,
                }),
              ),
            ),
            Expanded(
              child: BoardText(
                assignment.does,
                size: 23,
                color: context.stagePalette.buttonInk,
                maxLines: 2,
              ),
            ),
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
