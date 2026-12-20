import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_speed.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/foot_pedal_rows.dart';
import 'package:segno/looper/view/foot_top_bar.dart';
import 'package:segno/looper/view/performance_pedal.dart';
import 'package:segno/theme/theme.dart';

/// The accepted ten-pedal Speed surface (pen 15/01-04), driven by the shared
/// Control owner. Undo plays the loop at its recorded speed and the track
/// pedals at ½×, 2×, 4× and 8×; the overview shows the factor, the pitch it
/// brings and how long the loop lasts.
class FootSpeedView extends StatelessWidget {
  /// Creates the performance surface within the real Tracks hierarchy.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final control = context.read<ControlCubit>();
    final projection = context.select<LooperBloc, FootSpeedProjection>(
      (bloc) => projectFootSpeed(bloc.state),
    );
    final l10n = context.l10n;
    final surface = context.surface;
    return DefaultTextStyle.merge(
      style: TextStyle(
        fontWeight: FontWeight.w400,
        fontFamily: SurfaceTheme.displayFont,
        color: surface.textPrimary,
      ),
      child: Column(
        key: const Key('foot_speed_view'),
        children: [
          FootTopBar(
            exitKey: const Key('foot_speed_exit'),
            onExit: () => control.setMode(InteractionMode.record),
          ),
          Expanded(
            child: Padding(
              padding: const EdgeInsetsDirectional.fromSTEB(60, 24, 60, 24),
              child: FittedBox(
                child: SizedBox(
                  width: 1800,
                  height: 880,
                  child: Stack(
                    children: [
                      PositionedDirectional(
                        start: 40,
                        top: 16,
                        child: AppText(
                          l10n.actionModeSpeed,
                          style: const TextStyle(fontSize: 40),
                        ),
                      ),
                      PositionedDirectional(
                        start: 940,
                        top: 150,
                        width: 650,
                        child: _SpeedOverview(projection: projection),
                      ),
                      Positioned.fill(
                        child: FootPedalRows(
                          pedal: (button) => _FootSpeedPedal(
                            button: button,
                            projection: projection,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The whole-loop reading: the factor, its pitch and loop duration, and the
/// five factors with the one in force marked; or No recorded audio.
class _SpeedOverview extends StatelessWidget {
  const new({required this.projection});

  final FootSpeedProjection projection;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final speed = projection.speed;
    return Column(
      key: const Key('foot_speed_overview'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppText(
          l10n.footSpeedAllRecorded,
          style: TextStyle(fontSize: 26, color: surface.textSecondary),
        ),
        if (!projection.recorded) ...[
          const SizedBox(height: 52),
          AppText(
            l10n.footSpeedNoRecordedAudio,
            key: const Key('foot_speed_empty'),
            style: TextStyle(fontSize: 28, color: surface.textMuted),
          ),
        ] else ...[
          const SizedBox(height: 22),
          Row(
            children: [
              SizedBox(
                width: 190,
                child: AppText(
                  speedFactorLabel(speed),
                  key: const Key('foot_speed_factor'),
                  style: const TextStyle(
                    fontSize: 72,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _SpeedFact(
                    label: l10n.footSpeedPitch,
                    value: _semitones(l10n, speed),
                    valueKey: const Key('foot_speed_pitch'),
                  ),
                  const SizedBox(height: 12),
                  _SpeedFact(
                    label: l10n.footSpeedLoopDuration,
                    value: speedDurationLabel(speed),
                    valueKey: const Key('foot_speed_duration'),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 22),
          Row(
            spacing: 13,
            children: [
              for (final factor in SpeedFactor.values)
                Expanded(
                  child: _SpeedScaleStep(
                    factor: factor,
                    current: factor == speed,
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

/// `Pitch  −12 st`: a label and its value.
class _SpeedFact extends StatelessWidget {
  const new({required this.label, required this.value, required this.valueKey});

  final String label;
  final String value;
  final Key valueKey;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Row(
      spacing: 18,
      children: [
        AppText(
          label,
          style: TextStyle(fontSize: 22, color: surface.textSecondary),
        ),
        AppText(
          value,
          key: valueKey,
          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600),
        ),
      ],
    );
  }
}

/// One step of the factor scale: a bar, lit for the factor in force, over
/// its factor.
class _SpeedScaleStep extends StatelessWidget {
  const new({required this.factor, required this.current});

  final SpeedFactor factor;
  final bool current;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Column(
      key: Key('foot_speed_scale_${factor.name}'),
      children: [
        Container(
          height: 6,
          decoration: BoxDecoration(
            color: current ? surface.textPrimary : surface.controlStrong,
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        const SizedBox(height: 10),
        AppText(
          speedFactorLabel(factor),
          style: TextStyle(
            fontSize: 20,
            color: current ? surface.textPrimary : surface.textSecondary,
          ),
        ),
      ],
    );
  }
}

/// The factor's pitch: `−12 st`, `0 st`, `+36 st`.
String _semitones(AppLocalizations l10n, SpeedFactor factor) {
  final st = speedSemitones(factor);
  return l10n.pitchSemitones(
    st < 0
        ? '−'
        : st > 0
        ? '+'
        : '',
    st.abs(),
  );
}

class _FootSpeedPedal extends StatelessWidget {
  const new({required this.button, required this.projection});

  final PedalButton button;
  final FootSpeedProjection projection;

  @override
  Widget build(BuildContext context) {
    final control = context.read<ControlCubit>();
    final tracks = context.watch<TracksCubit>().state;
    final cursor = context.select<ControlCubit, int>(
      (cubit) => cubit.state.cursor,
    );
    final l10n = context.l10n;
    final role = FootSpeedProjection.pedalRoles[button]!;
    final factor = role.factor;
    final factorName = switch (factor) {
      SpeedFactor.half => l10n.footSpeedHalf,
      SpeedFactor.normal => l10n.footSpeedNormal,
      SpeedFactor.twice => l10n.footSpeedDouble,
      SpeedFactor.fourfold => l10n.footSpeedFourfold,
      SpeedFactor.eightfold => l10n.footSpeedEightfold,
      null => '',
    };
    // Undo reads Normal speed over 1×; a track pedal its factor over its
    // name (pen 15/01).
    final valueTitle = factor != null && factor != SpeedFactor.normal;
    final title = switch (role.press) {
      FootSpeedAction.recordPlay => l10n.actionRecordPlay,
      FootSpeedAction.stop => l10n.actionStop,
      FootSpeedAction.exit => l10n.actionModeExit,
      FootSpeedAction.setFactor =>
        valueTitle ? speedFactorLabel(factor) : factorName,
      FootSpeedAction.none =>
        button == PedalButton.bank
            ? l10n.footSpeedBank
            : l10n.actionOperationClear,
    };
    final detail = switch (role.press) {
      FootSpeedAction.recordPlay => l10n.displayTrackName(
        tracks.nameOf(cursor),
        cursor,
      ),
      FootSpeedAction.stop => l10n.actionScopeAllTracks,
      FootSpeedAction.setFactor =>
        valueTitle ? factorName : speedFactorLabel(factor!),
      FootSpeedAction.exit || FootSpeedAction.none => '',
    };
    final current =
        factor != null && projection.recorded && factor == projection.speed;
    return PerformancePedal(
      keyPrefix: 'foot_speed_pedal',
      button: button,
      label: switch (button) {
        PedalButton.recPlay => '●+▶',
        PedalButton.stop => '■',
        PedalButton.undo => l10n.footMixerUndo,
        PedalButton.clear => l10n.footMixerClear,
        PedalButton.bank => l10n.footMixerBank,
        PedalButton.mode => l10n.footMixerMode,
        _ => '${button.index - PedalButton.track1.index + 1}',
      },
      title: title,
      titleSize: valueTitle ? 36 : PerformancePedal.captionSize,
      detail: detail,
      hint: '',
      // With nothing recorded there is no speed to set (pen 15/04).
      enabled:
          role.press != FootSpeedAction.none &&
          (factor == null || projection.recorded),
      // The selection bar mirrors the physical LED: the factor in force, and
      // Exit, the way back to Tracks.
      selected: role.press == FootSpeedAction.exit || current,
      onPressed: control.footSpeedPressed,
      onReleased: control.footSpeedReleased,
      onCancelled: control.footSpeedCancelled,
      onActivate: () => control.activateFootSpeedPedal(button),
    );
  }
}
