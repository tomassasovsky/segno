import 'dart:math' as math;

import 'package:audio_values/audio_values.dart';
import 'package:companion/common/level_text.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/sounds/board/board_plan.dart';
import 'package:companion/sounds/board/records_to.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// How large the parts of the speaker are. The board needs that before it can
/// run a cable to it.
class SpeakerSizes {
  /// For a board that is [boardHeight] high. The cabinet gets smaller where the
  /// rest leaves it no room. [tracks] is how many numbers an input shows, or 0.
  factory of(
    BuildContext context, {
    required double boardHeight,
    required int tracks,
  }) {
    final text = MediaQuery.textScalerOf(context);
    final type = context.type;
    double line(TextStyle style) =>
        (text.scale(style.fontSize!) * style.height!).ceilToDouble();
    final value = line(type.stepped) + 2;
    final pan = PanSlider.heightOf(context);
    final records = tracks == 0
        ? 0.0
        : RecordsTo.heightFor(tracks, caption: line(type.caption));
    final rest = value + pan + records;
    return SpeakerSizes._(
      cabinet: ((boardHeight - rest) / _ratio).clamp(
        _least,
        BoardPlan.speakerWidth,
      ),
      value: value,
      pan: pan,
      records: records,
    );
  }

  const new _({
    required this.cabinet,
    required this.value,
    required this.pan,
    required this.records,
  });

  static const double _ratio = 262 / 280;
  static const double _least = 110;

  /// The width of the cabinet.
  final double cabinet;
  final double value;
  final double pan;
  final double records;

  double get cabinetHeight => cabinet * _ratio;

  double get height => cabinetHeight + value + pan + records;
}

/// The end of the cable: how loud the chosen one is and where, and the tracks
/// that an input records to.
class const BoardSpeaker({
  required final SpeakerSizes sizes,
  required final Color color,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SizedBox(
        height: sizes.cabinetHeight + sizes.value,
        child: _Level(sizes: sizes, color: color),
      ),
      SizedBox(
        height: sizes.pan,
        child: _Pan(color: color),
      ),
      if (sizes.records > 0)
        SizedBox(
          height: sizes.records,
          child: RecordsTo(color: color),
        ),
    ],
  );
}

class const _Level({
  required final SpeakerSizes sizes,
  required final Color color,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<SoundsCubit>();
    final (name, gain, isInput) = context
        .select<SoundsCubit, (String?, double?, bool)>(
          (cubit) => (
            cubit.state.name,
            cubit.state.gain,
            cubit.state.spot?.stage == BoardStage.input,
          ),
        );
    // An input goes to 0 dB, and a track over it.
    final top = isInput ? mixerTravelFor(1) : 1.0;
    double gainAt(double value) => mixerGainAt(value * top);
    final value = gain == null
        ? 0.0
        : (mixerTravelFor(gain) / top).clamp(0.0, 1.0);
    final text = levelText(l10n, gain ?? 0);
    return CompanionDrag(
      axis: Axis.vertical,
      value: value,
      label: l10n.levelOf(name ?? ''),
      text: text,
      textAt: (value) => levelText(l10n, gainAt(value)),
      onChanged: gain == null
          ? null
          : (value) => cubit.turnLevel(gainAt(value)),
      onEnd: cubit.releaseLevel,
      resetValue: mixerTravelFor(1) / top,
      radius: context.spacing.tileCorner,
      isFinerBeside: true,
      builder: (context, {required held}) => Column(
        children: [
          CustomPaint(
            size: Size(sizes.cabinet, sizes.cabinetHeight),
            painter: _CabinetPainter(
              value: value,
              color: color,
              rail: context.colors.rail,
              dot: context.colors.ink,
            ),
          ),
          Expanded(
            child: Align(
              alignment: Alignment.bottomCenter,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  text,
                  style: context.type.stepped.copyWith(
                    color: context.colors.ink,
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

class const _Pan({required final Color color}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final cubit = context.read<SoundsCubit>();
    final (name, pan) = context.select<SoundsCubit, (String?, double?)>(
      (cubit) => (cubit.state.name, cubit.state.pan),
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: PanSlider(
        color: color,
        alignment: Alignment.center,
        label: l10n.panOf(name ?? ''),
        text: panText(l10n, pan ?? 0),
        pan: pan ?? 0,
        textAt: (pan) => panText(l10n, pan),
        onChanged: pan == null ? null : cubit.turnPan,
        onEnd: cubit.releasePan,
      ),
    );
  }
}

class const _CabinetPainter({
  required final double value,
  required final Color color,
  required final Color rail,
  required final Color dot,
}) extends CustomPainter {
  /// The value runs from half past seven to half past four.
  static const double _sweep = math.pi * 1.5;
  static const double _start = math.pi * .75;
  static const double _radius = 88;

  @override
  void paint(Canvas canvas, Size size) {
    canvas
      ..save()
      ..scale(size.width / 280);
    final box = RRect.fromRectAndRadius(
      const Rect.fromLTWH(20, 8, 240, 246),
      const Radius.circular(26),
    );
    canvas
      ..drawRRect(box, Paint()..color = const Color(0xFF1B1B21))
      ..drawRRect(
        box,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5
          ..color = const Color(0x1CFFFFFF),
      );
    // The cloth.
    for (var y = 26.0; y < 254; y += 26) {
      canvas.drawLine(
        Offset(36, y),
        Offset(244, y),
        Paint()
          ..strokeWidth = 2
          ..color = const Color(0x07FFFFFF),
      );
    }
    canvas
      ..translate(140, 128)
      ..drawCircle(Offset.zero, 72, Paint()..color = const Color(0xFF0C0C0F))
      ..drawCircle(Offset.zero, 60, Paint()..color = const Color(0xFF24242C))
      ..drawCircle(
        Offset.zero,
        60,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 3
          ..color = const Color(0xFF33333D),
      )
      ..drawCircle(Offset.zero, 24, Paint()..color = const Color(0xFF111116));
    final around = Rect.fromCircle(center: Offset.zero, radius: _radius);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 10
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(around, _start, _sweep, false, line..color = rail);
    if (value > 0) {
      canvas.drawArc(
        around,
        _start,
        _sweep * value,
        false,
        line..color = color,
      );
    }
    canvas
      ..drawCircle(
        Offset.fromDirection(_start + _sweep * value, _radius),
        13,
        Paint()..color = dot,
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_CabinetPainter oldDelegate) =>
      value != oldDelegate.value ||
      color != oldDelegate.color ||
      rail != oldDelegate.rail ||
      dot != oldDelegate.dot;
}
