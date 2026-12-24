import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/theme/theme.dart';

/// Masks [child] to transparent at the two ends of [axis]: [start] and [end]
/// are each fade's strength, 0 (none) to 1 (gone at the edge).
///
/// Only what is inside its box is masked: a lifted block or a focused tile's
/// glow still shows past it. With no fade at either end [child] is drawn as
/// if this were not there: a mask is a picture of its own to the GPU, on
/// every frame (SEG-251). Where what lies behind [child] is known, [behind]
/// paints the fade over it instead, which looks the same and needs none.
class EdgeFadeMask extends StatelessWidget {
  /// Creates an [EdgeFadeMask].
  const new({
    required this.start,
    required this.end,
    required this.axis,
    required this.reach,
    required this.child,
    this.behind,
    super.key,
  });

  /// The colour behind [child] at a place on the screen; null when it is not
  /// known. It has to be opaque.
  final Color Function(Offset place)? behind;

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
    if (behind case final behind?) {
      return _Cover(
        start: start,
        end: end,
        axis: axis,
        reach: reach,
        behind: behind,
        child: child,
      );
    }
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

class _Cover extends SingleChildRenderObjectWidget {
  const new({
    required this.start,
    required this.end,
    required this.axis,
    required this.reach,
    required this.behind,
    required super.child,
  });

  final double start;
  final double end;
  final Axis axis;
  final double reach;
  final Color Function(Offset place) behind;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderCover(
    start: start,
    end: end,
    axis: axis,
    reach: reach,
    behind: behind,
  );

  @override
  void updateRenderObject(BuildContext context, _RenderCover renderObject) =>
      renderObject.update(
        start: start,
        end: end,
        axis: axis,
        reach: reach,
        behind: behind,
      );
}

/// Paints what is behind its child over the child's two ends, all of it at
/// the edge and none of it a fade's reach in.
class _RenderCover extends RenderProxyBox {
  new({
    required this._start,
    required this._end,
    required this._axis,
    required this._reach,
    required this._behind,
  });

  double _start;
  double _end;
  Axis _axis;
  double _reach;
  Color Function(Offset place) _behind;

  void update({
    required double start,
    required double end,
    required Axis axis,
    required double reach,
    required Color Function(Offset place) behind,
  }) {
    if (start == _start &&
        end == _end &&
        axis == _axis &&
        reach == _reach &&
        behind == _behind) {
      return;
    }
    _start = start;
    _end = end;
    _axis = axis;
    _reach = reach;
    _behind = behind;
    markNeedsPaint();
  }

  /// How many steps the colour behind is read in along the edge.
  static const int _steps = 12;

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    if (size.isEmpty) return;
    final across = _axis == Axis.horizontal;
    final length = across ? size.width : size.height;
    final reach = math.min(_reach, length / 2);
    if (_start > 0) _fade(context.canvas, offset, 0, reach, _start);
    if (_end > 0) _fade(context.canvas, offset, length, length - reach, _end);
  }

  void _fade(
    Canvas canvas,
    Offset offset,
    double edge,
    double inner,
    double strength,
  ) {
    final across = _axis == Axis.horizontal;
    final side = across ? size.height : size.width;
    final positions = <Offset>[];
    final colors = <Color>[];
    for (var i = 0; i <= _steps; i++) {
      final along = side * i / _steps;
      for (final (at, alpha) in [(edge, strength), (inner, 0.0)]) {
        final place = across ? Offset(at, along) : Offset(along, at);
        positions.add(offset + place);
        colors.add(_behind(localToGlobal(place)).withValues(alpha: alpha));
      }
    }
    final vertices = ui.Vertices(
      ui.VertexMode.triangleStrip,
      positions,
      colors: colors,
    );
    canvas.drawVertices(vertices, BlendMode.dst, Paint());
    vertices.dispose();
  }
}
