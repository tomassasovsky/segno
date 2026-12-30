import 'package:backing_repository/backing_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';
import 'package:segno/backing/cubit/backing_mix_cubit.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_backing.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/foot_stage.dart';
import 'package:segno/looper/view/stage_band_status.dart';
import 'package:segno/theme/theme.dart';

/// Why a backing file did not play, in words.
String footBackingFailureText(AppLocalizations l10n, BackingFailure failure) =>
    l10n.footBackingFailed(failure.name, switch (failure.reason) {
      BackingFailureReason.missing => l10n.footBackingReasonMissing,
      BackingFailureReason.damaged => l10n.footBackingReasonDamaged,
      BackingFailureReason.unsupported => l10n.footBackingReasonUnsupported,
      BackingFailureReason.tooLong => l10n.footBackingReasonTooLong,
      BackingFailureReason.noMemory => l10n.footBackingReasonNoMemory,
      BackingFailureReason.storage => l10n.footBackingReasonStorage,
      BackingFailureReason.notRunning => l10n.footBackingReasonNotRunning,
      BackingFailureReason.busy => l10n.footBackingReasonBusy,
    });

/// The Backing foot mode on the stage (SEG-60), laid out as Sessions is: the
/// loops stay on top, short, and keep playing; under them the file in the
/// player with its time, and at the foot of each column the file its track
/// pedal selects.
class FootBackingView extends StatelessWidget {
  /// Creates a [FootBackingView].
  const new({super.key});

  /// The height of the loops on top.
  static const double loopsHeight = 220;

  @override
  Widget build(BuildContext context) {
    final control = context.read<ControlCubit>();
    final (page, bank) = context.select<ControlCubit, (int, int)>(
      (cubit) =>
          (cubit.state.footBackingPage, cubit.state.activeBank.clamp(0, 1)),
    );
    final projection = context.select<BackingCubit, FootBackingProjection>(
      (cubit) => FootBackingProjection(cubit.state.backing, page: page),
    );
    final contacts = FootContacts(
      pressed: control.footBackingPressed,
      released: control.footBackingReleased,
      cancelled: control.footBackingCancelled,
      activate: control.activateFootBackingPedal,
    );
    return FootStage(
      key: const Key('foot_backing_view'),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: loopsHeight,
            child: FootColumns(
              children: [
                for (var slot = 0; slot < 4; slot++)
                  FootColumn(
                    key: ValueKey(bank * 4 + slot),
                    channel: bank * 4 + slot,
                    mode: InteractionMode.backing,
                    body: FootMeter(channel: bank * 4 + slot),
                  ),
              ],
            ),
          ),
          Expanded(
            child: Center(child: _InPlayer(projection: projection)),
          ),
          if (projection.items.isNotEmpty) ...[
            _FilesHeading(projection: projection),
            const SizedBox(height: 16),
            Row(
              spacing: 16,
              children: [
                for (final button in PedalBindingKey.trackButtons)
                  Expanded(
                    child: _FileCard(
                      button: button,
                      projection: projection,
                      contacts: contacts,
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
      strip: FootStrip(
        mode: InteractionMode.backing,
        contacts: contacts,
        pedals: _stripPedals(context.l10n, projection),
      ),
    );
  }
}

/// The pedals under the columns: only what each one can do now is written.
Map<PedalButton, FootPedal> _stripPedals(
  AppLocalizations l10n,
  FootBackingProjection projection,
) {
  // Rec/Play keeps its card while its file is being read, though a press
  // waits: the card would otherwise blink away and back.
  final reading =
      projection.loading != null && projection.loading == projection.selected;
  FootPedal pedal(PedalButton button, String press, [String? hold]) {
    final presses = projection.pressable(button);
    final waits = reading && button == PedalButton.recPlay;
    final holds = projection.holdable(button);
    return FootPedal(
      button: button,
      press: presses || waits ? press : '',
      hold: holds ? hold : null,
      kind: presses || holds || waits ? FootPedalKind.lit : FootPedalKind.inert,
      enabled: presses || holds,
    );
  }

  return {
    PedalButton.recPlay: pedal(
      PedalButton.recPlay,
      projection.pauses
          ? l10n.footBackingPause
          : projection.playsSelected
          ? l10n.footBackingPlaySelected
          : l10n.footBackingPlay,
    ),
    PedalButton.stop: pedal(PedalButton.stop, l10n.stageBackingStop),
    PedalButton.undo: pedal(
      PedalButton.undo,
      l10n.footBackingPrevious,
      l10n.footBackingBack,
    ),
    PedalButton.mode: pedal(PedalButton.mode, l10n.actionModeExit),
    PedalButton.clear: pedal(
      PedalButton.clear,
      l10n.stageBackingNext,
      l10n.footBackingForward,
    ),
    PedalButton.bank: pedal(
      PedalButton.bank,
      l10n.footBackingNextPage,
      l10n.stageBackingEnd,
    ),
  };
}

/// The file in the player: whether it plays, its name, how far it is, and
/// what happens at its end. With none, how to get one.
class _InPlayer extends StatelessWidget {
  const new({required this.projection});

  final FootBackingProjection projection;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (name, loading) = context.select<BackingCubit, (String?, String?)>((
      cubit,
    ) {
      final backing = cubit.state.backing;
      return (
        backing.player.loaded == null ? null : backing.loaded?.name,
        backing.loadingName,
      );
    });
    final shown = name ?? loading;
    if (shown == null) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        spacing: 8,
        children: [
          AppText(
            projection.items.isEmpty
                ? l10n.stageBackingEmpty
                : l10n.footBackingNothing,
            key: const Key('foot_backing_empty'),
            style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w600),
          ),
          if (projection.items.isEmpty) FootSoft(l10n.stageBackingAddHint),
        ],
      );
    }
    final (String state, Color colour) = name == null
        ? (l10n.footBackingLoading, context.stagePalette.soft)
        : switch (projection.transport) {
            BackingTransport.playing => (
              l10n.footBackingPlaying,
              context.stagePalette.playing,
            ),
            BackingTransport.paused => (
              l10n.footBackingPaused,
              context.stagePalette.soft,
            ),
            BackingTransport.stopped => (
              l10n.footBackingStopped,
              context.stagePalette.soft,
            ),
          };
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        Row(
          children: [
            Expanded(
              child: FootSoft(
                state,
                key: const Key('foot_backing_state'),
                colour: colour,
                maxLines: 1,
              ),
            ),
            const _AtTheEnd(),
          ],
        ),
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          spacing: 32,
          children: [
            Expanded(
              child: AppText(
                shown,
                key: const Key('foot_backing_name'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 48,
                  height: 1.15,
                  fontWeight: FontWeight.w600,
                  letterSpacing: -0.5,
                ),
              ),
            ),
            if (name != null) const _Time(),
          ],
        ),
        const _Position(),
      ],
    );
  }
}

