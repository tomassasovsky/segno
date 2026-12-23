import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_bounce.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/looper/view/foot_pedal_rows.dart';
import 'package:segno/looper/view/foot_top_bar.dart';
import 'package:segno/looper/view/performance_pedal.dart';
import 'package:segno/theme/theme.dart';

/// Why a Bounce changed nothing, in words.
String footBounceNoticeText(AppLocalizations l10n, FootBounceNotice notice) =>
    switch (notice) {
      FootBounceNotice.tracksChanged => l10n.footBounceRefusedChanged,
      FootBounceNotice.modeMismatch => l10n.footBounceRefusedMode,
      FootBounceNotice.capacity => l10n.footBounceRefusedCapacity,
      FootBounceNotice.busy => l10n.footBounceRefusedBusy,
      FootBounceNotice.failed ||
      FootBounceNotice.landed => l10n.footBounceRefusedFailed,
    };

/// The ten-pedal Bounce surface (#1202), driven by the shared Control owner.
/// The track pedals pick the sources and then the destination; the panel
/// beside them shows what goes where, how long it is and what it leaves out.
class FootBounceView extends StatelessWidget {
  /// Creates the performance surface within the real Tracks hierarchy.
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final control = context.read<ControlCubit>();
    final (selection, bank) = context
        .select<ControlCubit, (FootBounceSelection, int)>(
          (cubit) => (cubit.state.footBounce, cubit.state.activeBank),
        );
    final projection = context.select<LooperBloc, FootBounceProjection>(
      (bloc) => projectFootBounce(selection, bloc.state, bank: bank),
    );
    return DefaultTextStyle.merge(
      style: TextStyle(
        fontWeight: FontWeight.w400,
        fontFamily: SurfaceTheme.displayFont,
        color: context.surface.textPrimary,
      ),
      child: Column(
        key: const Key('foot_bounce_view'),
        children: [
          FootTopBar(
            exitKey: const Key('foot_bounce_exit'),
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
                          context.l10n.actionModeBounce,
                          style: const TextStyle(fontSize: 40),
                        ),
                      ),
                      Positioned.fill(
                        child: FootPedalRows(
                          pedal: (button) => _FootBouncePedal(
                            button: button,
                            projection: projection,
                          ),
                        ),
                      ),
                      PositionedDirectional(
                        start: 940,
                        top: 140,
                        width: 820,
                        height: 330,
                        child: _BouncePanel(projection: projection),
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

/// The panel beside the rear pedals: the step, the route, the length and
/// what the player should know before going on.
class _BouncePanel extends StatelessWidget {
  const new({required this.projection});

  final FootBounceProjection projection;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final names = context.watch<TracksCubit>().state.names;
    final selection = projection.selection;
    final sources = projection.step == FootBounceStep.sources;
    final length = _lengthText(l10n, selection);
    return Column(
      key: const Key('foot_bounce_panel'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: AppText(
                switch (projection.step) {
                  FootBounceStep.sources => l10n.footBounceSelectSources,
                  FootBounceStep.destination =>
                    l10n.footBounceChooseDestination,
                  FootBounceStep.bouncing =>
                    '${l10n.footBounceBouncing} · '
                        '${l10n.footMixerPercent(selection.percent)}',
                  FootBounceStep.done =>
                    selection.undone
                        ? l10n.footBounceUndone
                        : l10n.footBounceDone(
                            l10n.trackName(names, selection.route!.destination),
                          ),
                },
                key: const Key('foot_bounce_heading'),
                style: TextStyle(fontSize: 26, color: surface.textSecondary),
              ),
            ),
            if (!sources && length != null)
              AppText(
                length,
                key: const Key('foot_bounce_length'),
                style: TextStyle(fontSize: 22, color: surface.textSecondary),
              ),
          ],
        ),
        const SizedBox(height: 16),
        if (sources) ...[
          _SourceChips(projection: projection, names: names),
          const SizedBox(height: 26),
          _LengthRow(projection: projection, length: length),
        ] else
          _BounceRouteMap(projection: projection, names: names),
        if (projection.step != FootBounceStep.done) ...[
          const SizedBox(height: 14),
          Flexible(
            child: _BounceNotes(projection: projection, names: names),
          ),
        ],
      ],
    );
  }
}

