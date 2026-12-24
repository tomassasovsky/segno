import 'dart:math' as math;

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
import 'package:segno/looper/view/edit_panel/stage_tap.dart';
import 'package:segno/looper/view/foot_stage.dart';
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

/// The Bounce foot mode on the stage (SEG-64): the track pedals pick the
/// sources, then the track the result goes to, whose column shows the
/// progress and then the result. One line under the columns always holds how
/// many sources there are, the length, and at most one warning.
class FootBounceView extends StatelessWidget {
  /// Creates a [FootBounceView].
  const new({super.key});

  @override
  Widget build(BuildContext context) {
    final control = context.read<ControlCubit>();
    final (selection, activeBank) = context
        .select<ControlCubit, (FootBounceSelection, int)>(
          (cubit) => (cubit.state.footBounce, cubit.state.activeBank),
        );
    final projection = context.select<LooperBloc, FootBounceProjection>(
      (bloc) => projectFootBounce(selection, bloc.state, bank: activeBank),
    );
    final names = context.watch<TracksCubit>().state.names;
    final contacts = FootContacts(
      pressed: control.footBouncePressed,
      released: control.footBounceReleased,
      cancelled: control.footBounceCancelled,
      // With only a Redo left, the pedal does nothing but hold.
      activate: (button, {hold = false}) => control.activateFootBouncePedal(
        button,
        hold: hold || button == PedalButton.undo && selection.undo == null,
      ),
    );
    return FootStage(
      key: const Key('foot_bounce_view'),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 16,
        children: [
          Expanded(
            child: FootColumns(
              children: [
                for (var slot = 0; slot < 4; slot++)
                  _BounceColumn(
                    key: ValueKey(projection.bank * 4 + slot),
                    button: PedalButton.values[PedalButton.track1.index + slot],
                    projection: projection,
                    contacts: contacts,
                  ),
              ],
            ),
          ),
          _BounceLine(projection: projection, names: names),
        ],
      ),
      strip: FootStrip(
        pedals: _stripPedals(context.l10n, projection, names),
        mode: InteractionMode.bounce,
        contacts: contacts,
      ),
    );
  }
}

/// The pedals under the columns: only those that do something at this step.
Map<PedalButton, FootPedal> _stripPedals(
  AppLocalizations l10n,
  FootBounceProjection projection,
  List<String> names,
) {
  final selection = projection.selection;
  final step = projection.step;
  final destination = selection.destination;
  FootSwitched switched(String name, {required bool on}) => (
    name: name,
    state: on ? l10n.footBounceOn : l10n.footBounceOff,
    on: on,
    held: false,
  );
  final wrap = selection.render.tails == RenderTailRule.wrap;
  final keep = selection.keepSources;
  return {
    for (final pedal in [
      FootPedal(
        button: PedalButton.recPlay,
        press: destination == null
            ? l10n.footBounceNext
            : projection.replaces
            ? l10n.footBounceReplaceTrack(l10n.trackName(names, destination))
            : l10n.footBounceTo(l10n.trackName(names, destination)),
      ),
      FootPedal(button: PedalButton.stop, press: l10n.loopSettingsBack),
      if (selection.undo == null)
        FootPedal(
          button: PedalButton.undo,
          press: l10n.actionRedo,
          switched: (name: l10n.actionRedo, state: '', on: true, held: true),
        )
      else
        FootPedal(
          button: PedalButton.undo,
          press: l10n.footPedalUndo,
          hold: selection.redo == null ? null : l10n.actionRedo,
        ),
      FootPedal(button: PedalButton.mode, press: l10n.actionModeExit),
      switch (step) {
        FootBounceStep.sources => FootPedal(
          button: PedalButton.clear,
          press:
              '${l10n.footBounceWrap}, '
              '${wrap ? l10n.footBounceOn : l10n.footBounceOff}',
          switched: switched(l10n.footBounceWrap, on: wrap),
        ),
        FootBounceStep.done => FootPedal(
          button: PedalButton.clear,
          press: l10n.footBounceNew,
        ),
        _ => FootPedal(
          button: PedalButton.clear,
          press:
              '${l10n.footBounceKeep}, '
              '${keep ? l10n.footBounceOn : l10n.footBounceOff}',
          switched: switched(l10n.footBounceKeep, on: keep),
        ),
      },
      FootPedal(
        button: PedalButton.bank,
        press: l10n.footFadeBank(projection.bank == 0 ? 'B' : 'A'),
      ),
    ])
      if (projection.enabled(pedal.button)) pedal.button: pedal,
  };
}

/// One track: whether it goes in, whether the result can go here, and on
/// the destination the progress and the result.
class _BounceColumn extends StatelessWidget {
  const new({
    required this.button,
    required this.projection,
    required this.contacts,
    super.key,
  });