/// `At the end: Repeat`.
class _AtTheEnd extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final end = context.select<BackingMixCubit, BackingEnd>(
      (cubit) => cubit.state.mix.end,
    );
    final word = switch (end) {
      BackingEnd.stop => l10n.stageBackingStop,
      BackingEnd.repeat => l10n.stageBackingRepeat,
      BackingEnd.next => l10n.stageBackingNext,
    };
    return FootSoft(
      '${l10n.stageBackingEnd}: $word',
      key: const Key('foot_backing_end'),
      maxLines: 1,
    );
  }
}

/// `1:12 / 3:42`.
class _Time extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) => AppText(
    // Selected as text: the position moves many times a second, the figure
    // once.
    context.select<BackingCubit, String>((cubit) {
      final player = cubit.state.backing.player;
      return '${backingTime(player.positionTime)} / '
          '${backingTime(player.length)}';
    }),
    key: const Key('foot_backing_time'),
    maxLines: 1,
    style: const TextStyle(
      fontSize: 34,
      height: 1.15,
      fontWeight: FontWeight.w600,
      fontFeatures: [FontFeature.tabularFigures()],
    ),
  );
}

/// How far the file is, as a bar.
class _Position extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final fraction = context.select<BackingCubit, double>((cubit) {
      final player = cubit.state.backing.player;
      return player.frames > 0
          ? (player.position / player.frames).clamp(0.0, 1.0)
          : 0;
    });
    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: SizedBox(
        height: 8,
        child: ColoredBox(
          color: context.stagePalette.meterTrack,
          child: FractionallySizedBox(
            key: const Key('foot_backing_position'),
            alignment: AlignmentDirectional.centerStart,
            widthFactor: fraction,
            child: ColoredBox(color: context.stagePalette.ink),
          ),
        ),
      ),
    );
  }
}

/// `Files · page 1 of 2`.
class _FilesHeading extends StatelessWidget {
  const new({required this.projection});

  final FootBackingProjection projection;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AppText(
      [
        l10n.footBackingFiles,
        if (projection.pageCount > 1)
          l10n.footSessionsPageLower(projection.page + 1, projection.pageCount),
      ].join(' · '),
      key: const Key('foot_backing_page'),
      maxLines: 1,
      style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600),
    );
  }
}

/// The file a track pedal selects: a stripe of the pedal's colour, the name,
/// and its state or its length. The selected one has an outline.
class _FileCard extends StatelessWidget {
  const new({
    required this.button,
    required this.projection,
    required this.contacts,
  });

  static const double _height = 116;

  final PedalButton button;
  final FootBackingProjection projection;
  final FootContacts contacts;

  @override
  Widget build(BuildContext context) {
    final item = projection.itemOf(button);
    if (item == null) return const SizedBox(height: _height);
    final l10n = context.l10n;
    final available = projection.available(item);
    final selected = item.digest == projection.selected;
    final loaded = item.digest == projection.loaded;
    final length = context.select<BackingCubit, Duration?>(
      (cubit) => cubit.state.backing.lengths[item.digest],
    );
    final (String? word, Color colour) = !available
        ? (l10n.stageBackingMissing, context.stagePalette.faint)
        : item.digest == projection.loading
        ? (l10n.footBackingLoading, context.stagePalette.dim)
        : loaded && projection.playing
        ? (l10n.footBackingPlaying, context.stagePalette.playing)
        : loaded && projection.transport == BackingTransport.paused
        ? (l10n.footBackingPaused, context.stagePalette.dim)
        : selected
        ? (l10n.footBackingSelected, context.stagePalette.dim)
        : (null, context.stagePalette.dim);
    return FootPedalTarget(
      pedal: FootPedal(button: button, press: item.name, enabled: available),
      contacts: contacts,
      child: Container(
        key: Key('foot_backing_card_${button.name}'),
        height: _height,
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
        decoration: BoxDecoration(
          color: context.stagePalette.column,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            width: 2,
            color: selected ? context.stagePalette.muted : Colors.transparent,
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 14,
          children: [
            SizedBox(
              width: 4,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: available
                      ? footPedalColour(
                          context,
                          button,
                          InteractionMode.backing,
                        )
                      : context.stagePalette.cellInert,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  AppText(
                    item.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 30,
                      height: 1.1,
                      fontWeight: FontWeight.w600,
                      letterSpacing: -0.5,
                      color: available ? null : context.stagePalette.faint,
                    ),
                  ),
                  FootSoft(
                    [
                      ?word,
                      if (available && length != null) backingTime(length),
                    ].join(' · '),
                    size: 20,
                    colour: colour,
                    maxLines: 1,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
