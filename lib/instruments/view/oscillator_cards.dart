import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/instruments/cubit/device_editor_cubit.dart';
import 'package:segno/instruments/view/device_editor_layout.dart';
import 'package:segno/instruments/view/editor_controls.dart';
import 'package:segno/instruments/view/editor_sections.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

/// The waves an oscillator's icons can draw, by option key.
const editorWaveShapes = {
  'sine',
  'triangle',
  'saw',
  'square',
  'rectangle',
  'pulse',
  'saturated',
  'sharkTooth',
  'noise',
};

/// The option keys of [control] when every one is a wave
/// [editorWaveShapes] draws, else null: its options are matched by name.
List<String>? editorWavesOf(EditorControl control, AppLocalizations l10n) {
  if (control.kind != EditorControlKind.picker &&
      control.kind != EditorControlKind.selector) {
    return null;
  }
  final names = {
    for (final key in editorWaveShapes) l10n.deviceEditorOption(key): key,
  };
  final keys = <String>[];
  for (final option in control.options(l10n)) {
    final key = names[option];
    if (key == null) return null;
    keys.add(key);
  }
  return keys.isEmpty ? null : keys;
}

/// An oscillators tab as cards (InstrOsc): a card for each oscillator,
/// side by side, its name and On switch on top, its wave as icons, then its
/// controls as rows. A section with no wave and two controls or fewer (the
/// noise) is a narrow card of tiles. Four wide cards or more scroll across.
class EditorOscillatorCards extends StatelessWidget {
  /// Creates an [EditorOscillatorCards].
  const new({
    required this.layout,
    required this.sections,
    required this.state,
    super.key,
  });

  /// The device's layout.
  final DeviceEditorLayout layout;

  /// The tab's sections, one card each.
  final List<EditorSection> sections;

  /// What the controls show.
  final DeviceEditorState state;

  /// A wide card's width when the cards scroll across.
  static const double scrolledWidth = 560;

  /// A narrow card's width.
  static const double narrowWidth = 300;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cards = <_CardParts>[];
    for (final section in sections) {
      final card = _CardParts.of(section, l10n);
      // A section with no switch and no wave (an oscillator's effect, its
      // pitch) goes on in the card above, under its caption.
      if (card.on == null && card.wave == null && cards.isNotEmpty) {
        cards.add(cards.removeLast().folding(section));
      } else {
        cards.add(card);
      }
    }
    final wide = cards.where((c) => !c.narrow).length;
    final scrolls = wide > 3;
    final children = [
      for (final card in cards)
        if (card.narrow)
          SizedBox(
            width: narrowWidth,
            child: _OscillatorCard(layout: layout, card: card, state: state),
          )
        else if (scrolls)
          SizedBox(
            width: scrolledWidth,
            child: _OscillatorCard(layout: layout, card: card, state: state),
          )
        else
          Expanded(
            child: _OscillatorCard(layout: layout, card: card, state: state),
          ),
    ];
    final row = Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 16,
      children: children,
    );
    return scrolls
        ? SingleChildScrollView(scrollDirection: Axis.horizontal, child: row)
        : row;
  }
}

/// A section split into a card's parts: its switch, its wave, the rest.
class _CardParts {
  const new({
    required this.section,
    required this.on,
    required this.wave,
    required this.waves,
    required this.rest,
  });

  factory of(EditorSection section, AppLocalizations l10n) {
    final on = section.controls
        .where((c) => c.kind == EditorControlKind.check)
        .firstOrNull;
    EditorControl? wave;
    List<String>? waves;
    for (final control in section.controls) {
      if (editorWavesOf(control, l10n) case final keys?) {
        wave = control;
        waves = keys;
        break;
      }
    }
    return _CardParts(
      section: section,
      on: on,
      wave: wave,
      waves: waves ?? const [],
      rest: [
        for (final control in section.controls)
          if (control != on && control != wave)
            (control: control, section: section.label, captioned: false),
      ],
    );
  }