  final PedalButton button;
  final FootBounceProjection projection;
  final FootContacts contacts;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final selection = projection.selection;
    final channel = projection.channelOf(button)!;
    final choosing = projection.step == FootBounceStep.sources;
    final chosen = projection.lit(button);
    final source = selection.shownSources.contains(channel);
    final enabled = projection.enabled(button);
    final String word;
    if (choosing) {
      word = chosen ? l10n.footBounceSource : l10n.footBounceAdd;
    } else {
      word = projection.recorded.contains(channel)
          ? l10n.footBounceReplacesAudio
          : l10n.footBouncePutHere;
    }
    return FootColumn(
      channel: channel,
      mode: InteractionMode.bounce,
      selected: chosen,
      dimmed: !enabled && !chosen && !source,
      holdSpace: false,
      contacts: contacts,
      pedal: FootPedal(
        button: button,
        press: word,
        kind: enabled ? FootPedalKind.lit : FootPedalKind.inert,
        enabled: enabled,
        // Outlined until it is chosen, then filled.
        switched: (name: word, state: '', on: chosen, held: false),
      ),
      body: switch (projection.step) {
        FootBounceStep.bouncing when chosen => _Bouncing(
          percent: selection.percent,
        ),
        FootBounceStep.done when chosen => _Bounced(
          channel: channel,
          undone: selection.undone,
          source: source,
        ),
        _ => FootMeter(
          channel: channel,
          overlay: source && !choosing
              ? _SourceMark(
                  projection.step == FootBounceStep.done ||
                          // The result stays on the destination.
                          channel == selection.shownDestination ||
                          selection.keepSources
                      ? l10n.footBounceSource
                      : l10n.footBounceSourceClears,
                )
              : null,
        ),
      },
    );
  }
}

/// Marks a source over its meter once the track pedals choose the
/// destination.
class _SourceMark extends StatelessWidget {
  const new(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Align(
    alignment: AlignmentDirectional.topStart,
    child: Container(
      key: const Key('foot_bounce_source'),
      margin: const EdgeInsets.all(16),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      decoration: BoxDecoration(
        color: context.stagePalette.column,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(width: 2, color: context.stagePalette.muted),
      ),
      child: AppText(
        text,
        maxLines: 1,
        style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600),
      ),
    ),
  );
}

/// The destination while the result is made.
class _Bouncing extends StatelessWidget {
  const new({required this.percent});

  final int percent;

