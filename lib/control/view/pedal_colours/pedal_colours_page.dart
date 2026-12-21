import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:routing_graph/routing_graph.dart' show FocusableTapTarget;
import 'package:segno/common/press_dim.dart';
import 'package:segno/control/control.dart';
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
      color: StagePalette.ground,
      child: DefaultTextStyle.merge(
        style: const TextStyle(
          fontFamily: SurfaceTheme.displayFont,
          color: StagePalette.ink,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const _Header(),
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
                              child: _Section(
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
                                    child: _Section(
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
                                    child: _Section(
                                      title: l10n.pedalColoursWhen,
                                      child: AppText(
                                        l10n.pedalColoursWhenNote,
                                        style: const TextStyle(
                                          fontSize: 21,
                                          height: 1.4,
                                          color: StagePalette.muted,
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

Color _colourOf(PedalColor colour) =>
    Color.fromARGB(255, colour.r, colour.g, colour.b);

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

class _Header extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Container(
      height: 112,
      padding: const EdgeInsetsDirectional.only(start: 10, end: 24),
      decoration: const BoxDecoration(
        border: Border(
          bottom: BorderSide(color: StagePalette.sectionEdge, width: 2),
        ),
      ),
      child: Row(
        spacing: 10,
        children: [
          PressDim(
            child: FocusableTapTarget(
              key: const Key('pedal_colours_back'),
              semanticLabel: l10n.pedalColoursBack,
              focusColor: StagePalette.focus,
              onTap: () => Navigator.maybePop(context),
              child: const SizedBox.square(
                dimension: 64,
                child: Center(
                  child: SizedBox.square(
                    dimension: 32,
                    child: CustomPaint(painter: _BackChevron()),
                  ),
                ),
              ),
            ),
          ),
          AppText(
            l10n.pedalColoursTitle,
            maxLines: 1,
            style: const TextStyle(fontSize: 36, fontWeight: FontWeight.w800),
          ),
        ],
      ),
    );
  }
}

class _BackChevron extends CustomPainter {
  const new();

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..scale(size.width / 24, size.height / 24)
      ..drawPath(
        Path()
          ..moveTo(15, 5)
          ..lineTo(8, 12)
          ..lineTo(15, 19),
        Paint()
          ..color = StagePalette.ink
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2.6
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
  }

  @override
  bool shouldRepaint(_BackChevron oldDelegate) => false;
}

/// One of the page's cards: a title, a note, then [child].
class _Section extends StatelessWidget {
  const new({
    required this.title,
    required this.child,
    this.note,
    this.highlighted = false,
    super.key,
  });

  final String title;
  final String? note;
  final Widget child;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final note = this.note;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
      decoration: BoxDecoration(
        color: StagePalette.well,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: highlighted ? StagePalette.focus : StagePalette.sectionEdge,
          width: highlighted ? 3 : 2,
        ),
        boxShadow: highlighted
            ? [
                BoxShadow(
                  color: StagePalette.focus.withValues(alpha: 0.25),
                  spreadRadius: 3,
                ),
              ]
            : null,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 14,
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 4,
            children: [
              AppText(
                title,
                style: const TextStyle(
                  fontSize: 26,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (note != null)
                AppText(
                  note,
                  style: const TextStyle(
                    fontSize: 19,
                    height: 1.3,
                    color: StagePalette.muted,
                  ),
                ),
            ],
          ),
          child,
        ],
      ),
    );
  }
}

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
              style: const TextStyle(fontSize: 16, color: StagePalette.dim),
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
  static const LinearGradient _modes = LinearGradient(
    colors: [
      StagePalette.mixerMode,
      StagePalette.fxMode,
      StagePalette.customMode,
      StagePalette.toolMode,
    ],
  );

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final colour = this.colour;
    final label = switch (pedal) {
      PedalButton.track1 ||
      PedalButton.track2 ||
      PedalButton.track3 ||
      PedalButton.track4 => '${pedal.index - PedalButton.track1.index + 1}',
      _ => footPedalName(l10n, pedal).toUpperCase(),
    };
    final body = Stack(
      children: [
        Positioned(
          left: 28,
          top: 0,
          width: 60,
          height: 10,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: colour == null ? null : _colourOf(colour),
              gradient: colour == null ? _modes : null,
              borderRadius: BorderRadius.circular(5),
            ),
          ),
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
                border: Border.all(color: StagePalette.focus, width: 4),
              ),
            ),
          ),
        Positioned(
          left: 6,
          top: 26,
          width: 104,
          height: 150,
          child: Container(
            alignment: Alignment.topCenter,
            padding: const EdgeInsets.only(top: 10),
            decoration: BoxDecoration(
              color: StagePalette.tile,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: StagePalette.tickOn, width: 2),
            ),
            child: Container(
              width: 80,
              height: 34,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: StagePalette.previewTile,
                borderRadius: BorderRadius.circular(6),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: AppText(
                  label,
                  maxLines: 1,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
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
        focusColor: StagePalette.focus,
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
    return _Section(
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
                              child: _Swatch(
                                index: i,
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
                colour: own == null ? StagePalette.ink : _colourOf(own),
              ),
            ),
            const Spacer(),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: PressDim(
                child: FocusableTapTarget(
                  key: const Key('pedal_colours_default'),
                  semanticLabel: l10n.pedalColoursDefault,
                  focusColor: StagePalette.focus,
                  borderRadius: 12,
                  onTap: onDefault,
                  child: Container(
                    height: 64,
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: StagePalette.edge, width: 2),
                    ),
                    child: Center(
                      widthFactor: 1,
                      child: AppText(
                        l10n.pedalColoursDefault,
                        maxLines: 1,
                        style: const TextStyle(
                          fontSize: 23,
                          fontWeight: FontWeight.w700,
                          color: StagePalette.soft,
                        ),
                      ),
                    ),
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

/// One of the twelve colours, ringed and checked when it is the pedal's,
/// with the name of another pedal that already uses it underneath.
class _Swatch extends StatelessWidget {
  const new({
    required this.index,
    required this.colour,
    required this.chosen,
    required this.usedBy,
    required this.onTap,
  });

  final int index;
  final PedalColor colour;
  final bool chosen;
  final String? usedBy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final usedBy = this.usedBy;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: PressDim(
            child: FocusableTapTarget(
              key: Key('pedal_colours_swatch_$index'),
              semanticLabel: context.l10n.a11yPedalColourSwatch(index + 1),
              selected: chosen,
              focusColor: StagePalette.focus,
              borderRadius: 14,
              onTap: onTap,
              child: Container(
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: _colourOf(colour),
                  borderRadius: BorderRadius.circular(14),
                  boxShadow: chosen
                      ? const [
                          BoxShadow(
                            color: StagePalette.ground,
                            spreadRadius: 4,
                          ),
                          BoxShadow(color: StagePalette.ink, spreadRadius: 7),
                        ]
                      : null,
                ),
                child: chosen
                    ? const SizedBox.square(
                        dimension: 20,
                        child: CustomPaint(
                          painter: _Check(colour: StagePalette.ground),
                        ),
                      )
                    : null,
              ),
            ),
          ),
        ),
        if (usedBy != null)
          Positioned(
            left: 0,
            right: 0,
            bottom: -26,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: AppText(
                usedBy,
                maxLines: 1,
                style: const TextStyle(fontSize: 16, color: StagePalette.dim),
              ),
            ),
          ),
      ],
    );
  }
}

