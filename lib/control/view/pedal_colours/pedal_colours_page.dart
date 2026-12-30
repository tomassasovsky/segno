import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:routing_graph/routing_graph.dart' show FocusableTapTarget;
import 'package:segno/common/pedal_color_display.dart';
import 'package:segno/common/press_dim.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/view/pedal_colours/pedal_page_parts.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/view/foot_stage.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// Setup › Pedal colours (`SETUP / Pedal colours`): each pedal's own colour,
/// which its card shows on the stage in every foot mode. Pick a pedal on
/// the board, then its colour; or choose a whole colour set. Each choice is
/// kept as it is tapped.
class PedalColoursPage extends StatefulWidget {
  /// Creates the [PedalColoursPage].
  const new({super.key});

  @override
  State<PedalColoursPage> createState() => _PedalColoursPageState();
}

class _PedalColoursPageState extends State<PedalColoursPage> {
  PedalButton _pedal = PedalButton.track1;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final setup = context.select<ControlCubit, PedalSetup?>(
      (cubit) =>
          cubit.state.pedalSetupUnavailable ? null : cubit.state.pedalSetup,
    );
    final colours = setup?.colours ?? const PedalColours();
    // Each tap changes the saved colours alone; a setup that failed to
    // read takes no change.
    void change(PedalColours Function(PedalColours) next) {
      if (setup == null) return;
      context.read<ControlCubit>().changePedalColours(next);
    }

