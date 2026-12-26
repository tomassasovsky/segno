import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/appliance/appliance_host.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
import 'package:segno/audio_setup/cubit/outputs_cubit.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/control/view/instrument_assignments.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/instruments/cubit/instruments_cubit.dart';
import 'package:segno/instruments/view/played_by_page.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fx_catalogue_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/theme/theme.dart';

/// The Played by block (board `Instruments`): the MIDI device that plays the
/// instrument, the computer keys on a desktop build, and its pedals and
/// controls. Each row opens the instrument's Played by page.
class PlayedByBlock extends StatelessWidget {
  /// Creates a [PlayedByBlock].
  const new({required this.instrument, super.key});

  /// The instrument shown.
  final Instrument instrument;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final names = context.select<InstrumentsCubit, Map<String, String>>(
      (cubit) => cubit.state.deviceNames,
    );
    final keys = !context.read<ApplianceHost>().isConsole;
    final midi = instrument.midi;
    final device = midi.deviceId;
    void open() => unawaited(showPlayedBy(context, instrument.id));
    return BoardBlock(
      title: l10n.instrumentsPlayedBy,
      gap: 0,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          BoardLinkRow(
            key: const Key('instruments_played_by_midi'),
            label: device == null
                ? l10n.instrumentsMidiInput
                : names[device] ?? device,
            value: !midi.enabled
                ? l10n.instrumentsSourceOff
                : midi.channel == null
                ? l10n.instrumentsMidiAllChannels
                : l10n.instrumentsMidiChannel(midi.channel!),
            onTap: open,
          ),
          if (keys)
            BoardLinkRow(
              key: const Key('instruments_played_by_keys'),
              label: l10n.instrumentsComputerKeys,
              value: instrument.keys.enabled
                  ? l10n.instrumentsKeyMappings(instrument.keys.mappings.length)
                  : l10n.instrumentsSourceOff,
              onTap: open,
            ),
          _PedalsRow(instrumentId: instrument.id, onTap: open),
        ],
      ),
    );
  }
}

/// Pedals and controls, with how many are set to play the instrument.
class _PedalsRow extends StatelessWidget {
  const new({required this.instrumentId, required this.onTap});

  final String instrumentId;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    // A page built without the controls (a test's) shows none set.
    final count = context.read<ControlCubit?>() == null
        ? 0
        : context.select<ControlCubit, int>(
            (cubit) =>
                instrumentAssignments(l10n, cubit.state, instrumentId).length,
          );
    return BoardLinkRow(
      key: const Key('instruments_pedals'),
      label: l10n.instrumentsPedalsAndControls,
      value: count == 0
          ? l10n.instrumentsNoneSet
          : l10n.instrumentsControlsSet(count),
      last: true,
      onTap: onTap,
    );
  }
}

/// The tracks that record `source`, and whether each may change now.
typedef _Tracks = ({List<bool> records, List<bool> locked});

_Tracks _tracksOf(LooperState state, int source) {
  final records = <bool>[];
  final locked = <bool>[];
  for (final (channel, track) in state.tracks.indexed) {
    final on = track.lanes.any((lane) => lane.inputChannel == source);
    final free =
        track.lanes.where((lane) => lane.inputChannel < 0).length +
        kMaxLanes -
        track.lanes.length;
    records.add(on);
    // The accepted rule: a track's sources are locked while it is armed or
    // capturing; and a track with every lane taken records nothing more.
    locked.add(
      state.recordingInputLocks.contains(channel) ||
          track.pending ||
          track.isCapturing ||
          (!on && free == 0),
    );
  }
  return (records: records, locked: locked);
}

/// Records into track (board `Instruments`): one chip per track, filled
/// while that track records the instrument. A tap adds the instrument to
/// the track's recording inputs, or takes it away.
class RecordsIntoBlock extends StatelessWidget {
  /// Creates a [RecordsIntoBlock].
  const new({required this.instrument, super.key});

  /// The instrument shown.
  final Instrument instrument;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final source = instrument.source;
    final tracks = context.select<LooperBloc, _Tracks>(
      (bloc) => _tracksOf(bloc.state, source),
    );
    final any = tracks.records.contains(true);
    return BoardBlock(
      title: l10n.instrumentsRecordsInto,
      help: any
          ? l10n.instrumentsRecordsIntoSet
          : l10n.instrumentsRecordsIntoNone,
      child: Wrap(
        spacing: 10,
        runSpacing: 10,
        children: [
          for (final (channel, on) in tracks.records.indexed)
            _TrackChip(
              key: Key('instruments_records_$channel'),
              number: channel + 1,
              on: on,
              onTap: tracks.locked[channel]
                  ? null
                  : () => context.read<LooperBloc>().add(
                      LooperRecordingInputChanged(
                        channel,
                        source,
                        selected: !on,
                      ),
                    ),
            ),
        ],
      ),
    );
  }
}

/// A track's chip: its number, filled white while it records.
class _TrackChip extends StatelessWidget {
  const new({
    required this.number,
    required this.on,
    required this.onTap,
    super.key,
  });