  /// This card with [section]'s controls after its own, under its name.
  _CardParts folding(EditorSection section) => _CardParts(
    section: this.section,
    on: on,
    wave: wave,
    waves: waves,
    rest: [
      ...rest,
      for (final (index, control) in section.controls.indexed)
        (control: control, section: section.label, captioned: index == 0),
    ],
  );

  final EditorSection section;
  final EditorControl? on;
  final EditorControl? wave;
  final List<String> waves;

  /// The rows under the switch and the wave, with the section each comes
  /// from; a folded section's first row is captioned with its name.
  final List<({EditorControl control, String section, bool captioned})> rest;

  /// A card of tiles 300 wide (the board's Noise).
  bool get narrow =>
      wave == null && rest.length <= 2 && rest.every((r) => !r.captioned);
}

class _OscillatorCard extends StatelessWidget {
  const new({required this.layout, required this.card, required this.state});

  final DeviceEditorLayout layout;
  final _CardParts card;
  final DeviceEditorState state;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final section = card.section;
    final on = card.on;
    final onParameter = on == null ? null : state.parameter(on.parameter);
    final wave = card.wave;
    final waveParameter = wave == null ? null : state.parameter(wave.parameter);
    return Container(
      key: Key('editor_osc_card_${section.label}'),
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: context.stagePalette.detail,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: context.stagePalette.detailEdge, width: 2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          SizedBox(
            height: 36,
            child: Row(
              spacing: 14,
              children: [
                Expanded(
                  child: BoardText(
                    section.label.isEmpty
                        ? l10n.deviceEditorTab('oscillators')
                        : l10n.deviceEditorRow(section.label),
                    size: 26,
                    weight: FontWeight.w800,
                  ),
                ),
                if (on != null && onParameter != null)
                  _CardSwitch(
                    control: on,
                    value: state.valueOf(onParameter) >= 0.5,
                  ),
              ],
            ),
          ),
          if (wave != null && waveParameter != null)
            _WaveIcons(
              control: wave,
              waves: card.waves,
              selected: state.valueOf(waveParameter).round(),
            ),
          Expanded(
            child: EditorScroll(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 12,
                children: [
                  for (final (:control, section: from, :captioned) in card.rest)
                    if (state.parameter(control.parameter)
                        case final parameter?) ...[
                      if (captioned)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: EditorCaption(l10n.deviceEditorRow(from)),
                        ),
                      // A selector that is not a wave is the switch it is
                      // on the other tabs, tapped to change.
                      if (control.kind == EditorControlKind.selector)
                        Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: EditorSegment(
                            key: Key('editor_control_${control.parameter}'),
                            layout: layout,
                            control: control,
                            value: state.valueOf(parameter),
                          ),
                        )
                      else
                        SizedBox(
                          height: card.narrow
                              ? EditorSections.tileHeight - 20
                              : _rowHeight,
                          child: EditorTile(
                            key: Key('editor_control_${control.parameter}'),
                            layout: layout,
                            control: control,
                            parameter: parameter,
                            value: state.valueOf(parameter),
                            section: from,
                            look: card.narrow
                                ? EditorTileLook.tile
                                : EditorTileLook.row,
                          ),
                        ),
                    ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  static const double _rowHeight = 76;
}

/// A card's On switch: "On" or "Off" before a 64 × 36 switch, sky when on.
class _CardSwitch extends StatelessWidget {
  const new({required this.control, required this.value});

  final EditorControl control;
  final bool value;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 160);
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: 14,
      children: [
        BoardText(
          value ? l10n.toggleOn : l10n.toggleOff,
          size: 20,
          color: context.stagePalette.muted,
        ),
        BoardTappable(
          key: Key('editor_control_${control.parameter}'),
          semanticLabel: l10n.deviceEditorControl(control.label),
          selected: value,
          radius: 18,
          onTap: () => unawaited(
            context.read<DeviceEditorCubit>().commit(
              control.parameter,
              value ? 0 : 1,
            ),
          ),
          builder: (context, pressed) => AnimatedContainer(
            duration: duration,
            curve: Curves.easeOut,
            width: 64,
            height: 36,
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: value
                  ? context.stagePalette.accent
                  : context.stagePalette.toggleOff,
              borderRadius: BorderRadius.circular(18),
            ),
            child: AnimatedAlign(
              duration: duration,
              curve: Curves.easeOut,
              alignment: value ? Alignment.centerRight : Alignment.centerLeft,
              child: SizedBox.square(
                dimension: 30,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: context.stagePalette.ink,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// An oscillator's wave as icons, the picked one white (InstrOsc).
class _WaveIcons extends StatelessWidget {
  const new({
    required this.control,
    required this.waves,
    required this.selected,
  });

  final EditorControl control;
  final List<String> waves;
  final int selected;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return SizedBox(
      height: 64,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 8,
        children: [
          for (final (index, wave) in waves.indexed)
            Expanded(
              child: BoardTappable(
                key: Key('editor_wave_${control.parameter}_$wave'),
                semanticLabel: l10n.deviceEditorOption(wave),
                selected: index == selected,
                radius: 10,
                onTap: () {
                  EditorEncoderScope.read(context).flush();
                  unawaited(
                    context.read<DeviceEditorCubit>().commit(
                      control.parameter,
                      index.toDouble(),
                    ),
                  );
                },
                builder: (context, pressed) => AnimatedContainer(
                  duration: boardPressEase(pressed),
                  curve: Curves.easeOut,
                  decoration: BoxDecoration(
                    color: index == selected
                        ? context.stagePalette.ink
                        : pressed
                        ? context.stagePalette.buttonPressed
                        : context.stagePalette.buttonPressed.withValues(
                            alpha: 0,
                          ),
                    borderRadius: BorderRadius.circular(10),
                    border: index == selected
                        ? null
                        : Border.all(
                            color: context.stagePalette.toggleOff,
                            width: 2,
                          ),
                  ),
                  child: Center(
                    child: TweenAnimationBuilder<Color?>(
                      tween: ColorTween(
                        end: index == selected
                            ? context.stagePalette.band
                            : context.stagePalette.muted,
                      ),
                      duration: boardPressEase(pressed),
                      curve: Curves.easeOut,
                      builder: (context, color, _) => SizedBox(
                        width: 56,
                        height: 30,
                        child: CustomPaint(painter: _WavePainter(wave, color!)),
                      ),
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

/// Two cycles of [wave], as the board's icons draw them: 52 wide, 24 high,
/// a 2.6 px line.
class _WavePainter extends CustomPainter {
  const new(this.wave, this.color);

  final String wave;
  final Color color;

  /// [wave] at [phase] (0 to 1); noise takes its step [i] instead, the
  /// same jagged line every time.
  static double _at(String wave, double phase, int i) => switch (wave) {
    'noise' => (math.sin(i * 12.9898) * 43758.5453) % 1 * 2 - 1,
    'sine' => math.sin(2 * math.pi * phase),
    'saw' => 1 - 2 * phase,
    'square' || 'rectangle' => phase < 0.5 ? 1 : -1,
    'triangle' => 1 - 4 * (phase - 0.5).abs(),
    'pulse' => phase < 0.25 ? 1 : -1,
    'saturated' => _tanh(3 * math.sin(2 * math.pi * phase)) / _tanh(3),
    // A slow curved rise, then a quick fall.
    'sharkTooth' =>
      phase < 0.8
          ? math.sin(math.pi * (phase / 0.8 - 0.5))
          : 1 - 2 * (phase - 0.8) / 0.2,
    _ => 0,
  };

  static double _tanh(double x) {
    final e = math.exp(2 * x);
    return (e - 1) / (e + 1);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final steps = wave == 'noise' ? 26 : 80;
    final path = Path();
    for (var i = 0; i <= steps; i++) {
      final t = i / steps;
      final x = 2 + t * (size.width - 4);
      final y = size.height / 2 - _at(wave, (t * 2) % 1, i) * 12;
      i == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_WavePainter old) =>
      old.wave != wave || old.color != color;
}
