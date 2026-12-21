import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart'
    show InputMonitor, MonitorMode;
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/instruments/cubit/controller_editor_state.dart';
import 'package:segno/instruments/cubit/instruments_cubit.dart';
import 'package:segno/instruments/view/controller_editor_dialog.dart';
import 'package:segno/instruments/view/instrument_controls_dialog.dart';
import 'package:segno/instruments/view/instrument_panel_widgets.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/live_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/view/audio_routing/audio_routing_widgets.dart'
    show routingPlacementLabel;
import 'package:segno/looper/view/live_value.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/theme/theme.dart';

/// The `Played by` panel: the instrument's MIDI input and, on desktop
/// builds, its computer keys (D9), each with its on/off toggle and a
/// summary, then Pedals & controls. The MIDI and key editors are Part 7b.
class PlayedByPanel extends StatelessWidget {
  /// Creates a [PlayedByPanel].
  const new({required this.instrument, required this.computerKeys, super.key});

  /// The instrument shown.
  final Instrument instrument;

  /// Whether the build plays computer keys (not on the appliance).
  final bool computerKeys;

  /// The pen's size.
  static const Size size = Size(540, 327);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<InstrumentsCubit>();
    final names = context.select<InstrumentsCubit, Map<String, String>>(
      (cubit) => cubit.state.deviceNames,
    );
    final midi = instrument.midi;
    final device = midi.deviceId;
    final channel = midi.channel;
    return PanelBox(
      width: size.width,
      height: size.height,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(24, 22, 24, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              height: 40,
              child: PanelText(l10n.instrumentsPlayedBy, size: 26),
            ),
            const SizedBox(height: 11),
            _SourceRow(
              key: const Key('instruments_played_by_midi'),
              enabled: midi.enabled,
              toggleLabel: l10n.instrumentsUseMidi,
              title: device == null
                  ? l10n.instrumentsMidiInput
                  : names[device] ?? device,
              detail: channel == null
                  ? l10n.instrumentsMidiAllChannels
                  : l10n.instrumentsMidiChannel(channel),
              onToggle: () =>
                  unawaited(cubit.setMidiEnabled(enabled: !midi.enabled)),
              onEdit: () => unawaited(
                showControllerEditor(
                  context,
                  instrumentId: instrument.id,
                  kind: ControllerKind.midi,
                ),
              ),
            ),
            if (computerKeys) ...[
              const SizedBox(height: 10),
              _SourceRow(
                key: const Key('instruments_played_by_keys'),
                enabled: instrument.keys.enabled,
                toggleLabel: l10n.instrumentsUseComputerKeys,
                title: l10n.instrumentsComputerKeys,
                detail: l10n.instrumentsKeyMappings(
                  instrument.keys.mappings.length,
                ),
                onToggle: () => unawaited(
                  cubit.setComputerKeysEnabled(
                    enabled: !instrument.keys.enabled,
                  ),
                ),
                onEdit: () => unawaited(
                  showControllerEditor(
                    context,
                    instrumentId: instrument.id,
                    kind: ControllerKind.keys,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 10),
            PanelButton(
              key: const Key('instruments_pedals'),
              width: 490,
              height: 80,
              padding: 16,
              semanticLabel: l10n.instrumentsPedals,
              onTap: () => unawaited(
                showInstrumentControls(context, instrumentId: instrument.id),
              ),
              child: _TwoLines(
                title: l10n.instrumentsPedals,
                detail: l10n.instrumentsPedalsDetail,
                titleSize: 24,
                detailSize: 18,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One way the instrument is played: the toggle, and its summary.
class _SourceRow extends StatelessWidget {
  const new({
    required this.enabled,
    required this.toggleLabel,
    required this.title,
    required this.detail,
    required this.onToggle,
    required this.onEdit,
    super.key,
  });

  final bool enabled;
  final String toggleLabel;
  final String title;
  final String detail;
  final VoidCallback onToggle;

  /// Opens the source's editor.
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        PanelButton(
          key: const Key('instruments_source_toggle'),
          width: 64,
          tone: enabled ? PanelButtonTone.selected : PanelButtonTone.plain,
          icon: enabled ? LucideIcons.check : null,
          label: '',
          selected: enabled,
          semanticLabel: toggleLabel,
          onTap: onToggle,
        ),
        const SizedBox(width: 10),
        PanelButton(
          key: const Key('instruments_source_edit'),
          width: 416,
          semanticLabel: '$title, $detail',
          onTap: onEdit,
          child: Padding(
            padding: const EdgeInsets.only(left: 15, right: 18),
            child: _TwoLines(
              title: title,
              detail: detail,
              titleSize: 22,
              detailSize: 17,
            ),
          ),
        ),
      ],
    );
  }
}

/// A title over a detail line, with a chevron at the end.
class _TwoLines extends StatelessWidget {
  const new({
    required this.title,
    required this.detail,
    required this.titleSize,
    required this.detailSize,
  });

  final String title;
  final String detail;
  final double titleSize;
  final double detailSize;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Row(
      children: [
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              PanelText(title, size: titleSize),
              const SizedBox(height: 4),
              PanelText(detail, size: detailSize, color: surface.panelValue),
            ],
          ),
        ),
        Icon(LucideIcons.chevronRight, size: 22, color: surface.frameText),
      ],
    );
  }
}

/// The `Live sound` panel: Hear live, Level with its meter, Pan (a
/// departure from the pen, D3: an instrument is a stereo pair and Pan is
/// its balance), and the links to Outputs, Effects and Recording inputs.
class LiveSoundPanel extends StatelessWidget {
  /// Creates a [LiveSoundPanel].
  const new({
    required this.instrument,
    required this.onOutputs,
    required this.onRecordingInputs,
    super.key,
  });

