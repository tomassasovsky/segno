import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/control_rig.dart';
import 'package:segno/control/binding/expression_catalogue.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_fx.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/fx_names.dart';
import 'package:segno/looper/view/foot_pedal_rows.dart';
import 'package:segno/looper/view/foot_top_bar.dart';
import 'package:segno/looper/view/performance_pedal.dart';
import 'package:segno/theme/theme.dart';

/// The accepted ten-pedal FX face (pen 10/03 `noDGu`, #1229): every
/// assignable pedal names the first thing its Controls list drives, with
/// "+N more" when there are others (O6, SEG-197), a Toggle or Hold line, and
/// lights exactly as its LED does. A pedal whose list is empty does nothing
/// here and is drawn dimmed.
class FootFxView extends StatelessWidget {
  /// Creates the performance surface within the real Tracks hierarchy.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final control = context.read<ControlCubit>();
    final controlState = context.watch<ControlCubit>().state;
    // An Equatable projection, so meter and playhead ticks do not redraw the
    // ten pedals (the stage's #638 budget).
    // The bloc's state is selected for its chains, which the rig reads.
    final pedals = context.select<LooperBloc, FootFxProjection>(
      (bloc) =>
          projectFootFx(controlState, chainAt: controlState.rig.chainEntriesAt),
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
        key: const Key('foot_fx_view'),
        children: [
          FootTopBar(
            exitKey: const Key('foot_fx_exit'),
            onExit: () => control.activateFootFxPedal(PedalButton.mode),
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
                          l10n.actionModeFx,
                          style: const TextStyle(fontSize: 40),
                        ),
                      ),
                      Positioned.fill(
                        child: FootPedalRows(
                          pedal: (button) =>
                              _FootFxPedal(pedal: pedals[button]),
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

class _FootFxPedal extends StatelessWidget {
  const new({required this.pedal});

  final FootFxPedal pedal;

  @override
  Widget build(BuildContext context) {
    final control = context.read<ControlCubit>();
    final trackNames = context.watch<TracksCubit>().state.names;
    final rig = context.select<ControlCubit, ControlRig>(
      (cubit) => cubit.state.rig,
    );
    final bank = context.select<ControlCubit, int>(
      (cubit) => cubit.state.activeBank,
    );
    final l10n = context.l10n;
    final button = pedal.button;
    final target = pedal.control;

    final String title;
    var detail = '';
    var hint = '';
    switch (pedal.role) {
      case FootFxRole.exit:
        title = l10n.actionModeExit;
      case FootFxRole.bank:
        title = l10n.footFadeBank(bank == 0 ? 'A' : 'B');
        detail = l10n.footReverseSwitchBank;
      case FootFxRole.inert:
        title = switch (button) {
          PedalButton.recPlay => l10n.actionRecordPlay,
          PedalButton.stop => l10n.actionStop,
          PedalButton.undo => l10n.actionUndo,
          PedalButton.clear => l10n.actionOperationClear,
          _ => l10n.footFxSlot(
            bank == 0 ? 'A' : 'B',
            button.index - PedalButton.track1.index + 1,
          ),
        };
      case FootFxRole.controls:
        final entries = pedal.entries;
        title = pedal.stale
            ? l10n.footFxTargetMissing
            : switch (target) {
                FxBindingTarget() =>
                  _targetName(l10n, target, entries) ??
                      // On a track pedal, a chain that is empty or spans
                      // several racks reads as the pedal's own slot, as
                      // the default list on a new console does.
                      (entries != null &&
                              PedalBindingKey.trackButtons.contains(button)
                          ? l10n.footFxSlot(
                              bank == 0 ? 'A' : 'B',
                              button.index - PedalButton.track1.index + 1,
                            )
                          : bindingTargetLabel(l10n, trackNames, target)),
                ControlValueTarget() => expressionRowName(
                  l10n,
                  trackNames,
                  rig,
                  target,
                ),
                _ => '',
              };
        detail = pedal.momentary ? l10n.footFxHold : l10n.footFxToggle;
        hint = pedal.more > 0
            ? l10n.externalFeedbackMoreTargets(pedal.more)
            : pedal.stale
            ? ''
            : switch (target) {
                FxBindingTarget(:final address) => fxStageLabel(
                  l10n,
                  trackNames,
                  address,
                ),
                ControlValueTarget() => expressionTargetName(
                  l10n,
                  trackNames,
                  rig,
                  target,
                ).destination,
                _ => '',
              };
    }

    // The Pending Hold cue (#1229) on a pedal whose hold is armed.
    final holdCue = context
        .select<ControlCubit, ({bool pending, Duration after})>(
          (cubit) => (
            pending: cubit.state.pendingHolds.contains(button),
            after: cubit.state.holdThreshold,
          ),
        );
    return PerformancePedal(
      keyPrefix: 'foot_fx_pedal',
      button: button,
      holdPending: holdCue.pending,
      holdThreshold: holdCue.after,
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
      detail: detail,
      // The held contact's Toggle/Hold line brightens while a Hold list is
      // down (pen `ri60q`).
      detailHighlighted: pedal.momentary && pedal.lit,
      hint: hint,
      // A stale list stays pressable: its stomp is refused with a notice,
      // on screen and by foot alike (§3 rule 2). Only a switch with nothing
      // behind it is dimmed.
      enabled: pedal.available,
      selected: pedal.lit,
      onPressed: control.footFxPressed,
      onReleased: control.footFxReleased,
      onCancelled: control.footFxCancelled,
      onActivate: () => control.activateFootFxPedal(button),
      onHold: button == PedalButton.bank
          ? () => control.activateFootFxPedal(button, hold: true)
          : null,
    );
  }
}

/// What a chain is called on the face (pen 10/03 names racks: `Funk Wah`):
/// the rack's name when every entry belongs to one rack, the effect's name
/// for a single standalone effect, and null when the chain is empty or spans
/// several racks.
String? _chainName(AppLocalizations l10n, List<TrackEffect> entries) {
  if (entries.isEmpty) return null;
  if (fxSoleRack(entries) case final rack?) return rack.name;
  if (entries.length == 1) return fxBlockName(l10n, entries.single);
  return null;
}

/// The name of what [target] drives: the chain's rack or effect for a chain
/// target, the rack a rack target names, the one effect a slot target names;
/// null when [entries] (the chain the target reaches) is empty or gone, when
/// a chain target's chain spans several racks, or when the named rack or
/// effect is gone.
String? _targetName(
  AppLocalizations l10n,
  FxBindingTarget target,
  List<TrackEffect>? entries,
) {
  if (entries == null || entries.isEmpty) return null;
  return switch (target) {
    FxChainTarget() => _chainName(l10n, entries),
    FxSlotTarget(:final slotId) => switch (entries.where(
      (entry) => entry.slotId == slotId,
    )) {
      final matches when matches.isNotEmpty => fxBlockName(l10n, matches.first),
      _ => null,
    },
    FxRackTarget(:final rackId) => fxSoleRack([
      for (final entry in entries)
        if (entry.rack?.id == rackId) entry,
    ])?.name,
  };
}
