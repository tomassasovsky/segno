/// How much of a panel the console's sheet metal covers, in whole panel
/// pixels in from each side. The app draws inside what is left.
typedef VisibleArea = ({int left, int top, int right, int bottom});

/// A panel nothing covers: the whole of it is drawn on.
const VisibleArea kWholePanel = (left: 0, top: 0, right: 0, bottom: 0);

/// The most a side can be moved in. The arrows that move the sides sit 64 px
/// in from the panel's edges, so the 4 px line at its furthest stops where
/// they begin and none of them can be covered.
const int kMaxVisibleAreaInset = 60;

/// [area] with each side in `0..kMaxVisibleAreaInset`.
VisibleArea clampVisibleArea(VisibleArea area) => (
  left: area.left.clamp(0, kMaxVisibleAreaInset),
  top: area.top.clamp(0, kMaxVisibleAreaInset),
  right: area.right.clamp(0, kMaxVisibleAreaInset),
  bottom: area.bottom.clamp(0, kMaxVisibleAreaInset),
);

/// [area] as it is stored: `left,top,right,bottom`.
String encodeVisibleArea(VisibleArea area) =>
    '${area.left},${area.top},${area.right},${area.bottom}';

/// The area [stored] holds. Anything but four whole numbers in
/// `0..kMaxVisibleAreaInset` reads as [kWholePanel].
VisibleArea decodeVisibleArea(String? stored) {
  final sides = [...?stored?.split(',').map(int.tryParse)];
  if (sides case [
    final int left,
    final int top,
    final int right,
    final int bottom,
  ]) {
    final area = (left: left, top: top, right: right, bottom: bottom);
    if (area == clampVisibleArea(area)) return area;
  }
  return kWholePanel;
}
