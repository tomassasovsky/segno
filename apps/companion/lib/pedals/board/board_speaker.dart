import 'package:audio_values/audio_values.dart';
import 'package:companion/common/level_text.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/pedals/board/board_plan.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:material_ui/material_ui.dart';

/// How large the parts of the speaker are. The board needs that before it can
/// run a cable to it.
class SpeakerSizes {
  /// For a board that is [boardHeight] high, with something [below] that high
  /// under the speaker. The cabinet gets smaller where the rest leaves it no
  /// room. Without [hasControls] it is a [StillSpeaker].
  factory of(
    BuildContext context, {
    required double boardHeight,
    double below = 0,
    bool hasControls = true,
  }) {
    final value = hasControls
        ? lineOf(context, context.type.sliderValue) + 2
        : 0.0;
    final pan = hasControls ? PanSlider.heightOf(context) : 0.0;
    return SpeakerSizes._(
      cabinet: ((boardHeight - value - pan - below) / _ratio).clamp(
        _least,
        BoardPlan.speakerWidth,
      ),
      value: value,
      pan: pan,
      below: below,
    );
  }

  const new _({
    required this.cabinet,
    required this.value,
    required this.pan,
    required this.below,
  });

  static const double _ratio = 262 / 280;
  static const double _least = 110;

  /// The height of a line of text in [style].
  static double lineOf(BuildContext context, TextStyle style) =>
      (MediaQuery.textScalerOf(context).scale(style.fontSize!) * style.height!)
          .ceilToDouble();

  /// The width of the cabinet.
  final double cabinet;
  final double value;
  final double pan;
  final double below;

  double get cabinetHeight => cabinet * _ratio;

  double get height => cabinetHeight + value + pan + below;
}

/// The end of the cable: how loud what is on the board is, and where. Its owner
/// makes each part, so that one that turns redraws alone.
class const BoardSpeaker({
  required final SpeakerSizes sizes,

  /// A [SpeakerLevel].
  required final Widget level,

  /// A [SpeakerPan].
  required final Widget pan,

  /// As high as the sizes say.
  final Widget? below,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SizedBox(height: sizes.cabinetHeight + sizes.value, child: level),
      SizedBox(height: sizes.pan, child: pan),
      if (below case final below?) SizedBox(height: sizes.below, child: below),
    ],
  );
}

/// The end of a cable with nothing to turn.
class const StillSpeaker({
  required final SpeakerSizes sizes,
  required final Color color,

  /// As high as the sizes say.
  required final Widget below,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SizedBox(
        height: sizes.cabinetHeight,
        child: Opacity(
          opacity: .35,
          child: Center(
            child: SliderLife(
              value: 0,
              held: false,
              builder: (context, motion) =>
                  _Cabinet(sizes: sizes, color: color, motion: motion),
            ),
          ),
        ),
      ),
      SizedBox(height: sizes.below, child: below),
    ],
  );
}

/// The cone: how loud it is.
class const SpeakerLevel({
  required final SpeakerSizes sizes,
  required final Color color,

  /// Whose board it is, for a screen reader.
  required final String name,

  /// A linear gain. Null while nobody knows it, and then it does not turn.
  required final double? gain,

  /// Whether it goes over 0 dB.
  required final bool hasBoost,

  /// What is heard of it, or null.
  required final LoopSound? sound,
  required final ValueChanged<double> onChanged,
  required final VoidCallback onEnd,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final SpeakerLevel(:gain) = this;
    final top = hasBoost ? 1.0 : mixerTravelFor(1);
    double gainAt(double value) => mixerGainAt(value * top);
    final value = gain == null
        ? 0.0
        : (mixerTravelFor(gain) / top).clamp(0.0, 1.0);
    final text = levelText(l10n, gain ?? 0);
    return CompanionDrag(
      axis: Axis.vertical,
      value: value,
      label: l10n.levelOf(name),
      text: text,
      textAt: (value) => levelText(l10n, gainAt(value)),
      onChanged: gain == null ? null : (value) => onChanged(gainAt(value)),
      onEnd: onEnd,
      resetValue: mixerTravelFor(1) / top,
      radius: context.spacing.tileCorner,
      isFinerBeside: true,
      builder: (context, {required held}) => SliderLife(
        value: value,
        held: held,
        loop: sound,
        isLevel: true,
        builder: (context, motion) => Column(
          children: [
            _Cabinet(sizes: sizes, color: color, motion: motion),
            Expanded(
              child: SliderValue(
                motion: motion,
                text: text,
                style: context.type.sliderValue,
                alignment: Alignment.center,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Where it is, from left to right.
class const SpeakerPan({
  required final Color color,

  /// Whose board it is, for a screen reader.
  required final String name,

  /// From -1 (left) to 1 (right). Null while nobody knows it, and then it does
  /// not turn.
  required final double? pan,

  /// What is heard of it, or null.
  required final LoopSound? sound,
  required final ValueChanged<double> onChanged,
  required final VoidCallback onEnd,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: PanSlider(
        color: color,
        loop: sound,
        alignment: Alignment.center,
        label: l10n.panOf(name),
        text: panText(l10n, pan ?? 0),
        pan: pan ?? 0,
        textAt: (pan) => panText(l10n, pan),
        onChanged: pan == null ? null : onChanged,
        onEnd: onEnd,
      ),
    );
  }
}

/// The speaker with the ring of its level around the cone.
class const _Cabinet({
  required final SpeakerSizes sizes,
  required final Color color,
  required final SliderMotion motion,
}) extends StatelessWidget {
  /// The ring around the cone, and how thick it is, against the cabinet.
  static const double _ring = 200 / 280;
  static const double _thickness = 20 / 280;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: sizes.cabinet,
    height: sizes.cabinetHeight,
    child: CustomPaint(
      painter: const _CabinetPainter(),
      child: Align(
        alignment: const Alignment(0, -3 / 31),
        child: SizedBox.square(
          dimension: sizes.cabinet * _ring,
          child: SliderDial(
            motion: motion,
            color: color,
            thickness: sizes.cabinet * _thickness,
          ),
        ),
      ),
    ),
  );
}

class const _CabinetPainter() extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..save()
      ..scale(size.width / 280);
    final box = RRect.fromRectAndRadius(
      const Rect.fromLTWH(20, 8, 240, 246),
      const Radius.circular(12),
    );
    canvas
      ..drawRRect(box, Paint()..color = const Color(0xFF0D0D10))
      ..drawRRect(
        box,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = const Color(0xFF26262C),
      )
      ..translate(140, 128)
      ..drawCircle(Offset.zero, 60, Paint()..color = const Color(0xFF1A1A20))
      ..drawCircle(Offset.zero, 24, Paint()..color = const Color(0xFF0B0B0E))
      ..restore();
  }

  @override
  bool shouldRepaint(_CabinetPainter oldDelegate) => false;
}
