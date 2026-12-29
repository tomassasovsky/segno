import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/view/edit_panel/edit_mix_tabs.dart';
import 'package:segno/looper/view/edit_panel/edit_panel_parts.dart';
import 'package:segno/looper/view/edit_panel/fx_chain_editor.dart';
import 'package:segno/looper/view/edit_panel/fx_edit_flows.dart';
import 'package:segno/theme/theme.dart';

/// The panel's ground: its [header], then its [child].
///
/// Over the stage it is lifted by a shadow; [docked] in the Sound page it is
/// part of the page.
class EditPanelFrame extends StatelessWidget {
  /// Creates an [EditPanelFrame].
  const new({
    required this.header,
    required this.child,
    this.docked = false,
    super.key,
  });

  /// The title, the tabs and any close button.
  final List<Widget> header;

  /// The body.
  final Widget child;

  /// Whether it is part of a page rather than over the stage.
  final bool docked;

  @override
  Widget build(BuildContext context) => Container(
    key: const Key('edit_panel'),
    padding: EdgeInsets.fromLTRB(24, docked ? 18 : 20, 24, 20),
    decoration: BoxDecoration(
      color: context.stagePalette.panel,
      borderRadius: const BorderRadius.only(
        topLeft: Radius.circular(20),
        topRight: Radius.circular(20),
        bottomLeft: Radius.circular(14),
        bottomRight: Radius.circular(14),
      ),
      border: Border.all(color: context.stagePalette.edge, width: 2),
      boxShadow: [
        if (!docked)
          BoxShadow(
            color: context.stagePalette.panelShadow,
            offset: const Offset(0, -20),
            blurRadius: 60,
          ),
      ],
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: [
        SizedBox(
          height: docked ? 60 : 64,
          child: Row(spacing: 16, children: header),
        ),
        Expanded(child: child),
      ],
    ),
  );
}

/// The edit panel (SEG-240): what it edits, its tabs, then the tab's body. The
/// stage slides it up over the loops.
class EditPanel extends StatelessWidget {
  /// Creates an [EditPanel].
  const new({required this.destination, this.onClose, this.onMenu, super.key});

  /// What the panel edits.
  final FxDestination destination;

  /// Closes the panel; null in the Sound page, where it stays open.
  final VoidCallback? onClose;

  /// Told whether a menu is open in the chain ([FxChainEditor.onMenu]) or a
  /// `?` bubble in the Mix tab ([InputMixTab.onMenu]).
  final ValueChanged<bool>? onMenu;

  /// The panel's height over the stage.
  static const double height = 640;

  /// Its gap to the screen's left, right and bottom edges, over the stage.
  static const double inset = 24;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tab = context.select<StageEditCubit, StageEditTab>(
      (c) => c.state.tab,
    );
    // The tracks together only have effects.
    final shown = destination.isAllTracks ? StageEditTab.effects : tab;
    return EditPanelFrame(
      docked: onClose == null,
      header: [
        Expanded(
          child: Row(
            spacing: 40,
            children: [
              Flexible(child: _PanelTitle(destination: destination)),
              if (!destination.isAllTracks)
                EditPanelTabs<StageEditTab>(
                  tabs: [
                    (StageEditTab.effects, l10n.soundEffects),
                    (StageEditTab.mix, l10n.editPanelMix),
                  ],
                  value: shown,
                  onChanged: context.read<StageEditCubit>().showTab,
                ),
            ],
          ),
        ),
        if (onClose case final onClose?) EditPanelCloseButton(onTap: onClose),
      ],
      child: switch (shown) {
        StageEditTab.effects => FxChainEditor(
          key: ValueKey(('fx_chain', destination)),
          destination: destination,
          onMenu: onMenu,
        ),
        StageEditTab.mix => switch (destination.kind) {
          FxDestinationKind.recordedTrack => TrackMixTab(
            key: ValueKey(('mix', destination.kind, destination.index)),
            channel: destination.index,
          ),
          FxDestinationKind.liveInput => InputMixTab(
            key: ValueKey(('mix', destination.kind, destination.index)),
            input: destination.index,
            onMenu: onMenu,
          ),
          FxDestinationKind.output => OutputMixTab(
            key: ValueKey(('mix', destination.kind, destination.index)),
            bus: destination.index,
          ),
        },
      },
    );
  }
}

