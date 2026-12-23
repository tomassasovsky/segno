import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/theme/theme.dart';

/// Masks [child] to transparent at the two ends of [axis]: [start] and [end]
/// are each fade's strength, 0 (none) to 1 (gone at the edge).
///
/// Only what is inside its box is masked: a lifted block or a focused tile's
/// glow still shows past it. With no fade at either end [child] is drawn as
/// if this were not there: a mask is a picture of its own to the GPU, on
/// every frame (SEG-251).
class EdgeFadeMask extends StatelessWidget {
  /// Creates an [EdgeFadeMask].
  const new({
    required this.start,
    required this.end,
    required this.axis,
    required this.reach,
    required this.child,
    super.key,
  });

  /// The left or top fade's strength.
  final double start;

  /// The right or bottom fade's strength.
  final double end;

  /// The way the fades run.
  final Axis axis;

  /// How far a fade reaches in from its edge.
  final double reach;

  /// What fades.
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // Only the alpha masks; the colour never shows.
    final ink = context.stagePalette.ink;
    return _Mask(
      masks: start > 0 || end > 0,
      shaderCallback: (bounds) {
        final across = axis == Axis.horizontal;
        final length = across ? bounds.width : bounds.height;
        final edge = length <= 0 ? 0.0 : math.min(reach / length, 0.5);
        return LinearGradient(
          begin: across ? Alignment.centerLeft : Alignment.topCenter,
          end: across ? Alignment.centerRight : Alignment.bottomCenter,
          colors: [
            ink.withValues(alpha: 1 - start),
            ink,
            ink,
            ink.withValues(alpha: 1 - end),
          ],
          stops: [0, edge, 1 - edge, 1],
        ).createShader(bounds);
      },
      child: child,
    );
  }
}

class _Mask extends SingleChildRenderObjectWidget {
  const new({
    required this.masks,
    required this.shaderCallback,
    required super.child,
  });

  final bool masks;
  final ShaderCallback shaderCallback;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderMask(masks: masks, shaderCallback: shaderCallback);

  @override
  void updateRenderObject(BuildContext context, _RenderMask renderObject) =>
      renderObject
        ..masks = masks
        ..shaderCallback = shaderCallback;
}

/// A [RenderShaderMask] that comes and goes without remounting what is under
/// it, which would lose where a list was scrolled to.
class _RenderMask extends RenderShaderMask {
  new({required this._masks, required super.shaderCallback})
    : super(blendMode: BlendMode.dstIn);

  bool _masks;

  /// Whether anything fades.
  bool get masks => _masks;
  set masks(bool value) {
    if (value == _masks) return;
    _masks = value;
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  @override
  bool get alwaysNeedsCompositing => _masks && super.alwaysNeedsCompositing;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_masks) return super.paint(context, offset);
    layer = null;
    if (child case final child?) context.paintChild(child, offset);
  }
}
