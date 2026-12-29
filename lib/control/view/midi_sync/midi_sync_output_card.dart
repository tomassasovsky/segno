import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/control/cubit/midi_sync_cubit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

/// One MIDI output on the Clock & sync page: whether it is sent the clock and
/// Start and Stop, and how much earlier or later.
class MidiSyncOutputCard extends StatelessWidget {
  /// Creates a [MidiSyncOutputCard].
  const new({
    required this.device,
    required this.thru,
    required this.source,
    super.key,
  });

  /// The output.
  final MidiSyncDevice device;

  /// Whether MIDI Thru has it: its own settings are kept, and wait.
  final bool thru;

  /// The device that sets the tempo, or null for Segno. Its clock is passed on
  /// as it arrives, without the offset, and never back to itself.
  final MidiSyncSource? source;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<MidiSyncCubit>();
    final (:output, :loaded, :blocked) = context
        .select<
          MidiSyncCubit,
          ({MidiSyncOutput? output, bool loaded, bool blocked})
        >(
          (cubit) => (
            output: cubit.state.outputOf(device.id),
            loaded: cubit.state.loaded,
            blocked: cubit.state.outputBlocked(device.id),
          ),
        );
    if (output == null) return const SizedBox.shrink();
    final isSource = source?.id == device.id;
    final open = loaded && !thru && !isSource;
    final warns = blocked && !(isSource && !thru);
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 14, 18, 14),
      decoration: BoxDecoration(
        color: context.setupPalette.option,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.setupPalette.line, width: 2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      device.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SetupText.rowLabel(context),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      warns
                          ? l10n.midiSyncOutputBlocked
                          : thru
                          ? l10n.midiSyncThruRoute
                          : isSource
                          ? l10n.midiSyncOutputSource
                          : device.connected
                          ? l10n.midiDeviceConnected
                          : l10n.midiDeviceDisconnected,
                      style: SetupText.rowSub(context).copyWith(
                        color: warns ? context.setupPalette.amber : null,
                      ),
                    ),
                  ],
                ),
              ),
              _LabelledSwitch(
                key: Key('midi_sync_clock_${device.id}'),
                label: l10n.midiSyncClock,
                on: output.clock,
                onChanged: open
                    ? (on) => unawaited(cubit.setOutputClock(device.id, on: on))
                    : null,
              ),
              const SizedBox(width: 28),
              _LabelledSwitch(
                key: Key('midi_sync_play_${device.id}'),
                label: l10n.midiSyncPlayStop,
                on: output.playStop,
                onChanged: open && output.clock
                    ? (on) =>
                          unawaited(cubit.setOutputPlayStop(device.id, on: on))
                    : null,
              ),
            ],
          ),
          const SizedBox(height: 12),
          _OffsetRow(
            device: device,
            enabled: open && output.clock && source == null,
          ),
        ],
      ),
    );
  }
}

/// A switch with its name before it, dimmed while it cannot be used.
class _LabelledSwitch extends StatelessWidget {
  const new({
    required this.label,
    required this.on,
    required this.onChanged,
    super.key,
  });

  final String label;
  final bool on;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => Opacity(
    opacity: onChanged == null ? 0.4 : 1,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        ExcludeSemantics(
          child: Text(
            label,
            style: SetupText.rowValue(context)
                .copyWith(color: context.setupPalette.ink),
          ),
        ),
        const SizedBox(width: 14),
        SetupSwitch(on: on, semanticLabel: label, onChanged: onChanged),
      ],
    ),
  );
}

/// The output's offset: the slider, its value, and the way back to 0. A turn
/// of the encoder is a draft until it is pressed; Back drops it.
class _OffsetRow extends StatelessWidget {
  const new({required this.device, required this.enabled});

  final MidiSyncDevice device;
  final bool enabled;

  static const int _limit = MidiSyncOutput.maxOffsetMs;

  static const double _buttonHeight = 64;

  static int _msAt(double value) => (value * 2 * _limit).round() - _limit;

  static double _valueOf(int ms) => (ms + _limit) / (2 * _limit);

  static int _shown(MidiSyncState state, String id) =>
      switch (state.offsetDraft) {
        (id: final drafted, :final offsetMs) when drafted == id => offsetMs,
        _ => state.outputOf(id)?.offsetMs ?? 0,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<MidiSyncCubit>();
    final id = device.id;
    final ms = context.select<MidiSyncCubit, int>(
      (cubit) => _shown(cubit.state, id),
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // The track is centred on the button beside it.
              const SizedBox(height: (_buttonHeight - LoopSlider.height) / 2),
              _TouchEndsEdit(
                child: LayoutBuilder(
                  builder: (context, box) => LoopSlider(
                    key: Key('midi_sync_offset_$id'),
                    tone: LoopSliderTone.board,
                    width: box.maxWidth,
                    value: _valueOf(ms),
                    fillFrom: 0.5,
                    keyboardStep: 1 / (2 * _limit),
                    enabled: enabled,
                    semanticLabel: l10n.midiSyncOffset,
                    semanticValueBuilder: (value) =>
                        l10n.midiSyncOffsetValue(_signed(_msAt(value))),
                    onChanged: (value) => cubit.turnOffset(
                      id,
                      _msAt(value) - _shown(cubit.state, id),
                    ),
                    onChangeEnd: (_) => unawaited(cubit.commitOffset()),
                    onEditCancel: (_) => cubit.cancelOffset(),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(l10n.midiSyncEarlier, style: SetupText.rowSub(context)),
                  Text(l10n.midiSyncLater, style: SetupText.rowSub(context)),
                ],
              ),
            ],
          ),
        ),
        SizedBox(
          width: 118,
          height: _buttonHeight,
          child: Opacity(
            opacity: enabled ? 1 : 0.4,
            child: Align(
              alignment: Alignment.centerRight,
              child: ExcludeSemantics(
                child: Text(
                  l10n.midiSyncOffsetValue(_signed(ms)),
                  key: Key('midi_sync_offset_value_$id'),
                  maxLines: 1,
                  style: SetupText.rowLabel(context).copyWith(
                    fontSize: 24,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 18),
        SetupButton(
          key: Key('midi_sync_offset_reset_$id'),
          label: l10n.midiSyncOffsetReset,
          onTap: enabled && ms != 0
              ? () => unawaited(cubit.resetOffset(id))
              : null,
        ),
      ],
    );
  }
}

/// Ends an encoder edit in [child] when the screen is touched elsewhere. Left
/// open, its next press would save the turned value over what was touched.
class _TouchEndsEdit extends StatelessWidget {
  const new({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    includeSemantics: false,
    child: Builder(
      builder: (context) => TapRegion(
        onTapOutside: (_) {
          if (Focus.of(context, createDependency: false).hasFocus) {
            FocusManager.instance.primaryFocus?.unfocus();
          }
        },
        child: child,
      ),
    ),
  );
}

/// [ms] with its sign, a real minus before a negative one.
String _signed(int ms) => switch (ms) {
  < 0 => '\u2212${-ms}',
  0 => '0',
  _ => '+$ms',
};