  /// The instrument shown.
  final Instrument instrument;

  /// Opens Output routing.
  final VoidCallback onOutputs;

  /// Opens Recording inputs.
  final VoidCallback onRecordingInputs;

  /// The pen's size.
  static const Size size = Size(540, 462);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final source = instrument.source;
    final monitor = context.select<MonitorCubit, InputMonitor>(
      (cubit) => cubit.state.forInput(source),
    );
    final pan = context.select<LooperBloc, double>(
      (bloc) => bloc.state.inputSetup.panOf(source),
    );
    final monitors = context.read<MonitorCubit>();
    return PanelBox(
      width: size.width,
      height: size.height,
      child: Stack(
        children: [
          Positioned(
            left: 23,
            top: 20,
            child: PanelText(l10n.instrumentsLiveSound, size: 26),
          ),
          Positioned(
            left: 23,
            top: 68,
            height: 74,
            child: Center(child: PanelText(l10n.instrumentsHearLive, size: 23)),
          ),
          Positioned(
            right: 23,
            top: 68,
            child: PanelSegment<MonitorMode>(
              values: MonitorMode.values,
              widths: const [66, 82, 67],
              labelOf: (mode) => switch (mode) {
                MonitorMode.off => l10n.routingHearOff,
                MonitorMode.auto => l10n.routingHearAuto,
                MonitorMode.on => l10n.routingHearOn,
              },
              keyOf: (mode) => Key('instruments_hear_${mode.name}'),
              selected: monitor.mode,
              onSelected: (mode) => unawaited(monitors.setMode(source, mode)),
            ),
          ),
          Positioned(
            left: 23,
            top: 156,
            width: 386,
            child: _ValueRow(
              label: l10n.instrumentsLevel,
              value: '${(monitor.volume * 100).round()}%',
            ),
          ),
          Positioned(
            left: 23,
            top: 196,
            child: LoopSlider(
              key: const Key('instruments_level'),
              tone: LoopSliderTone.panel,
              width: 386,
              value: monitor.volume,
              semanticLabel: l10n.instrumentsLevel,
              semanticValueBuilder: (v) => '${(v * 100).round()}%',
              onChanged: (_) {},
              onChangeEnd: (v) => unawaited(monitors.setVolume(source, v)),
              onDoubleTap: () =>
                  unawaited(monitors.setVolume(source, kNewInstrumentLevel)),
            ),
          ),
          Positioned(
            left: 429,
            top: 177,
            child: _LiveMeter(slot: instrument.slot),
          ),
          Positioned(
            left: 23,
            top: 270,
            width: 386,
            child: _ValueRow(
              label: l10n.instrumentsPan,
              value: routingPlacementLabel(l10n, pan),
            ),
          ),
          Positioned(
            left: 23,
            top: 310,
            child: LoopSlider(
              key: const Key('instruments_pan'),
              tone: LoopSliderTone.panel,
              width: 386,
              value: (pan + 1) / 2,
              semanticLabel: l10n.instrumentsPan,
              semanticValueBuilder: (v) =>
                  routingPlacementLabel(l10n, v * 2 - 1),
              onChanged: (_) {},
              onChangeEnd: (v) => context.read<LooperBloc>().add(
                LooperInputPanChanged(source, pan: v * 2 - 1),
              ),
              onDoubleTap: () => context.read<LooperBloc>().add(
                LooperInputPanChanged(source, pan: 0),
              ),
            ),
          ),
          Positioned(
            left: 23,
            top: 382,
            child: Row(
              children: [
                PanelButton(
                  key: const Key('instruments_outputs'),
                  padding: 14,
                  radius: 8,
                  fontSize: 21,
                  label: l10n.instrumentsOutputs,
                  onTap: onOutputs,
                ),
                const SizedBox(width: 10),
                PanelButton(
                  key: const Key('instruments_effects'),
                  padding: 14,
                  radius: 8,
                  fontSize: 21,
                  label: l10n.instrumentsEffects,
                  onTap: () => unawaited(
                    openFx(destination: FxDestination.liveInput(source)),
                  ),
                ),
                const SizedBox(width: 10),
                PanelButton(
                  key: const Key('instruments_recording_inputs'),
                  padding: 14,
                  radius: 8,
                  fontSize: 21,
                  label: l10n.instrumentsRecordingInputs,
                  onTap: onRecordingInputs,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A control's name with its readout at the end.
class _ValueRow extends StatelessWidget {
  const new({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 26,
    child: Row(
      children: [
        Expanded(child: PanelText(label, size: 21)),
        PanelText(
          value,
          size: 20,
          mono: true,
          color: context.surface.panelValue,
        ),
      ],
    ),
  );
}

/// The instrument's live monitor peak, following the engine while shown.
class _LiveMeter extends StatelessWidget {
  const new({required this.slot});

  final int slot;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return BlocProvider(
      key: ValueKey(slot),
      create: (context) {
        final repository = context.read<InstrumentSettings>().repository;
        double select(List<double> peaks) => slot < peaks.length
            ? (peaks[slot].clamp(0.0, 1.0) * PanelMeter.cells).ceil() /
                  PanelMeter.cells
            : 0;
        return LiveCubit<List<double>, double>(
          values: repository.monitorPeaks,
          latest: () => repository.latestMonitorPeaks,
          select: select,
        );
      },
      child: LiveValue<List<double>, double>(
        builder: (context, level) =>
            PanelMeter(level: level, semanticLabel: l10n.instrumentsLevel),
      ),
    );
  }
}