/// How long the result is: `4 bars`, `6 beats` or, without a tempo, `4.2 s`.
String? _lengthText(AppLocalizations l10n, FootBounceSelection selection) {
  final done = selection.step == FootBounceStep.done;
  final plan = done ? selection.route!.plan : selection.plan;
  final chosen = done
      ? selection.route!.render.lengthBars
      : selection.render.lengthBars;
  if (chosen != null) return l10n.stageBarsFigure(chosen);
  if (plan == null) return null;
  int? whole(double? value) {
    final rounded = value?.round();
    return rounded != null && rounded > 0 && (value! - rounded).abs() < 0.01
        ? rounded
        : null;
  }

  if (whole(plan.bars) case final bars?) return l10n.stageBarsFigure(bars);
  if (whole(plan.beats) case final beats?) return l10n.footBounceBeats(beats);
  return l10n.footFadeSecondsSpaced(plan.seconds.toStringAsFixed(1));
}

/// A track's name in a box, as a source or the destination.
class _TrackChip extends StatelessWidget {
  const new({required this.name, super.key});

  final String name;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Container(
      constraints: const BoxConstraints(maxWidth: 200, minHeight: 46),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: surface.control,
        border: Border.all(color: surface.borderStrong),
        borderRadius: BorderRadius.circular(4),
      ),
      child: AppText(
        name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 22),
      ),
    );
  }
}

/// The chosen sources, or where to choose them.
class _SourceChips extends StatelessWidget {
  const new({
    required this.projection,
    required this.names,
    this.centred = false,
  });

  final FootBounceProjection projection;
  final List<String> names;
  final bool centred;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final channels = projection.selection.shownSources.toList()..sort();
    if (channels.isEmpty) {
      return SizedBox(
        height: 46,
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: AppText(
            l10n.footBounceChooseTracks,
            key: const Key('foot_bounce_choose'),
            style: TextStyle(fontSize: 22, color: context.surface.textMuted),
          ),
        ),
      );
    }
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      alignment: centred ? WrapAlignment.center : WrapAlignment.start,
      children: [
        for (final channel in channels)
          _TrackChip(
            key: Key('foot_bounce_source_$channel'),
            name: l10n.trackName(names, channel),
          ),
      ],
    );
  }
}

/// `Length  [Common cycle]  −  12 bars  +`.
class _LengthRow extends StatelessWidget {
  const new({required this.projection, required this.length});

  final FootBounceProjection projection;
  final String? length;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final control = context.read<ControlCubit>();
    final common = projection.selection.render.lengthBars == null;
    final shorter = projection.shorter;
    final longer = projection.longer;
    return Row(
      children: [
        AppText(
          l10n.paramLength,
          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600),
        ),
        const SizedBox(width: 16),
        _LengthButton(
          key: const Key('foot_bounce_common'),
          label: l10n.footBounceCommonCycle,
          selected: common,
          onPressed: () => control.setFootBounceLength(null),
        ),
        const SizedBox(width: 16),
        _LengthButton(
          key: const Key('foot_bounce_shorter'),
          label: '−',
          semanticLabel: l10n.footBounceShorter,
          onPressed: shorter == null
              ? null
              : () => control.setFootBounceLength(shorter),
        ),
        SizedBox(
          width: 150,
          child: AppText(
            length ?? '—',
            key: const Key('foot_bounce_length'),
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 22,
              color: length == null ? surface.textMuted : null,
            ),
          ),
        ),
        _LengthButton(
          key: const Key('foot_bounce_longer'),
          label: '+',
          semanticLabel: l10n.footBounceLonger,
          onPressed: longer == null
              ? null
              : () => control.setFootBounceLength(longer),
        ),
      ],
    );
  }
}

/// One button of the length row.
class _LengthButton extends StatelessWidget {
  const new({
    required this.label,
    required this.onPressed,
    this.semanticLabel,
    this.selected = false,
    super.key,
  });

  final String label;
  final String? semanticLabel;
  final bool selected;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final surface = context.surface;
    return Semantics(
      selected: selected,
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(54, 54),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          backgroundColor: selected ? surface.controlStrong : null,
          side: BorderSide(
            color: selected ? surface.textSecondary : surface.borderStrong,
          ),
          textStyle: const TextStyle(
            fontFamily: SurfaceTheme.displayFont,
            fontSize: 22,
            fontWeight: FontWeight.w400,
          ),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        ),
        child: AppText(label, semanticsLabel: semanticLabel),
      ),
    );
  }
}

