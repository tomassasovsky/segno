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
          captioned: true,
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
      body: choosing
          ? FootMeter(channel: channel)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 14,
              children: [
                // Every column keeps the mark's place, so the loops line up.
                SizedBox(
                  height: _SourceMark.height,
                  child: source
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
                Expanded(
                  child: projection.step == FootBounceStep.bouncing && chosen
                      ? _Bouncing(percent: selection.percent)
                      : FootMeter(channel: channel),
                ),
                if (projection.step == FootBounceStep.done && chosen)
                  _Bounced(undone: selection.undone),
              ],
            ),
    );
  }
}

/// Marks a source above its loop once the track pedals choose the
/// destination.
class _SourceMark extends StatelessWidget {
  const new(this.text);

  final String text;

  static const double height = 48;

  @override
  Widget build(BuildContext context) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: Container(
      key: const Key('foot_bounce_source'),
      height: height,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        border: Border.all(width: 2, color: context.stagePalette.muted),
      ),
      child: Center(
        widthFactor: 1,
        child: AppText(
          text,
          maxLines: 1,
          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w600),
        ),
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
    // With the panel's edge, the inset of the cards' words.
    padding: const EdgeInsets.fromLTRB(17, 24, 17, 24),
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

/// Says on the destination that the result is on it, or was undone: in the
/// place and the size of the pedal card that was there.
class _Bounced extends StatelessWidget {
  const new({required this.undone});

  final bool undone;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.stagePalette;
    return Container(
      key: const Key('foot_bounce_result'),
      height: FootTrackCard.cardHeight,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      alignment: AlignmentDirectional.centerStart,
      decoration: BoxDecoration(
        color: palette.cellDark,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(width: 3, color: palette.edge),
      ),
      child: AppText(
        undone ? l10n.footBounceUndone : l10n.footBounceBounced,
        maxLines: 1,
        style: const TextStyle(
          fontSize: 32,
          height: 1.2,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }
}

/// The line under the columns, on their grid: the sources under the first,
/// the one thing the player should know under the second, the length's
/// buttons under the third and the length under the fourth. Nothing in it
/// moves from step to step.
class _BounceLine extends StatelessWidget {
  const new({required this.projection, required this.names});

  final FootBounceProjection projection;
  final List<String> names;

  /// The line's height, a touch target's.
  static const double height = 64;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final palette = context.stagePalette;
    final count = projection.selection.shownSources.length;
    final note = projection.step == FootBounceStep.done
        ? null
        : _bounceNote(l10n, projection, names);
    return Row(
      spacing: 16,
      children: [
        _LineCell(
          child: FootSoft(
            count == 0
                ? l10n.footBounceChooseTracks
                : l10n.footBounceSourceCount(count),
            key: const Key('foot_bounce_sources'),
            size: 26,
            colour: palette.soft,
            maxLines: 1,
          ),
        ),
        _LineCell(
          child: note == null
              ? null
              : FootSoft(
                  note,
                  key: const Key('foot_bounce_note'),
                  colour: palette.amber,
                  maxLines: 2,
                ),
        ),
        _LineCell(
          child: count == 0 || projection.step != FootBounceStep.sources
              ? null
              : _LengthButtons(projection: projection),
        ),
        _LineCell(
          child: count == 0
              ? null
              : AppText(
                  _lengthText(l10n, projection.selection) ?? '—',
                  key: const Key('foot_bounce_length'),
                  maxLines: 1,
                  style: const TextStyle(
                    fontSize: 32,
                    fontWeight: FontWeight.w600,
                  ),
                ),
        ),
      ],
    );
  }
}

/// One column's part of the line, between the edges of what that column
/// holds. In a narrower column it shrinks as one piece.
class _LineCell extends StatelessWidget {
  const new({required this.child});

  final Widget? child;

  /// A column's edge and padding.
  static const double _inset = 26;

  /// Its width on the 1920 stage.
  static const double _width = 404;

  @override
  Widget build(BuildContext context) => Expanded(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: _inset),
      child: SizedBox(
        height: _BounceLine.height,
        child: LayoutBuilder(
          builder: (context, constraints) => FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: SizedBox(
              width: math.max(constraints.maxWidth, _width),
              height: _BounceLine.height,
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: child,
              ),
            ),
          ),
        ),
      ),
    ),
  );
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

/// `[Common cycle]  [−]  [+]`, beside the length they change while the
/// sources are chosen.
class _LengthButtons extends StatelessWidget {
  const new({required this.projection});

  final FootBounceProjection projection;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final control = context.read<ControlCubit>();
    final shorter = projection.shorter;
    final longer = projection.longer;
    return Row(
      spacing: 12,
      children: [
        Expanded(
          child: _LengthButton(
            key: const Key('foot_bounce_common'),
            label: l10n.footBounceCommonCycle,
            selected: projection.selection.render.lengthBars == null,
            onTap: () => control.setFootBounceLength(null),
          ),
        ),
        _LengthButton(
          key: const Key('foot_bounce_shorter'),
          label: '−',
          semanticLabel: l10n.footBounceShorter,
          onTap: shorter == null
              ? null
              : () => control.setFootBounceLength(shorter),
        ),
        _LengthButton(
          key: const Key('foot_bounce_longer'),
          label: '+',
          semanticLabel: l10n.footBounceLonger,
          onTap: longer == null
              ? null
              : () => control.setFootBounceLength(longer),
        ),
      ],
    );
  }
}

/// One button of the length.
class _LengthButton extends StatelessWidget {
  const new({
    required this.label,
    required this.onTap,
    this.semanticLabel,
    this.selected,
    super.key,
  });

  final String label;
  final String? semanticLabel;
  final bool? selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final palette = context.stagePalette;
    final selected = this.selected ?? false;
    return StageTap(
      semanticLabel: semanticLabel ?? label,
      selected: this.selected,
      borderRadius: 14,
      onTap: onTap,
      child: Opacity(
        opacity: onTap == null ? 0.45 : 1,
        child: Container(
          height: _BounceLine.height,
          constraints: const BoxConstraints(minWidth: 72),
          padding: const EdgeInsets.symmetric(horizontal: 18),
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
    );
  }
}