    return Material(
      color: context.stagePalette.ground,
      child: DefaultTextStyle.merge(
        style: TextStyle(
          fontFamily: SurfaceTheme.displayFont,
          letterSpacing: 0,
          color: context.stagePalette.ink,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            PedalPageHeader(title: l10n.pedalColoursTitle),
            Expanded(
              child: SetupBodyFloor(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 14, 24, 18),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 12,
                    children: [
                      Expanded(
                        flex: 145,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          spacing: 12,
                          children: [
                            Expanded(
                              child: PedalPageSection(
                                title: l10n.pedalColoursPick,
                                note: l10n.pedalColoursPickNote,
                                child: Expanded(
                                  child: FittedBox(
                                    child: _PedalBoard(
                                      colours: colours,
                                      selected: _pedal,
                                      onPick: (pedal) =>
                                          setState(() => _pedal = pedal),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            IntrinsicHeight(
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                spacing: 12,
                                children: [
                                  Expanded(
                                    child: PedalPageSection(
                                      title: l10n.pedalColoursSet,
                                      note: l10n.pedalColoursSetNote,
                                      child: _SetChoices(
                                        chosen: colours.set,
                                        onChoose: (set) =>
                                            change((now) => now.withSet(set)),
                                      ),
                                    ),
                                  ),
                                  Expanded(
                                    child: PedalPageSection(
                                      title: l10n.pedalColoursWhen,
                                      child: AppText(
                                        l10n.pedalColoursWhenNote,
                                        style: TextStyle(
                                          fontSize: 21,
                                          height: 1.4,
                                          color: context.stagePalette.muted,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        flex: 100,
                        child: _PedalPanel(
                          pedal: _pedal,
                          colours: colours,
                          onColour: (colour) =>
                              change((now) => now.withColour(_pedal, colour)),
                          onDefault: () =>
                              change((now) => now.withDefault(_pedal)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// [pedal]'s short name under a swatch: `Track 4`, `Rec/Play`.
String _shortName(AppLocalizations l10n, PedalButton pedal) => switch (pedal) {
  PedalButton.track1 ||
  PedalButton.track2 ||
  PedalButton.track3 ||
  PedalButton.track4 => l10n.controlTrackSwitchName(
    pedal.index - PedalButton.track1.index + 1,
  ),
  _ => footPedalName(l10n, pedal),
};

/// The console's pedals as the board draws them, 1060 by 440: Clear and
/// Bank behind, the eight front pedals in a row, each with its colour's bar
/// above it.
class _PedalBoard extends StatelessWidget {
  const new({
    required this.colours,
    required this.selected,
    required this.onPick,
  });

  final PedalColours colours;
  final PedalButton selected;
  final ValueChanged<PedalButton> onPick;

  static const Map<PedalButton, Offset> _at = {
    PedalButton.clear: Offset(286, 50),
    PedalButton.bank: Offset(414, 50),
    PedalButton.recPlay: Offset(30, 270),
    PedalButton.stop: Offset(158, 270),
    PedalButton.undo: Offset(286, 270),
    PedalButton.mode: Offset(414, 270),
    PedalButton.track1: Offset(542, 270),
    PedalButton.track2: Offset(670, 270),
    PedalButton.track3: Offset(798, 270),
    PedalButton.track4: Offset(926, 270),
  };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SizedBox(
      width: 1060,
      height: 440,
      child: Stack(
        children: [
          Positioned(
            left: 366,
            width: 200,
            top: 214,
            child: AppText(
              l10n.pedalColoursModeNote,
              textAlign: TextAlign.center,
              maxLines: 1,
              style: TextStyle(fontSize: 16, color: context.stagePalette.dim),
            ),
          ),
          for (final MapEntry(key: pedal, value: at) in _at.entries)
            Positioned(
              left: at.dx - 6,
              top: at.dy - 26,
              width: 116,
              height: 182,
              child: _BoardPedal(
                pedal: pedal,
                colour: colours.of(pedal),
                selected: pedal == selected,
                onPick: pedal == PedalButton.mode ? null : () => onPick(pedal),
              ),
            ),
        ],
      ),
    );
  }
}

/// One pedal on the board: its colour bar, then the pedal with its name.
class _BoardPedal extends StatelessWidget {
  const new({
    required this.pedal,
    required this.colour,
    required this.selected,
    required this.onPick,
  });

  final PedalButton pedal;
  final PedalColor? colour;
  final bool selected;
  final VoidCallback? onPick;

  /// MODE's bar: the foot modes' colours, since it shows the mode.
  static LinearGradient _modes(BuildContext context) => LinearGradient(
    colors: [
      context.stagePalette.mixerMode,
      context.stagePalette.fxMode,
      context.stagePalette.customMode,
      context.stagePalette.toolMode,
    ],
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colour = this.colour;
    final body = Stack(
      children: [
        PedalBoardFace(
          label: pedalFaceLabel(pedal),
          colour: colour == null
              ? null
              : pedalColorDisplay(colour.r, colour.g, colour.b),
          gradient: _modes(context),
        ),
        if (selected)
          Positioned(
            left: 0,
            top: 20,
            width: 116,
            height: 162,
            child: DecoratedBox(
              key: Key('pedal_colours_selected_${pedal.name}'),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: context.stagePalette.focus, width: 4),
              ),
            ),
          ),
      ],
    );
    final onPick = this.onPick;
    if (onPick == null) return ExcludeSemantics(child: body);
    return PressDim(
      child: FocusableTapTarget(
        key: Key('pedal_colours_pedal_${pedal.name}'),
        semanticLabel: footPedalName(l10n, pedal),
        selected: selected,
        focusColor: context.stagePalette.focus,
        borderRadius: 16,
        onTap: onPick,
        child: body,
      ),
    );
  }
}

/// The chosen pedal: its twelve colours, a preview of its card on the
/// stage, and Back to default.
class _PedalPanel extends StatelessWidget {
  const new({
    required this.pedal,
    required this.colours,
    required this.onColour,
    required this.onDefault,
  });

  final PedalButton pedal;
  final PedalColours colours;
  final ValueChanged<PedalColor> onColour;
  final VoidCallback onDefault;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final own = colours.of(pedal);
    return PedalPageSection(
      key: const Key('pedal_colours_panel'),
      title: footPedalName(l10n, pedal),
      note: l10n.pedalColoursPedalNote,
      highlighted: true,
      child: Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 14,
          children: [
            Padding(
              padding: const EdgeInsets.only(bottom: 18),
              child: Column(
                spacing: 30,
                children: [
                  for (var row = 0; row < 2; row++)
                    SizedBox(
                      height: 72,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 14,
                        children: [
                          for (var i = row * 6; i < row * 6 + 6; i++)
                            Expanded(
                              child: PedalSwatch(
                                key: Key('pedal_colours_swatch_$i'),
                                number: i + 1,
                                colour: PedalColours.palette[i],
                                chosen: PedalColours.palette[i] == own,
                                usedBy: [
                                  for (final other in PedalColours.coloured)
                                    if (other != pedal &&
                                        colours.of(other) ==
                                            PedalColours.palette[i])
                                      _shortName(l10n, other),
                                ].firstOrNull,
                                onTap: () => onColour(PedalColours.palette[i]),
                              ),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            AppText(
              l10n.pedalColoursOnStage,
              style: const TextStyle(fontSize: 21, fontWeight: FontWeight.w700),
            ),
            Center(
              child: _StagePreview(
                pedal: pedal,
                colour: own == null
                    ? context.stagePalette.ink
                    : pedalColorDisplay(own.r, own.g, own.b),
              ),
            ),
            const Spacer(),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: PedalDefaultButton(
                key: const Key('pedal_colours_default'),
                onTap: onDefault,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// How [pedal] reads on the stage in its [colour]: a track pedal as Mute
/// mode shows it, the others by name.
class _StagePreview extends StatelessWidget {
  const new({required this.pedal, required this.colour});

  final PedalButton pedal;
  final Color colour;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final slot = pedal.index - PedalButton.track1.index;
    final track = slot >= 0 && slot < 4;
    final name = track
        ? context.select<TracksCubit, String>(
            (cubit) => l10n.displayTrackName(cubit.state.nameOf(slot), slot),
          )
        : null;
    return Container(
      key: const Key('pedal_colours_preview'),
      width: 418,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      decoration: BoxDecoration(
        color: context.stagePalette.previewTile,
        borderRadius: BorderRadius.circular(12),
      ),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 14,
          children: [
            AnimatedContainer(
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOut,
              width: 4,
              decoration: BoxDecoration(
                color: colour,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 6,
                children: [
                  AppText(
                    name == null
                        ? footPedalName(l10n, pedal)
                        : l10n.footMuteTrack(name),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 34,
                      fontWeight: FontWeight.w500,
                      letterSpacing: -0.3,
                    ),
                  ),
                  if (name != null)
                    AppText.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: l10n.pedalColoursHold,
                            style: TextStyle(color: context.stagePalette.faint),
                          ),
                          TextSpan(text: '  ${l10n.footMuteClearTrack(name)}'),
                        ],
                      ),
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 18,
                        color: context.stagePalette.dim,
                      ),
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

/// One per pedal, All white and Custom; Custom is chosen by picking a
/// colour.
class _SetChoices extends StatelessWidget {
  const new({required this.chosen, required this.onChoose});

  final PedalColourSet chosen;
  final ValueChanged<PedalColourSet> onChoose;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return IntrinsicHeight(
      child: Row(
        spacing: 10,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final set in PedalColourSet.values)
            Expanded(
              child: _SetChoice(
                key: Key('pedal_colours_set_${set.name}'),
                label: switch (set) {
                  PedalColourSet.onePerPedal =>
                    l10n.appearancePedalColoursOnePerPedal,
                  PedalColourSet.allWhite =>
                    l10n.appearancePedalColoursAllWhite,
                  PedalColourSet.custom => l10n.appearancePedalColoursCustom,
                },
                chosen: chosen == set,
                // Custom is what picking a colour makes; choosing it again
                // changes nothing.
                onTap: set == PedalColourSet.custom
                    ? null
                    : () => onChoose(set),
              ),
            ),
        ],
      ),
    );
  }
}

class _SetChoice extends StatelessWidget {
  const new({
    required this.label,
    required this.chosen,
    required this.onTap,
    super.key,
  });

  final String label;
  final bool chosen;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => PressDim(
    child: FocusableTapTarget(
      semanticLabel: label,
      selected: chosen,
      focusColor: context.stagePalette.focus,
      borderRadius: 14,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        constraints: const BoxConstraints(minHeight: 64),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: chosen
              ? context.stagePalette.optionChosen
              : context.stagePalette.sheet,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: chosen
                ? context.stagePalette.ink
                : context.stagePalette.edge,
            width: chosen ? 3 : 2,
          ),
        ),
        child: Stack(
          // The tick reaches 4 px into the padding.
          clipBehavior: Clip.none,
          children: [
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: AppText(
                label,
                maxLines: 2,
                style: const TextStyle(
                  fontSize: 23,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (chosen)
              // Level with the words, which are alone in the card.
              Positioned(
                top: 0,
                bottom: 0,
                right: -4,
                child: Center(
                  child: Container(
                    width: 30,
                    height: 30,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: context.stagePalette.ink,
                      shape: BoxShape.circle,
                    ),
                    child: SizedBox.square(
                      dimension: 20,
                      child: CustomPaint(
                        painter: PedalPageCheck(
                          colour: context.stagePalette.ground,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
  );
}
