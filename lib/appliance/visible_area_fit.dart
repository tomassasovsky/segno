import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/appliance/visible_area.dart';
import 'package:segno/theme/theme.dart';

/// Draws [child], laid out at the whole panel's size, inside the part of the
/// panel the console's metal leaves visible: scaled to fit in its own
/// proportions, centred, black outside. Touches land where things are drawn.
///
/// With nothing covered it paints [child] as if it were not there: no
/// transform, no clip, no layer. It is the same render object either way, so
/// a change of [area] never remounts what is under it.
class VisibleAreaFit extends SingleChildRenderObjectWidget {
  /// Creates a [VisibleAreaFit].
  const new({required this.area, required super.child, super.key});

  /// What the metal covers, in panel pixels.
  final VisibleArea area;

  @override
  RenderObject createRenderObject(BuildContext context) => RenderVisibleAreaFit(
    area: area,
    pixelRatio: MediaQuery.devicePixelRatioOf(context),
  );

  @override
  void updateRenderObject(
    BuildContext context,
    RenderVisibleAreaFit renderObject,
  ) {
    renderObject
      ..area = area
      ..pixelRatio = MediaQuery.devicePixelRatioOf(context);
  }
}

/// [VisibleAreaFit]'s render object.
class RenderVisibleAreaFit extends RenderProxyBox {
  /// Creates a [RenderVisibleAreaFit].
  new({required this._area, required this._pixelRatio});

  VisibleArea _area;
  double _pixelRatio;

  /// What the metal covers, in panel pixels.
  VisibleArea get area => _area;
  set area(VisibleArea value) {
    if (value == _area) return;
    _area = value;
    _changed();
  }

  /// Panel pixels per logical pixel.
  double get pixelRatio => _pixelRatio;
  set pixelRatio(double value) {
    if (value == _pixelRatio) return;
    _pixelRatio = value;
    _changed();
  }

  void _changed() {
    markNeedsPaint();
    markNeedsSemanticsUpdate();
  }

  bool get _whole => _area == kWholePanel;

  Matrix4 get _transform {
    final fit = fitVisibleArea(
      _area,
      width: size.width,
      height: size.height,
      pixelRatio: _pixelRatio,
    );
    return Matrix4.identity()
      ..translateByDouble(fit.left, fit.top, 0, 1)
      ..scaleByDouble(fit.scale, fit.scale, 1, 1);
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    if (!_whole) transform.multiply(_transform);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      _whole
      ? super.hitTestChildren(result, position: position)
      : result.addWithPaintTransform(
          transform: _transform,
          position: position,
          hitTest: (result, position) =>
              super.hitTestChildren(result, position: position),
        );

  final _transformLayer = LayerHandle<TransformLayer>();
  final _clipLayer = LayerHandle<ClipRectLayer>();

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_whole) {
      _transformLayer.layer = null;
      _clipLayer.layer = null;
      super.paint(context, offset);
      return;
    }
    final transform = _transform;
    final panel = offset & size;
    final shown = MatrixUtils.transformRect(
      transform,
      Offset.zero & size,
    ).shift(offset);
    // Only the covered margin: the child draws its own ground. Four
    // rectangles rather than one frame with a hole, for which the GPU marks
    // every pixel of the panel on every frame first (SEG-251).
    final covered = Paint()..color = SystemPalette.standard.covered;
    for (final margin in [
      Rect.fromLTRB(panel.left, panel.top, panel.right, shown.top),
      Rect.fromLTRB(panel.left, shown.bottom, panel.right, panel.bottom),
      Rect.fromLTRB(panel.left, shown.top, shown.left, shown.bottom),
      Rect.fromLTRB(shown.right, shown.top, panel.right, shown.bottom),
    ]) {
      if (!margin.isEmpty) context.canvas.drawRect(margin, covered);
    }
    _transformLayer.layer = context.pushTransform(
      needsCompositing,
      offset,
      transform,
      // What slides in from past the child's edge stays hidden there, as it
      // is past the panel's own edge.
      (context, offset) => _clipLayer.layer = context.pushClipRect(
        needsCompositing,
        offset,
        Offset.zero & size,
        super.paint,
        oldLayer: _clipLayer.layer,
      ),
      oldLayer: _transformLayer.layer,
    );
  }

  @override
  void dispose() {
    _transformLayer.layer = null;
    _clipLayer.layer = null;
    super.dispose();
  }
}
