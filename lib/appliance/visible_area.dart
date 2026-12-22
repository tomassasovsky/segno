import 'package:settings_repository/settings_repository.dart';

export 'package:settings_repository/settings_repository.dart'
    show VisibleArea, clampVisibleArea, kMaxVisibleAreaInset, kWholePanel;

/// How a panel's full layout is drawn inside its visible area: scaled by
/// `scale`, with its top left corner at (`left`, `top`).
typedef VisibleAreaTransform = ({double scale, double left, double top});

/// The transform that fits a [width] x [height] layout inside [area] of a
/// panel that size: as large as fits, in its own proportions, centred.
///
/// [width] and [height] are in panel pixels, as [area] is. In logical pixels,
/// give [area]'s sides divided by the pixel ratio through [pixelRatio].
VisibleAreaTransform fitVisibleArea(
  VisibleArea area, {
  required double width,
  required double height,
  double pixelRatio = 1,
}) {
  final left = area.left / pixelRatio;
  final top = area.top / pixelRatio;
  final visibleWidth = width - left - area.right / pixelRatio;
  final visibleHeight = height - top - area.bottom / pixelRatio;
  if (visibleWidth <= 0 || visibleHeight <= 0) {
    return (scale: 1, left: 0, top: 0);
  }
  final across = visibleWidth / width;
  final down = visibleHeight / height;
  final scale = across < down ? across : down;
  return (
    scale: scale,
    left: left + (visibleWidth - width * scale) / 2,
    top: top + (visibleHeight - height * scale) / 2,
  );
}

/// Where [point] of the full layout is drawn on the panel once the layout is
/// fitted into [area]. Both are normalized, `(0, 0)` top left to `(1, 1)`
/// bottom right: [point] to the layout, the result to the whole [panel],
/// which is the space a touch calibration maps onto.
({double x, double y}) panelPointOf(
  ({double x, double y}) point, {
  required VisibleArea area,
  required ({int width, int height}) panel,
}) {
  if (area == kWholePanel) return point;
  final width = panel.width.toDouble();
  final height = panel.height.toDouble();
  final fit = fitVisibleArea(area, width: width, height: height);
  return (
    x: fit.left / width + point.x * fit.scale,
    y: fit.top / height + point.y * fit.scale,
  );
}
