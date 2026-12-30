import 'dart:math' as math;
import 'dart:ui';

import 'package:companion_protocol/companion_protocol.dart';

/// The [pads] as they lie, from the top left: the kick and the snare are at
/// the bottom, where the thumbs are.
List<PadInfo> arrangedPads(List<PadInfo> pads) {
  int place(PadKind kind) => switch (kind) {
    PadKind.hat => 0,
    PadKind.clap => 1,
    PadKind.kick => 2,
    PadKind.snare => 3,
    _ => 4 + kind.index,
  };
  return [...pads]..sort((a, b) => place(a.kind).compareTo(place(b.kind)));
}

/// Where [count] pads lie in [size]: in rows that fill it, [gap] apart. Up to
/// four are in twos, with a lower row that is [lastRow] times as high. More are
/// in fours when they are beside the controls ([wide]).
List<Rect> padRects(
  int count,
  Size size, {
  required double gap,
  required double lastRow,
  required bool wide,
}) {
  if (count == 0) return const [];
  final columns = wide && count > 4 ? 4 : 2;
  final rows = (count / columns).ceil();
  final last = count <= 4 && rows > 1 ? lastRow : 1.0;
  final unit = math.max<double>(
    0,
    (size.height - gap * (rows - 1)) / (rows - 1 + last),
  );
  return [
    for (var index = 0; index < count; index++)
      _rectAt(
        column: index % columns,
        row: index ~/ columns,
        inRow: math.min(columns, count - index ~/ columns * columns),
        width: size.width,
        unit: unit,
        height: index ~/ columns == rows - 1 ? unit * last : unit,
        gap: gap,
      ),
  ];
}

Rect _rectAt({
  required int column,
  required int row,
  required int inRow,
  required double width,
  required double unit,
  required double height,
  required double gap,
}) {
  final side = (width - gap * (inRow - 1)) / inRow;
  return Rect.fromLTWH(column * (side + gap), row * (unit + gap), side, height);
}

/// The one of [pads] that is nearest to [point]: a finger does not have to
/// aim. Null without pads.
int? nearestPad(List<Rect> pads, Offset point) {
  int? nearest;
  var least = double.infinity;
  for (final (index, pad) in pads.indexed) {
    final away = Offset(
      math.max(math.max(pad.left - point.dx, 0), point.dx - pad.right),
      math.max(math.max(pad.top - point.dy, 0), point.dy - pad.bottom),
    ).distanceSquared;
    if (away < least) {
      least = away;
      nearest = index;
    }
  }
  return nearest;
}