/// The sources, a line down to the destination, and what happens to them.
class _BounceRouteMap extends StatelessWidget {
  const new({required this.projection, required this.names});

  final FootBounceProjection projection;
  final List<String> names;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final surface = context.surface;
    final selection = projection.selection;
    final done = projection.step == FootBounceStep.done;
    final route = selection.route;
    final destination = selection.shownDestination;
    final replaces = !done && projection.replaces;
    final keeps = done ? route!.keepSources : selection.keepSources;
    final tails = done ? route!.render.tails : selection.render.tails;
    return Column(
      children: [
        _SourceChips(projection: projection, names: names, centred: true),
        Container(width: 2, height: 20, color: surface.borderStrong),
        Container(
          key: const Key('foot_bounce_destination'),
          constraints: const BoxConstraints(minWidth: 236, minHeight: 54),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
          decoration: BoxDecoration(
            color: surface.control,
            border: Border.all(
              color: replaces ? surface.warning : surface.borderStrong,
            ),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            spacing: 16,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 300),
                child: AppText(
                  destination == null
                      ? l10n.footBounceDestination
                      : l10n.trackName(names, destination),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 24),
                ),
              ),
              if (replaces)
                AppText(
                  l10n.footBounceReplaces,
                  style: TextStyle(fontSize: 18, color: surface.warning),
                ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Row(
          key: const Key('foot_bounce_facts'),
          mainAxisAlignment: MainAxisAlignment.center,
          spacing: 24,
          children: [
            for (final fact in [
              if (keeps) l10n.footBounceKeep else l10n.footBounceClear,
              if (tails == RenderTailRule.wrap)
                l10n.footBounceWrap
              else
                l10n.footBounceCut,
              if (done && !selection.undone)
                if (projection.playing.contains(destination))
                  l10n.pedalLightsPlaying
                else
                  l10n.stageTrackStopped,
            ])
              AppText(
                fact,
                style: TextStyle(fontSize: 19, color: surface.textSecondary),
              ),
          ],
        ),
      ],
    );
  }
}

/// Why the player cannot go on, or what the result leaves out.
class _BounceNotes extends StatelessWidget {
  const new({required this.projection, required this.names});

  final FootBounceProjection projection;
  final List<String> names;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final selection = projection.selection;
    final sources = selection.render.sources;
    final plan = selection.plan;
    String list(Set<int> channels) => [
      for (final channel in channels.toList()..sort())
        l10n.trackName(names, channel),
    ].join(', ');
    final transposed = projection.transposed.intersection(sources);
    final notes = switch (selection.verdict) {
      null => const <String>[],
      EngineResult.ok => [
        if (plan != null) ...[
          if (plan.pluginTracks.isNotEmpty)
            l10n.footBouncePlugins(list(plan.pluginTracks)),
          if (transposed.isNotEmpty)
            l10n.footBounceTransposed(list(transposed)),
          if (plan.fadedTracks.isNotEmpty)
            l10n.footBounceFaded(list(plan.fadedTracks)),
          if (plan.onceCutTracks.isNotEmpty)
            l10n.footBounceOnceCut(list(plan.onceCutTracks)),
        ],
      ],
      EngineResult.noCommonCycle => [
        if (projection.hasGrid)
          l10n.footBounceNoCycle
        else
          l10n.footBounceNoCycleNoTempo,
      ],
      EngineResult.capacity => [l10n.footBounceTooLongHelp],
      _ => [
        if (projection.capturing.intersection(sources).isNotEmpty)
          l10n.footBounceSourceBusy
        else
          l10n.footBounceUnavailable,
      ],
    };
    if (notes.isEmpty) return const SizedBox.shrink();
    return AppText(
      notes.join('\n'),
      key: const Key('foot_bounce_notes'),
      maxLines: 4,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(fontSize: 19, color: context.surface.warning),
    );
  }
}

class _FootBouncePedal extends StatelessWidget {
  const new({required this.button, required this.projection});

  final PedalButton button;
  final FootBounceProjection projection;

