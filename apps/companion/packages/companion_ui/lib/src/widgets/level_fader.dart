import 'dart:math' as math;

import 'package:companion_ui/src/theme/companion_look.dart';
import 'package:companion_ui/src/widgets/companion_drag.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// A level that can be grabbed anywhere, with the loop it is the level of
/// inside: once round from the bottom to the top, or from left to right.
class LevelFader extends StatelessWidget {
  /// Creates a [LevelFader].
  const new({
    required this.axis,
    required this.label,
    required this.text,
    required this.value,
    required this.color,
    required this.onChanged,
    this.textAt,
    this.muted = false,
    this.peaks,
    this.playhead,
    this.onStart,
    this.onEnd,
    this.resetValue,
    super.key,
  });

  /// Up on a wide screen, to the right on a phone.
  final Axis axis;

  /// What a screen reader calls it.
  final String label;

  /// The level as it is written.
  final String text;

  /// What another level would be written as, for a screen reader.
  final String Function(double value)? textAt;

  /// Where it is, 0 to 1.
  final double value;

  /// The colour of the track.
  final Color color;

  /// Whether the track is muted, which takes its colour away.
  final bool muted;

  /// The loudest points of the loop, 0 to 255, evenly over it. Null or empty
  /// when there is no picture of it.
  final Uint8List? peaks;

  /// Where in the loop the music is, 0 to 1, and null while it does not play.
  /// Only the lit bars are drawn again when it changes.
  final ValueListenable<double?>? playhead;

  /// A gesture begins.
  final VoidCallback? onStart;

  /// The gesture turned it to this level. Null when it cannot be turned now.
  final ValueChanged<double>? onChanged;

  /// The gesture is over.
  final VoidCallback? onEnd;

  /// What a double tap sets it to.
  final double? resetValue;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final corner = context.isWide ? context.spacing.faderCorner : 8.0;
    return CompanionDrag(
      axis: axis,
      value: value,
      label: label,
      text: text,
      textAt: textAt,
      onStart: onStart,
      onChanged: onChanged,
      onEnd: onEnd,
      resetValue: resetValue,
      radius: corner,
      isFinerBeside: true,
      builder: (context, {required held}) {
        var fill = muted ? colors.muted : color;
        if (held) fill = Color.lerp(Colors.white, fill, .76)!;
        final loop = _Loop(
          axis: axis,
          value: value,
          peaks: peaks ?? Uint8List(0),
        );
        return ClipRRect(
          borderRadius: BorderRadius.circular(corner),
          child: Stack(
            fit: StackFit.expand,
            children: [
              // On a layer of its own: the music lights the bars above it many
              // times a second, and this stays as it is.
              RepaintBoundary(
                child: CustomPaint(
                  painter: _FaderPainter(
                    loop: loop,
                    well: colors.faderWell,
                    fill: fill,
                    // What shows of the loop over its level.
                    faint: (muted ? colors.noTrack : color).withValues(
                      alpha: .28,
                    ),
                    dark: muted
                        ? const Color(0x590A0A0C)
                        : const Color(0x730A0A0C),
                    corner: corner,
                  ),
                ),
              ),
              if (playhead case final playhead? when !muted)
                RepaintBoundary(
                  child: CustomPaint(
                    painter: _LitPainter(
                      loop: loop,
                      playhead: playhead,
                      fill: fill,
                    ),
                  ),
                ),
              if (axis == Axis.vertical)
                _LevelOnFill(
                  value: value,
                  text: text,
                  ground: fill,
                  color: muted ? colors.ink : colors.onInk,
                )
              else
                _LevelAtEnd(text: text),
            ],
          ),
        );
      },
    );
  }
}

/// The level of an upright fader: it rides on the edge of the fill.
class const _LevelOnFill({
  required final double value,
  required final String text,
  required final Color ground,
  required final Color color,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    return CustomSingleChildLayout(
      delegate: _RideDelegate(value: value, under: scale(6), inset: scale(10)),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: ground,
          borderRadius: BorderRadius.circular(scale(6)),
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: scale(8), vertical: 1),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(text, style: context.type.level.copyWith(color: color)),
          ),
        ),
      ),
    );
  }
}

/// Puts the level just under the edge of the fill, and inside the fader where
/// that edge is too low or too high.
class const _RideDelegate({
  required final double value,
  required final double under,
  required final double inset,
}) extends SingleChildLayoutDelegate {
  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      constraints.loosen();

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final top = size.height * (1 - value) + under;
    final lowest = size.height - inset - childSize.height;
    return Offset(
      (size.width - childSize.width) / 2,
      math.max(inset, math.min(top, lowest)),
    );
  }

  @override
  bool shouldRelayout(_RideDelegate oldDelegate) =>
      value != oldDelegate.value ||
      under != oldDelegate.under ||
      inset != oldDelegate.inset;
}