/// A panel's title: a coloured state bar for a track, the name, and a word
/// after it (a track's state, an input's or output's jacks).
class EditPanelTitle extends StatelessWidget {
  /// Creates an [EditPanelTitle].
  const new({
    required this.name,
    required this.word,
    this.wordColor,
    this.bar,
    super.key,
  });

  /// The name.
  final String name;

  /// What follows it.
  final String word;

  /// The word's colour when it is a state; null for a quiet caption.
  final Color? wordColor;

  /// The bar before the name, or null for none.
  final Color? bar;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    spacing: 16,
    children: [
      if (bar case final bar?)
        Container(
          width: 6,
          height: 40,
          decoration: BoxDecoration(
            color: bar,
            borderRadius: BorderRadius.circular(3),
          ),
        ),
      Flexible(
        child: FitText(
          name,
          style: TextStyle(
            color: context.stagePalette.ink,
            fontSize: 36,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      AppText(
        word,
        maxLines: 1,
        style: TextStyle(
          color: wordColor ?? context.stagePalette.muted,
          fontSize: 22,
          fontWeight: wordColor == null ? FontWeight.w400 : FontWeight.w700,
        ),
      ),
    ],
  );
}

/// What a source or an output is on the interface: `In 1`, `In 3–4`,
/// `Instrument` or `Out 1–2`.
String soundJacksText(
  AppLocalizations l10n,
  FxDestination destination, {
  required bool paired,
  required int outputChannels,
}) {
  final index = destination.index;
  if (destination.kind == FxDestinationKind.output) {
    return 2 * index + 1 < outputChannels
        ? l10n.soundOutputPair(2 * index + 1, 2 * index + 2)
        : l10n.soundOutputOne(2 * index + 1);
  }
  if (index >= kInstrumentSourceBase) return l10n.routingInstrumentLabel;
  return paired
      ? l10n.soundInputPair(index + 1, index + 2)
      : l10n.soundInputOne(index + 1);
}

class _PanelTitle extends StatelessWidget {
  const new({required this.destination});

  final FxDestination destination;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final name = watchFxPanelName(context, destination);
    final index = destination.index;
    if (destination.isAllTracks) {
      return EditPanelTitle(
        name: name,
        word: l10n.fxAllTracksCaption,
        bar: context.stagePalette.soft,
      );
    }
    if (destination.kind == FxDestinationKind.recordedTrack) {
      final (state, muted) = context.select<LooperBloc, (TrackState?, bool)>((
        b,
      ) {
        final track = b.state.tracks
            .where((t) => t.channel == index)
            .firstOrNull;
        return (track?.state, track?.muted ?? false);
      });
      final (word, color) = _stateWord(
        context.stagePalette,
        l10n,
        state,
        muted: muted,
      );
      return EditPanelTitle(
        name: name,
        word: word,
        wordColor: color,
        bar: color,
      );
    }
    final (paired, outputs) = context.select<LooperBloc, (bool, int)>(
      (b) =>
          (b.state.inputSetup.isPairLeft(index), b.state.status.outputChannels),
    );
    return EditPanelTitle(
      name: name,
      word: soundJacksText(
        l10n,
        destination,
        paired: paired,
        outputChannels: outputs,
      ),
    );
  }

  /// A track's state as the header says it, and its colour.
  static (String, Color) _stateWord(
    StagePalette stagePalette,
    AppLocalizations l10n,
    TrackState? state, {
    required bool muted,
  }) {
    if (muted) return (l10n.editPanelStateMuted, stagePalette.mutedState);
    return switch (state) {
      TrackState.recording => (
        l10n.editPanelStateRecording,
        stagePalette.record,
      ),
      TrackState.overdubbing => (
        l10n.editPanelStateOverdub,
        stagePalette.amber,
      ),
      TrackState.playing => (l10n.editPanelStatePlaying, stagePalette.green),
      TrackState.stopped => (l10n.editPanelStateStopped, stagePalette.dim),
      TrackState.empty ||
      null => (l10n.editPanelStateEmpty, stagePalette.faintText),
    };
  }
}