  @override
  Widget build(BuildContext context) {
    final control = context.read<ControlCubit>();
    final names = context.watch<TracksCubit>().state.names;
    final pending = context.select<ControlCubit, bool>(
      (cubit) => cubit.state.pendingHolds.contains(button),
    );
    final threshold = context.select<ControlCubit, Duration>(
      (cubit) => cubit.state.holdThreshold,
    );
    final l10n = context.l10n;
    final selection = projection.selection;
    final canRedo =
        button == PedalButton.undo &&
        selection.redo != null &&
        projection.enabled(button);
    final (title, detail) = _words(l10n, names);
    return PerformancePedal(
      keyPrefix: 'foot_bounce_pedal',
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
      titleMaxLines: 2,
      detail: detail,
      hint: canRedo ? l10n.footBounceHoldRedo : '',
      enabled: projection.enabled(button),
      selected: projection.lit(button),
      holdPending: pending,
      holdThreshold: threshold,
      onPressed: control.footBouncePressed,
      onReleased: control.footBounceReleased,
      onCancelled: control.footBounceCancelled,
      onActivate: () => control.activateFootBouncePedal(button),
      onHold: canRedo
          ? () => control.activateFootBouncePedal(button, hold: true)
          : null,
    );
  }

  /// The pedal's caption: what it does over what that is about.
  (String, String) _words(AppLocalizations l10n, List<String> names) {
    final selection = projection.selection;
    final step = projection.step;
    final destination = selection.destination;
    switch (button) {
      case PedalButton.recPlay:
        return switch (step) {
          FootBounceStep.sources => (
            l10n.footBounceNext,
            projection.ready
                ? l10n.footBounceChooseDestination
                : selection.verdict == EngineResult.capacity
                ? l10n.footBounceTooLong
                : l10n.footBounceSelectSources,
          ),
          FootBounceStep.destination => (
            projection.replaces
                ? l10n.footBounceReplace
                : l10n.actionModeBounce,
            destination == null
                ? l10n.footBounceChooseDestination
                : l10n.trackName(names, destination),
          ),
          FootBounceStep.bouncing => (
            l10n.footBounceBouncing,
            l10n.footMixerPercent(selection.percent),
          ),
          FootBounceStep.done => (
            selection.undone ? l10n.footBounceUndone : l10n.footBounceComplete,
            '',
          ),
        };
      case PedalButton.stop:
        return (l10n.loopSettingsBack, l10n.footBounceSources);
      case PedalButton.undo:
        final undo = selection.undo;
        return (
          l10n.actionUndo,
          undo == null
              ? l10n.footBounceNothingToUndo
              : undo.ready
              ? l10n.footBounceWhole
              : l10n.footBounceTracksChanged,
        );
      case PedalButton.mode:
        return (l10n.actionModeExit, '');
      case PedalButton.clear:
        return switch (step) {
          FootBounceStep.sources =>
            selection.render.tails == RenderTailRule.wrap
                ? (l10n.footBounceWrap, l10n.footBounceWrapDetail)
                : (l10n.footBounceCut, l10n.footBounceCutDetail),
          FootBounceStep.done => (l10n.footBounceNew, ''),
          _ => (
            selection.keepSources ? l10n.footBounceKeep : l10n.footBounceClear,
            l10n.footBounceAfter,
          ),
        };
      case PedalButton.bank:
        return projection.bank == 0
            ? (l10n.customBankA, l10n.footMixerTracksPage(1, 4))
            : (l10n.customBankB, l10n.footMixerTracksPage(5, 8));
      case PedalButton.track1:
      case PedalButton.track2:
      case PedalButton.track3:
      case PedalButton.track4:
        final channel = projection.channelOf(button)!;
        final recorded = projection.recorded.contains(channel);
        return (
          l10n.trackName(names, channel),
          projection.capturing.contains(channel)
              ? l10n.readoutStateRecording
              : switch (step) {
                  FootBounceStep.sources =>
                    selection.render.sources.contains(channel)
                        ? l10n.footSelected
                        : recorded
                        ? ''
                        : l10n.stageTrackEmpty,
                  FootBounceStep.destination || FootBounceStep.bouncing =>
                    recorded
                        ? l10n.footBounceReplaceAudio
                        : l10n.stageTrackEmpty,
                  FootBounceStep.done =>
                    channel == selection.route!.destination
                        ? l10n.footBounceDestination
                        : '',
                },
        );
    }
  }
}
