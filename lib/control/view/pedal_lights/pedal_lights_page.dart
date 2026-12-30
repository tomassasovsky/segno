import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:routing_graph/routing_graph.dart' show FocusableTapTarget;
import 'package:segno/common/pedal_color_display.dart';
import 'package:segno/common/press_dim.dart';
import 'package:segno/control/binding/pedal_led_labels.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/view/pedal_colours/pedal_page_parts.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// Setup › Pedal lights (`SETUP / Pedal lights`): the colour of each thing a
/// pedal's light says. Pick a light, then its colour. Each choice is kept as
/// it is tapped.
class PedalLightsPage extends StatefulWidget {
  /// Creates the [PedalLightsPage].
  const new({super.key});

  @override
  State<PedalLightsPage> createState() => _PedalLightsPageState();
}

class _PedalLightsPageState extends State<PedalLightsPage> {
  PedalLight _light = PedalLight.recording;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final setup = context.select<ControlCubit, PedalSetup?>(
      (cubit) =>
          cubit.state.pedalSetupUnavailable ? null : cubit.state.pedalSetup,
    );
    final lights = setup?.leds ?? const PedalLedMap();
    // Each tap changes the saved lights alone; a setup that failed to read
    // takes no change.
    void change(PedalLedMap Function(PedalLedMap) next) {
      if (setup == null) return;
      context.read<ControlCubit>().changePedalLights(next);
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
            PedalPageHeader(title: l10n.setupPedalsLightsTitle),
            Expanded(
              child: SetupBodyFloor(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 14, 24, 18),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 12,
                    children: [
                      Expanded(
                        flex: 1108,
                        child: PedalPageSection(
                          title: l10n.pedalLightsPick,
                          note: l10n.pedalLightsPickNote,
                          child: Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              spacing: 14,
                              children: [
                                FittedBox(
                                  fit: BoxFit.scaleDown,
                                  child: _ExampleBoard(lights: lights),
                                ),
                                Column(
                                  spacing: 10,
                                  children: [
                                    for (final light in PedalLight.values)
                                      _LightRow(
                                        key: Key('pedal_lights_${light.name}'),
                                        light: light,
                                        colour: lights.of(light),
                                        chosen: light == _light,
                                        onTap: () =>
                                            setState(() => _light = light),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      Expanded(
                        flex: 752,
                        child: _LightPanel(
                          light: _light,
                          colour: lights.of(_light),
                          onColour: (colour) =>
                              change((now) => now.withColour(_light, colour)),
                          onDefault: () =>
                              change((now) => now.withDefault(_light)),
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

/// The front pedals while playing, 1060 by 240, each lit for the example
/// named under it. A picture: the rows below are what is picked.
class _ExampleBoard extends StatelessWidget {
  const new({required this.lights});

  final PedalLedMap lights;

  static const Map<PedalButton, PedalLight?> _examples = {
    PedalButton.recPlay: PedalLight.overdub,
    PedalButton.stop: null,
    PedalButton.undo: null,
    PedalButton.mode: null,
    PedalButton.track1: PedalLight.playing,
    PedalButton.track2: PedalLight.overdub,
    PedalButton.track3: PedalLight.recording,
    PedalButton.track4: PedalLight.selected,
  };

  /// From one pedal to the next.
  static const double _pitch = 128;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return ExcludeSemantics(
      child: SizedBox(
        width: 1060,
        height: 240,
        child: Stack(
          children: [
            for (final (i, MapEntry(key: pedal, value: light))
                in _examples.entries.indexed) ...[
              Positioned(
                left: 24 + i * _pitch,
                top: 4,
                child: PedalBoardFace(
                  label: pedalFaceLabel(pedal),
                  colour: switch (light) {
                    null => context.stagePalette.line,
                    final light => _displayOf(lights.of(light)),
                  },
                ),
              ),
              if (light != null)
                Positioned(
                  left: 24 + i * _pitch,
                  top: 210,
                  width: PedalBoardFace.size.width,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: AppText(
                      pedalLightLabel(l10n, light),
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 17,
                        color: context.stagePalette.muted,
                      ),
                    ),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

Color _displayOf(PedalColor colour) =>
    pedalColorDisplay(colour.r, colour.g, colour.b);

/// One light: its colour, its name and when it shows.
class _LightRow extends StatelessWidget {
  const new({
    required this.light,
    required this.colour,
    required this.chosen,
    required this.onTap,
    super.key,
  });

  final PedalLight light;
  final PedalColor colour;
  final bool chosen;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final label = pedalLightLabel(l10n, light);
    return PressDim(
      child: FocusableTapTarget(
        semanticLabel: label,
        selected: chosen,
        focusColor: context.stagePalette.focus,
        borderRadius: 14,
        onTap: onTap,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 160),
          curve: Curves.easeOut,
          height: 92,
          padding: const EdgeInsets.symmetric(horizontal: 24),
          decoration: BoxDecoration(
            color: chosen
                ? context.stagePalette.rowChosen
                : context.stagePalette.sheet,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: chosen
                  ? context.stagePalette.focus
                  : context.stagePalette.sectionEdge,
              width: 2,
            ),
          ),
          child: Row(
            spacing: 24,
            children: [
              AnimatedContainer(
                duration: const Duration(milliseconds: 160),
                curve: Curves.easeOut,
                width: 84,
                height: 14,
                decoration: BoxDecoration(
                  color: _displayOf(colour),
                  borderRadius: BorderRadius.circular(7),
                ),
              ),
              SizedBox(
                width: 180,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: AlignmentDirectional.centerStart,
                  child: AppText(
                    label,
                    maxLines: 1,
                    style: const TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              Expanded(
                child: AppText(
                  switch (light) {
                    PedalLight.recording => l10n.pedalLightsRecordingWhen,
                    PedalLight.overdub => l10n.pedalLightsOverdubWhen,
                    PedalLight.playing => l10n.pedalLightsPlayingWhen,
                    PedalLight.selected => l10n.pedalLightsSelectedWhen,
                    PedalLight.pressed => l10n.pedalLightsPressedWhen,
                  },
                  maxLines: 2,
                  style: TextStyle(
                    fontSize: 22,
                    color: context.stagePalette.muted,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The chosen light: its twelve colours and Back to default.
class _LightPanel extends StatelessWidget {
  const new({
    required this.light,
    required this.colour,
    required this.onColour,
    required this.onDefault,
  });

  final PedalLight light;
  final PedalColor colour;
  final ValueChanged<PedalColor> onColour;
  final VoidCallback onDefault;

  static const int _columns = 4;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    const palette = PedalLedMap.palette;
    return PedalPageSection(
      key: const Key('pedal_lights_panel'),
      title: pedalLightLabel(l10n, light),
      note: switch (light) {
        PedalLight.recording => l10n.pedalLightsRecordingNote,
        PedalLight.overdub => l10n.pedalLightsOverdubNote,
        PedalLight.playing => l10n.pedalLightsPlayingNote,
        PedalLight.selected => l10n.pedalLightsSelectedNote,
        PedalLight.pressed => l10n.pedalLightsPressedNote,
      },
      highlighted: true,
      child: Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
              child: Column(
                spacing: 18,
                children: [
                  for (var row = 0; row < palette.length; row += _columns)
                    SizedBox(
                      height: 96,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        spacing: 18,
                        children: [
                          for (var i = row; i < row + _columns; i++)
                            Expanded(
                              child: PedalSwatch(
                                key: Key('pedal_lights_swatch_$i'),
                                number: i + 1,
                                colour: palette[i],
                                chosen: palette[i] == colour,
                                onTap: () => onColour(palette[i]),
                              ),
                            ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
            const Spacer(),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: PedalDefaultButton(
                key: const Key('pedal_lights_default'),
                onTap: onDefault,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