/// The board's check, `M5 12l5 5 9-10`, 3 wide.
class _Check extends CustomPainter {
  const new({required this.colour});

  final Color colour;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..scale(size.width / 24, size.height / 24)
      ..drawPath(
        Path()
          ..moveTo(5, 12)
          ..lineTo(10, 17)
          ..lineTo(19, 7),
        Paint()
          ..color = colour
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round,
      );
  }

  @override
  bool shouldRepaint(_Check oldDelegate) => oldDelegate.colour != colour;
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
        color: StagePalette.previewTile,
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
                            style: const TextStyle(color: StagePalette.faint),
                          ),
                          TextSpan(text: '  ${l10n.footMuteClearTrack(name)}'),
                        ],
                      ),
                      maxLines: 1,
                      style: const TextStyle(
                        fontSize: 18,
                        color: StagePalette.dim,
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
      focusColor: StagePalette.focus,
      borderRadius: 14,
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        constraints: const BoxConstraints(minHeight: 64),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: chosen ? StagePalette.optionChosen : StagePalette.sheet,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: chosen ? StagePalette.ink : StagePalette.edge,
            width: chosen ? 3 : 2,
          ),
        ),
        child: Stack(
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
              Positioned(
                top: 2,
                right: -4,
                child: Container(
                  width: 30,
                  height: 30,
                  alignment: Alignment.center,
                  decoration: const BoxDecoration(
                    color: StagePalette.ink,
                    shape: BoxShape.circle,
                  ),
                  child: const SizedBox.square(
                    dimension: 20,
                    child: CustomPaint(
                      painter: _Check(colour: StagePalette.ground),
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
