import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/control/cubit/midi_sync_cubit.dart';
import 'package:segno/control/view/midi_sync/midi_sync_output_card.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_page.dart';
import 'package:segno/looper/view/loop_settings/loop_tempo_blocks.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// Setup > MIDI > Clock & sync (#1228): the tempo Segno sets, the devices it
/// is sent to, and MIDI Thru. Every choice applies as it is made.
class MidiSyncPage extends StatefulWidget {
  /// Creates a [MidiSyncPage].
  const new({super.key});

  @override
  State<MidiSyncPage> createState() => _MidiSyncPageState();
}

class _MidiSyncPageState extends State<MidiSyncPage> {
  /// Kept for [dispose], where the tree can no longer be read.
  late final MidiSyncCubit _sync;

  @override
  void initState() {
    super.initState();
    _sync = context.read<MidiSyncCubit>();
  }

  @override
  void dispose() {
    // An offset still being turned goes with the page.
    _sync.cancelOffset();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<MidiSyncCubit>().state;
    final din = state.outputDevices.where((device) => device.isDin).firstOrNull;
    return SetupFrame(
      key: const Key('midi_sync_page'),
      title: l10n.midiSyncTitle,
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            flex: 4,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const _TempoBlock(),
                if (din != null) ...[
                  const SizedBox(height: 12),
                  _ThruBlock(state: state),
                ],
              ],
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 5,
            child: _SendBlock(state: state, dinId: din?.id),
          ),
        ],
      ),
    );
  }
}

/// Who sets the tempo, the tempo, and the way to its settings.
class _TempoBlock extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SetupBlock(
      title: l10n.midiSyncInternalTitle,
      help: l10n.midiSyncInternalHelp,
      children: [
        Row(
          children: [
            Expanded(
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: LoopTempoReadout(bpm: liveTempoBpm(context)),
              ),
            ),
            const SizedBox(width: 18),
            SetupButton(
              key: const Key('midi_sync_tempo'),
              label: l10n.midiSyncTempoSettings,
              onTap: () =>
                  unawaited(openLoopSettings(initial: LoopSettingsTab.tempo)),
            ),
          ],
        ),
      ],
    );
  }
}

/// MIDI Thru, on a console with the DIN sockets.
class _ThruBlock extends StatelessWidget {
  const new({required this.state});

  final MidiSyncState state;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final thru = state.settings.thru;
    return SetupBlock(
      title: l10n.midiSyncThru,
      help: thru ? l10n.midiSyncThruOnHelp : l10n.midiSyncThruHelp,
      headRight: SetupSwitch(
        key: const Key('midi_sync_thru'),
        on: thru,
        semanticLabel: l10n.midiSyncThru,
        onChanged: state.loaded
            ? (on) => unawaited(context.read<MidiSyncCubit>().setThru(on: on))
            : null,
      ),
    );
  }
}

/// The outputs the clock can be sent to.
class _SendBlock extends StatelessWidget {
  const new({required this.state, required this.dinId});

  final MidiSyncState state;

  /// The DIN output, which MIDI Thru takes over.
  final String? dinId;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final silentMode = context.select<LooperBloc, bool>(
      (bloc) => switch (bloc.state.transport.looperMode) {
        LooperMode.song || LooperMode.free => true,
        _ => false,
      },
    );
    final outputs = state.outputs;
    return SetupBlock(
      title: l10n.midiSyncSendTitle,
      help: silentMode ? l10n.midiSyncSilentMode : l10n.midiSyncSendHelp,
      helpColor: silentMode ? context.setupPalette.amber : null,
      children: [
        const SizedBox(height: 14),
        Expanded(
          child: outputs.isEmpty
              ? Center(
                  child: Text(
                    l10n.midiSyncNoOutputs,
                    key: const Key('midi_sync_no_outputs'),
                    textAlign: TextAlign.center,
                    style: SetupText.rowValue(context),
                  ),
                )
              // Not a lazy list: a card keeps an open edit when it moves.
              : SingleChildScrollView(
                  primary: false,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 10,
                    children: [
                      for (final output in outputs)
                        MidiSyncOutputCard(
                          key: Key('midi_sync_output_${output.id}'),
                          device: output,
                          thru: state.settings.thru && output.id == dinId,
                        ),
                    ],
                  ),
                ),
        ),
      ],
    );
  }
}
