import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:songs_repository/songs_repository.dart';

/// A whole song at a glance: a row for each track, and in it the parts that it
/// plays in, as wide as they are long.
class const SongMap({
  required final Song song,
  required final int trackCount,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: context.colors.well,
      borderRadius: BorderRadius.circular(context.scale(7)),
    ),
    child: Padding(
      padding: EdgeInsets.all(context.scale(4)),
      child: CustomPaint(
        size: Size(context.scale(68), context.scale(46)),
        painter: _MapPainter(
          parts: song.parts,
          trackCount: trackCount,
          colors: context.colors,
        ),
      ),
    ),
  );
}

class const _MapPainter({
  required final List<SongPart> parts,
  required final int trackCount,
  required final CompanionColors colors,
}) extends CustomPainter {
  static const double _gap = 1.5;

  @override
  void paint(Canvas canvas, Size size) {
    final bars = parts.fold(0, (bars, part) => bars + part.bars);
    final width = (size.width - _gap * (parts.length - 1)) / bars;
    final height = (size.height - _gap * (trackCount - 1)) / trackCount;
    // More parts than there is room for lines between them.
    if (width <= 0) return;
    final empty = Paint()..color = colors.option;
    var left = 0.0;
    for (final part in parts) {
      for (var track = 0; track < trackCount; track++) {
        canvas.drawRect(
          Rect.fromLTWH(
            left,
            track * (height + _gap),
            width * part.bars,
            height,
          ),
          part.tracks.contains(track)
              ? (Paint()..color = colors.track(track))
              : empty,
        );
      }
      left += width * part.bars + _gap;
    }
  }

  @override
  bool shouldRepaint(_MapPainter oldDelegate) =>
      parts != oldDelegate.parts || trackCount != oldDelegate.trackCount;
}