/// The level of a fader that lies down, always at its right end.
class const _LevelAtEnd({required final String text}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerRight,
    child: Padding(
      padding: const EdgeInsets.all(6),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0xD90A0A0C),
          borderRadius: BorderRadius.circular(6),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              text,
              style: context.type.level.copyWith(
                fontSize: context.scale(14),
                color: context.colors.ink,
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// The bars of a loop inside a fader. The design keeps them the same size on
/// every screen.
@immutable
class const _Loop({
  required final Axis axis,
  required final double value,
  required final Uint8List peaks,
}) {
  bool get _up => axis == Axis.vertical;

  double get _step => _up ? 5 : 4;

  double get _thick => _up ? 3 : 2.4;

  /// Calls [draw] for each bar with its place in the loop, 0 to 1.
  void forEach(Size size, void Function(double at, Rect bar) draw) {
    if (peaks.isEmpty) return;
    final along = _up ? size.height : size.width;
    final across = _up ? size.width : size.height;
    final count = ((along - 16) / _step).floor();
    for (var i = 0; i < count; i++) {
      final at = i / count;
      final loud = math.min(1, peakAt(peaks, at) * 1.15);
      final length = math.max<double>(3, loud * (across - (_up ? 30 : 18)));
      final start = (across - length) / 2;
      draw(
        at,
        _up
            ? Rect.fromLTWH(start, along - 8 - (i + 1) * _step, length, _thick)
            : Rect.fromLTWH(8 + i * _step, start, _thick, length),
      );
    }
  }

  bool sameAs(_Loop other) =>
      axis == other.axis &&
      value == other.value &&
      identical(peaks, other.peaks);
}

/// The loudest of the [peaks] around a place, both 0 to 1.
double peakAt(Uint8List peaks, double at) {
  final last = peaks.length - 1;
  final from = (at * last).floor().clamp(0, last);
  var loudest = 0;
  for (var i = from; i <= math.min(last, from + 2); i++) {
    loudest = math.max(loudest, peaks[i]);
  }
  return loudest / 255;
}

class const _FaderPainter({
  required final _Loop loop,
  required final Color well,
  required final Color fill,
  required final Color faint,
  required final Color dark,
  required final double corner,
}) extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final level = loop.axis == Axis.vertical
        ? Rect.fromLTRB(
            0,
            size.height * (1 - loop.value),
            size.width,
            size.height,
          )
        : Rect.fromLTRB(0, 0, size.width * loop.value, size.height);
    canvas
      ..drawRect(Offset.zero & size, Paint()..color = well)
      ..drawRRect(
        RRect.fromRectAndRadius(level, Radius.circular(corner)),
        Paint()..color = fill,
      );
    final under = Paint()..color = dark;
    final over = Paint()..color = faint;
    loop.forEach(
      size,
      (at, bar) => canvas.drawRect(bar, at <= loop.value ? under : over),
    );
  }

  @override
  bool shouldRepaint(_FaderPainter oldDelegate) =>
      !loop.sameAs(oldDelegate.loop) ||
      fill != oldDelegate.fill ||
      faint != oldDelegate.faint ||
      dark != oldDelegate.dark ||
      corner != oldDelegate.corner;
}

/// The bars the music has just passed.
class _LitPainter extends CustomPainter {
  new({required this.loop, required this.playhead, required this.fill})
    : super(repaint: playhead);

  /// How much of the loop is lit behind the music.
  static const double _tail = .07;

  final _Loop loop;
  final ValueListenable<double?> playhead;
  final Color fill;

  @override
  void paint(Canvas canvas, Size size) {
    final now = playhead.value;
    if (now == null) return;
    final ground = Paint()..color = fill;
    loop.forEach(size, (at, bar) {
      final behind = (now - at) % 1;
      if (at > loop.value || behind >= _tail) return;
      canvas
        // The dark bar under it would dull the light.
        ..drawRect(bar, ground)
        ..drawRect(
          bar,
          Paint()
            ..color = Colors.white.withValues(
              alpha: .5 + .5 * (1 - behind / _tail),
            ),
        );
    });
  }

  @override
  bool shouldRepaint(_LitPainter oldDelegate) =>
      !loop.sameAs(oldDelegate.loop) ||
      playhead != oldDelegate.playhead ||
      fill != oldDelegate.fill;
}