  @override
  Widget build(BuildContext context) => FootPanel(
    padding: const EdgeInsets.all(24),
    child: Column(
      mainAxisAlignment: MainAxisAlignment.end,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 24,
      children: [
        FootFigure(
          key: const Key('foot_bounce_progress'),
          text: context.l10n.footMixerPercent(percent),
          sub: context.l10n.footBounceBouncing,
          size: 72,
        ),
        ClipRRect(
          borderRadius: BorderRadius.circular(5),
          child: SizedBox(
            height: 10,
            child: ColoredBox(
              color: context.stagePalette.segment,
              child: FractionallySizedBox(
                alignment: AlignmentDirectional.centerStart,
                widthFactor: percent / 100,
                child: ColoredBox(color: context.stagePalette.ink),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

/// The destination once the result is on it, or was undone.
class _Bounced extends StatelessWidget {
  const new({
    required this.channel,
    required this.undone,
    required this.source,
  });

  final int channel;
  final bool undone;
  final bool source;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 20,
      children: [
        Expanded(
          child: FootMeter(
            channel: channel,
            overlay: source ? _SourceMark(l10n.footBounceSource) : null,
          ),
        ),
        FootFigure(
          key: const Key('foot_bounce_result'),
          text: undone ? l10n.footBounceUndone : l10n.footBounceBounced,
          size: 48,
        ),
      ],
    );
  }
}

/// The line under the columns: the sources at the start, the length at the
/// end, and between them the one thing the player should know. Nothing in it
/// moves from step to step.
class _BounceLine extends StatelessWidget {
  const new({required this.projection, required this.names});

  final FootBounceProjection projection;
  final List<String> names;

  /// The line's height, a touch target's.
  static const double height = 64;

  /// The narrowest it is laid out: the longest warning whole.
  static const double _narrowest = 1600;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.stagePalette;
    final count = projection.selection.shownSources.length;
    final note = projection.step == FootBounceStep.done
        ? null
        : _bounceNote(l10n, projection, names);
    final row = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 26),
      child: Row(
        spacing: 40,
        children: [
          FootSoft(
            count == 0
                ? l10n.footBounceChooseTracks
                : l10n.footBounceSourceCount(count),
            key: const Key('foot_bounce_sources'),
            size: 26,
            colour: palette.soft,
            maxLines: 1,
          ),
          Expanded(
            child: note == null
                ? const SizedBox.shrink()
                : FootSoft(
                    note,
                    key: const Key('foot_bounce_note'),
                    size: 26,
                    colour: palette.amber,
                    maxLines: 1,
                  ),
          ),
          if (count > 0) _LengthControls(projection: projection),
        ],
      ),
    );
    // Narrower than its words need, the line shrinks as one piece.
    return LayoutBuilder(
      builder: (context, constraints) => FittedBox(
        child: SizedBox(
          width: math.max(constraints.maxWidth, _narrowest),
          height: height,
          child: row,
        ),
      ),
    );
  }
}

/// Why the player cannot go on or, when they can, the first thing the result
/// leaves out.
String? _bounceNote(
  AppLocalizations l10n,
  FootBounceProjection projection,
  List<String> names,
) {
  final selection = projection.selection;
  final sources = selection.render.sources;
  String list(Set<int> channels) => [
    for (final channel in channels.toList()..sort())
      l10n.trackName(names, channel),
  ].join(', ');
  final transposed = projection.transposed.intersection(sources);
  return switch (selection.verdict) {
    null => null,
    EngineResult.ok => switch (selection.plan) {
      SelectedRenderPlan(:final pluginTracks) when pluginTracks.isNotEmpty =>
        l10n.footBouncePlugins(list(pluginTracks)),
      SelectedRenderPlan() when transposed.isNotEmpty =>
        l10n.footBounceTransposed(list(transposed)),
      SelectedRenderPlan(:final onceCutTracks) when onceCutTracks.isNotEmpty =>
        l10n.footBounceOnceCut(list(onceCutTracks)),
      SelectedRenderPlan(:final fadedTracks) when fadedTracks.isNotEmpty =>
        l10n.footBounceFaded(list(fadedTracks)),
      _ => null,
    },
    EngineResult.noCommonCycle =>
      projection.hasGrid
          ? l10n.footBounceNoCycle
          : l10n.footBounceNoCycleNoTempo,
    EngineResult.capacity => l10n.footBounceTooLongHelp,
    _ =>
      projection.capturing.intersection(sources).isNotEmpty
          ? l10n.footBounceSourceBusy
          : l10n.footBounceUnavailable,
  };
}

/// How long the result is: `4 bars`, `6 beats` or, without a tempo, `4.2 s`.
String? _lengthText(AppLocalizations l10n, FootBounceSelection selection) {
  final done = selection.step == FootBounceStep.done;
  final plan = done ? selection.route!.plan : selection.plan;
  final chosen = done
      ? selection.route!.render.lengthBars
      : selection.render.lengthBars;
  if (plan == null) {
    return chosen == null ? null : l10n.stageBarsFigure(chosen);
  }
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

/// `[Common cycle]  [−]  [+]  12 bars`. The buttons are there while the
/// sources are chosen; the length stays where it is after them.
class _LengthControls extends StatelessWidget {
  const new({required this.projection});

  final FootBounceProjection projection;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final control = context.read<ControlCubit>();
    final choosing = projection.step == FootBounceStep.sources;
    final shorter = projection.shorter;
    final longer = projection.longer;
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 12,
      children: [
        _LengthButton(
          key: const Key('foot_bounce_common'),
          label: l10n.footBounceCommonCycle,
          visible: choosing,
          selected: projection.selection.render.lengthBars == null,
          onTap: () => control.setFootBounceLength(null),
        ),
        _LengthButton(
          key: const Key('foot_bounce_shorter'),
          label: '−',
          semanticLabel: l10n.footBounceShorter,
          visible: choosing,
          onTap: shorter == null
              ? null
              : () => control.setFootBounceLength(shorter),
        ),
        _LengthButton(
          key: const Key('foot_bounce_longer'),
          label: '+',
          semanticLabel: l10n.footBounceLonger,
          visible: choosing,
          onTap: longer == null
              ? null
              : () => control.setFootBounceLength(longer),
        ),
        SizedBox(
          width: 230,
          child: AppText(
            _lengthText(l10n, projection.selection) ?? '—',
            key: const Key('foot_bounce_length'),
            maxLines: 1,
            textAlign: TextAlign.end,
            style: const TextStyle(fontSize: 32, fontWeight: FontWeight.w600),
          ),
        ),
      ],
    );
  }
}

/// One button of the length, which keeps its place when it is not
/// [visible].
class _LengthButton extends StatelessWidget {
  const new({
    required this.label,
    required this.visible,
    required this.onTap,
    this.semanticLabel,
    this.selected,
    super.key,
  });

  final String label;
  final String? semanticLabel;
  final bool visible;
  final bool? selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.stagePalette;
    final selected = this.selected ?? false;
    return Visibility(
      visible: visible,
      maintainSize: true,
      maintainAnimation: true,
      maintainState: true,
      child: StageTap(
        semanticLabel: semanticLabel ?? label,
        selected: this.selected,
        borderRadius: 14,
        onTap: onTap,
        child: Opacity(
          opacity: onTap == null ? 0.45 : 1,
          child: Container(
            height: _BounceLine.height,
            constraints: const BoxConstraints(minWidth: 72),
            padding: const EdgeInsets.symmetric(horizontal: 22),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: palette.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                width: 2,
                color: selected ? palette.muted : palette.edge,
              ),
            ),
            child: AppText(
              label,
              maxLines: 1,
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w600,
                color: selected ? palette.ink : palette.soft,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
