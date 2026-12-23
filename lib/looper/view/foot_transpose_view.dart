import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_transpose.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/foot_pedal_rows.dart';
import 'package:segno/looper/view/foot_top_bar.dart';
import 'package:segno/looper/view/performance_pedal.dart';
import 'package:segno/theme/theme.dart';

/// What a refused Transpose change says.
String footTransposeRefusalText(
  AppLocalizations l10n,
  FootTransposeRefusal refusal,
) => switch (refusal) {
  FootTransposeRefusal.empty => l10n.footTransposeRefusedEmpty,
  FootTransposeRefusal.limit => l10n.footTransposeRefusedLimit,
  FootTransposeRefusal.busy => l10n.footTransposeRefusedBusy,
};

/// The accepted ten-pedal Transpose surface (Penpot 11 Performance ·
/// Transpose), driven by the shared Control owner. The track pedals select
/// tracks across both banks, Undo and Clear move them a semitone down and up,
/// and the overview lists the selection with its pitches.
class FootTransposeView extends StatelessWidget {
  /// Creates the performance surface within the real Tracks hierarchy.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final control = context.read<ControlCubit>();
    final (selection, bank) = context
        .select<ControlCubit, (FootTransposeSelection, int)>(
          (cubit) => (cubit.state.footTranspose, cubit.state.activeBank),
        );
    final projection = context.select<LooperBloc, FootTransposeProjection>(
      (bloc) => projectFootTranspose(bloc.state, selection, bank: bank),
    );
    final surface = context.surface;
    return DefaultTextStyle.merge(
      style: TextStyle(
        fontWeight: FontWeight.w400,
        fontFamily: SurfaceTheme.displayFont,
        color: surface.textPrimary,
      ),
      child: Column(
        key: const Key('foot_transpose_view'),
        children: [
          FootTopBar(
            exitKey: const Key('foot_transpose_exit'),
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
                          context.l10n.actionModeTranspose,
                          style: const TextStyle(fontSize: 42),
                        ),
                      ),
                      PositionedDirectional(
                        start: 940,
                        top: 150,
                        width: 820,
                        child: _TransposeOverview(projection: projection),
                      ),
                      Positioned.fill(
                        child: FootPedalRows(
                          pedal: (button) => _FootTransposePedal(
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

/// Whether Transpose is heard, over the selected tracks with their pitches;
/// or how to select one.
class _TransposeOverview extends StatelessWidget {
  const new({required this.projection});

  final FootTransposeProjection projection;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final selected = projection.selected;
    return Column(
      key: const Key('foot_transpose_overview'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppText(
          projection.bypassed
              ? l10n.footTransposeBypassed
              : l10n.footTransposeEnabled,
          style: TextStyle(fontSize: 26, color: surface.textSecondary),
        ),
        const SizedBox(height: 22),
        if (selected.isEmpty)
          AppText(
            l10n.footTransposeSelectPrompt,
            key: const Key('foot_transpose_prompt'),
            style: TextStyle(fontSize: 25, color: surface.textSecondary),
          )
        else
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              for (final track in selected) _TransposeTarget(track: track),
            ],
          ),
      ],
    );
  }
}

/// One selected track: its name, and its pitch with what is heard of it.
class _TransposeTarget extends StatelessWidget {
  const new({required this.track});

  final FootTransposeTrack track;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final name = l10n.displayTrackName(
      context.select<TracksCubit, String>(
        (cubit) => cubit.state.nameOf(track.channel),
      ),
      track.channel,
    );
    return Container(
      key: Key('foot_transpose_target_${track.channel}'),
      width: 196,
      height: 88,
      padding: const EdgeInsetsDirectional.only(start: 16),
      decoration: BoxDecoration(
        border: BorderDirectional(
          start: BorderSide(color: surface.textSecondary, width: 2),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          FittedBox(
            fit: BoxFit.scaleDown,
            child: AppText(
              switch (track.status) {
                TransposeStatus.sounding => name,
                TransposeStatus.bypassed => l10n.footTransposeStored(name),
                TransposeStatus.pending => l10n.footTransposeRendering(name),
                TransposeStatus.refused => l10n.footTransposeUnavailable(name),
              },
              maxLines: 1,
              style: TextStyle(
                fontSize: 22,
                color: track.status == TransposeStatus.refused
                    ? surface.warning
                    : null,
              ),
            ),
          ),
          PedalFigure(
            value: transposeFigure(track.stored),
            unit: l10n.footTransposeUnit,
            size: 38,
            unitSize: 18,
          ),
        ],
      ),
    );
  }
}

class _FootTransposePedal extends StatelessWidget {
  const new({required this.button, required this.projection});

  final PedalButton button;
  final FootTransposeProjection projection;

  @override
  Widget build(BuildContext context) {
    final control = context.read<ControlCubit>();
    final (pending, threshold) = context.select<ControlCubit, (bool, Duration)>(
      (cubit) => (
        cubit.state.pendingHolds.contains(button),
        cubit.state.holdThreshold,
      ),
    );
    final l10n = context.l10n;
    final role = FootTransposeProjection.pedalRoles[button]!;
    final slot = role.slot;
    final track = slot == null ? null : projection.trackAt(slot);
    final available = track?.available ?? false;
    final selected = projection.selection.channels;
    final title = switch (role.press) {
      FootTransposeAction.recordPlay => l10n.actionRecordPlay,
      FootTransposeAction.stop => l10n.actionStop,
      FootTransposeAction.exit => l10n.actionModeExit,
      FootTransposeAction.lower => l10n.footTransposeDown,
      FootTransposeAction.raise => l10n.footTransposeUp,
      FootTransposeAction.nextBank => l10n.footFadeBank(
        projection.bank == 0 ? 'A' : 'B',
      ),
      _ => l10n.displayTrackName(
        context.select<TracksCubit, String>(
          (cubit) => cubit.state.nameOf(track!.channel),
        ),
        track!.channel,
      ),
    };
    String stepHint(int delta) => selected.isEmpty
        ? l10n.footTransposeSelectTracks
        : projection.atLimit(delta)
        ? l10n.footTransposeLimit
        : l10n.footTransposeHoldReset;
    final cursor = context.select<ControlCubit, int>(
      (cubit) => cubit.state.cursor,
    );
    final onContact =
        role.press == FootTransposeAction.recordPlay &&
        context.select<LooperBloc, bool>(
          (bloc) => transposeRecordsOnContact(bloc.state, cursor),
        );
    final hint = switch (role.press) {
      FootTransposeAction.recordPlay when onContact => '',
      FootTransposeAction.recordPlay =>
        projection.bypassed
            ? l10n.footTransposeHoldEnable
            : l10n.footTransposeHoldBypass,
      FootTransposeAction.stop => l10n.actionScopeAllTracks,
      FootTransposeAction.lower => stepHint(-1),
      FootTransposeAction.raise => stepHint(1),
      FootTransposeAction.nextBank => l10n.footTransposeSwitchBank,
      FootTransposeAction.toggleTrack when !available =>
        l10n.footTransposeEmpty,
      _ => '',
    };
    final figure = available
        ? (value: transposeFigure(track!.stored), unit: l10n.footTransposeUnit)
        : null;
    return PerformancePedal(
      keyPrefix: 'foot_transpose_pedal',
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
      figure: figure,
      detail: figure == null ? '' : '${figure.value} ${figure.unit}',
      hint: hint,
      enabled: switch (role.press) {
        FootTransposeAction.lower ||
        FootTransposeAction.raise => selected.isNotEmpty,
        FootTransposeAction.toggleTrack => available,
        _ => true,
      },
      // The selection bar mirrors the physical LED: the selected tracks,
      // Bank B, Transpose while it is heard, and Exit.
      selected: switch (role.press) {
        FootTransposeAction.recordPlay => !projection.bypassed,
        FootTransposeAction.exit => true,
        FootTransposeAction.nextBank => projection.bank == 1,
        FootTransposeAction.toggleTrack => selected.contains(track!.channel),
        _ => false,
      },
      holdPending: pending,
      holdThreshold: threshold,
      onPressed: control.footTransposePressed,
      onReleased: control.footTransposeReleased,
      onCancelled: control.footTransposeCancelled,
      onActivate: () => control.activateFootTransposePedal(button),
      onHold: role.hold == null || onContact
          ? null
          : () => control.activateFootTransposePedal(button, hold: true),
    );
  }
}