  final int number;
  final bool on;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => BoardTappable(
    semanticLabel: context.l10n.instrumentsRecordsIntoTrack(number),
    selected: on,
    onTap: onTap,
    builder: (context, pressed) => AnimatedContainer(
      duration: pressed || MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 160),
      curve: Curves.easeOut,
      width: 64,
      height: 64,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: on
            ? context.stagePalette.ink
            : pressed
            ? context.stagePalette.buttonPressed
            : null,
        borderRadius: BorderRadius.circular(12),
        border: on
            ? null
            : Border.all(color: context.stagePalette.edge, width: 2),
      ),
      child: BoardText(
        '$number',
        size: 26,
        weight: FontWeight.w800,
        color: on ? context.stagePalette.band : context.stagePalette.muted,
      ),
    ),
  );
}

/// The Live sound block (board `Instruments`): Hear live, Level, and the
/// rows to the instrument's Effects and to where it Sends to.
class LiveSoundBlock extends StatelessWidget {
  /// Creates a [LiveSoundBlock].
  const new({required this.instrument, super.key});

  /// The instrument shown.
  final Instrument instrument;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final source = instrument.source;
    final monitor = context.select<MonitorCubit, InputMonitor>(
      (cubit) => cubit.state.forInput(source),
    );
    final monitors = context.read<MonitorCubit>();
    // Both rows need the factory effects; pressing one reads them again.
    final effectsFailed = context.select<FxCatalogueCubit, bool>(
      (cubit) => cubit.state.status == FxCatalogueStatus.failed,
    );
    return BoardBlock(
      title: l10n.instrumentsLiveSound,
      gap: 12,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 6,
            children: [
              BoardText(
                l10n.instrumentsHearLive,
                size: 21,
                weight: FontWeight.w700,
              ),
              BoardChoice<MonitorMode>(
                values: MonitorMode.values,
                selected: monitor.mode,
                keyOf: (mode) => Key('instruments_hear_${mode.name}'),
                labelOf: (mode) => switch (mode) {
                  MonitorMode.off => l10n.instrumentsHearNever,
                  MonitorMode.auto => l10n.instrumentsHearRecording,
                  MonitorMode.on => l10n.instrumentsHearAlways,
                },
                onSelected: (mode) => unawaited(monitors.setMode(source, mode)),
              ),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              BoardText(
                l10n.instrumentsLevel,
                size: 22,
                weight: FontWeight.w700,
              ),
              BoardSlider(
                sliderKey: const Key('instruments_level'),
                value: monitor.volume,
                valueText: '${(monitor.volume * 100).round()}%',
                semanticLabel: l10n.instrumentsLevel,
                semanticValueBuilder: (v) => '${(v * 100).round()}%',
                onChanged: (_) {},
                onChangeEnd: (v) => unawaited(monitors.setVolume(source, v)),
                onDoubleTap: () =>
                    unawaited(monitors.setVolume(source, kNewInstrumentLevel)),
              ),
            ],
          ),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              BoardLinkRow(
                key: const Key('instruments_effects'),
                label: l10n.instrumentsEffects,
                value: monitor.effects.isEmpty
                    ? l10n.instrumentsEffectsNone
                    : [
                        for (final effect in monitor.effects)
                          fxBlockName(l10n, effect),
                      ].join(', '),
                onTap: () => unawaited(
                  openFx(destination: FxDestination.liveInput(source)),
                ),
              ),
              BoardLinkRow(
                key: const Key('instruments_outputs'),
                label: l10n.instrumentsSendsTo,
                value: _sendsTo(context, monitor.outputMask),
                last: true,
                onTap: () =>
                    unawaited(openSound(item: FxDestination.liveInput(source))),
              ),
            ],
          ),
          if (effectsFailed)
            Semantics(
              liveRegion: true,
              child: BoardText(
                l10n.fxCatalogueFailedRow,
                key: const Key('instruments_effects_failed'),
                size: 18,
                color: context.stagePalette.muted,
                maxLines: 2,
              ),
            ),
        ],
      ),
    );
  }

  /// The destinations [mask] reaches on the open device, by name, or
  /// Nowhere.
  String _sendsTo(BuildContext context, int mask) {
    final l10n = context.l10n;
    final state = context.select<LooperBloc, (int, int, String?)>(
      (bloc) => (
        bloc.state.status.isConnected && bloc.state.status.devicePresent
            ? bloc.state.outputBusCount
            : 0,
        bloc.state.status.outputChannels,
        bloc.state.status.deviceName,
      ),
    );
    final (buses, channels, device) = state;
    final aliases = context.read<OutputsCubit?>() == null
        ? const <int, String>{}
        : context.select<OutputsCubit, Map<int, String>>(
            (cubit) =>
                cubit.state.device == device ? cubit.state.names : const {},
          );
    final reached = [
      for (var bus = 0; bus < buses; bus++)
        if (mask & outputBusMask(bus, channels: channels) != 0)
          l10n.outputName(aliases, bus, channels: channels),
    ];
    return reached.isEmpty ? l10n.instrumentsSendsNowhere : reached.join(' + ');
  }
}
