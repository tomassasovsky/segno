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

/// Setup > MIDI > Clock & sync (#1228): what sets the tempo, the devices the
/// clock is sent to, and MIDI Thru. Every choice applies as it is made.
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
            // With many devices it scrolls.
            child: SingleChildScrollView(
              primary: false,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 12,
                children: [
                  _TempoBlock(state: state),
                  _SourceBlock(state: state),
                  if (state.isExternal) ...[
                    _FollowBlock(state: state),
                    _LossBlock(state: state),
                  ],
                  if (din != null) _ThruBlock(state: state),
                ],
              ),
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

/// Who sets the tempo and how that goes, and the tempo the loops have. While
/// Segno sets it, the way to its settings.
class _TempoBlock extends StatelessWidget {
  const new({required this.state});

  final MidiSyncState state;

  /// What the other device's clock is doing, and whether it is a problem.
  (String, bool) _help(AppLocalizations l10n) {
    final clock = state.clock;
    if (clock.outOfRange) return (l10n.midiSyncRangeHelp, true);
    return switch (clock.state) {
      ClockState.synced when clock.tempoHeld => (
        l10n.midiSyncHeldHelp(tempoFigure(clock.bpm)),
        true,
      ),
      ClockState.synced => (l10n.midiSyncSyncedHelp, false),
      ClockState.lost => (
        state.settings.stopLoopsOnLoss
            ? l10n.midiSyncLostStopHelp
            : l10n.midiSyncLostPlayHelp,
        true,
      ),
      // Also until the engine has taken the choice.
      ClockState.waiting || ClockState.internal => (
        state.sourceConnected
            ? l10n.midiSyncWaitingHelp
            : l10n.midiSyncAwayHelp,
        true,
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final source = state.settings.source;
    final (help, warns) = source == null
        ? (l10n.midiSyncInternalHelp, false)
        : _help(l10n);
    return SetupBlock(
      key: const Key('midi_sync_status'),
      title: source == null
          ? l10n.midiSyncInternalTitle
          : l10n.midiSyncExternalTitle(source.name),
      help: help,
      helpColor: warns ? context.setupPalette.amber : null,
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
            if (source == null) ...[
              const SizedBox(width: 18),
              SetupButton(
                key: const Key('midi_sync_tempo'),
                label: l10n.midiSyncTempoSettings,
                onTap: () =>
                    unawaited(openLoopSettings(initial: LoopSettingsTab.tempo)),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

/// What the tempo comes from: Segno, or one of the MIDI devices. It cannot
/// change while a track records or is about to.
class _SourceBlock extends StatelessWidget {
  const new({required this.state});

  final MidiSyncState state;

  static const int _perRow = 2;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<MidiSyncCubit>();
    final locked = context.select<LooperBloc, bool>(
      (bloc) =>
          bloc.state.transport.countingIn ||
          bloc.state.tracks.any((track) => track.isCapturing || track.pending),
    );
    final open = state.loaded && !locked;
    final options = [
      (
        id: null,
        name: l10n.midiSyncSourceSegno,
        sub: l10n.midiSyncSourceSegnoSub,
      ),
      for (final source in state.sources)
        (
          id: source.id,
          name: source.name,
          sub: source.connected
              ? l10n.midiDeviceConnected
              : l10n.midiDeviceDisconnected,
        ),
    ];
    return SetupBlock(
      title: l10n.midiSyncSource,
      help: locked ? l10n.midiSyncSourceLockedHelp : l10n.midiSyncSourceHelp,
      helpColor: locked ? context.setupPalette.amber : null,
      children: [
        Column(
          spacing: 10,
          children: [
            for (var i = 0; i < options.length; i += _perRow)
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 10,
                  children: [
                    for (final option in options.skip(i).take(_perRow))
                      Expanded(
                        child: SetupOption(
                          key: Key('midi_sync_source_${option.id ?? 'segno'}'),
                          label: option.name,
                          sub: option.sub,
                          selected: option.id == state.settings.source?.id,
                          onTap: open
                              ? () => unawaited(cubit.selectSource(option.id))
                              : null,
                        ),
                      ),
                    if (i + 1 == options.length) const Spacer(),
                  ],
                ),
              ),
          ],
        ),
      ],
    );
  }
}

/// Whether the other device's Play and Stop also work the loops.
class _FollowBlock extends StatelessWidget {
  const new({required this.state});

  final MidiSyncState state;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SetupBlock(
      title: l10n.midiSyncFollow,
      help: l10n.midiSyncFollowHelp,
      headRight: SetupSwitch(
        key: const Key('midi_sync_follow'),
        on: state.settings.followTransport,
        semanticLabel: l10n.midiSyncFollow,
        onChanged: (on) =>
            unawaited(context.read<MidiSyncCubit>().setFollowTransport(on: on)),
      ),
    );
  }
}

/// What the loops do when the other device's clock is lost.
class _LossBlock extends StatelessWidget {
  const new({required this.state});

  final MidiSyncState state;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SetupBlock(
      title: l10n.midiSyncLoss,
      help: l10n.midiSyncLossHelp,
      children: [
        SetupChoice<bool>(
          values: const [false, true],
          selected: state.settings.stopLoopsOnLoss,
          label: (stop) => stop ? l10n.midiSyncLossStop : l10n.midiSyncLossKeep,
          keyOf: (stop) =>
              Key(stop ? 'midi_sync_loss_stop' : 'midi_sync_loss_keep'),
          onChanged: (stop) => unawaited(
            context.read<MidiSyncCubit>().setStopLoopsOnLoss(on: stop),
          ),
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
    final source = state.settings.source;
    // Another device's clock is passed on in every mode.
    final silentMode =
        source == null &&
        context.select<LooperBloc, bool>(
          (bloc) => switch (bloc.state.transport.looperMode) {
            LooperMode.song || LooperMode.free => true,
            _ => false,
          },
        );
    final outputs = state.outputs;
    return SetupBlock(
      title: l10n.midiSyncSendTitle,
      help: source != null
          ? l10n.midiSyncRelayHelp(source.name)
          : silentMode
          ? l10n.midiSyncSilentMode
          : l10n.midiSyncSendHelp,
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
                          source: source,
                        ),
                    ],
                  ),
                ),
        ),
      ],
    );
  }
}
