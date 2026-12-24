import 'package:material_ui/material_ui.dart';
import 'package:segno/common/still_picture.dart';
import 'package:segno/theme/sound_board_palette.dart';

const _stops = <double>[0, 0.55, 1];
const _reach = Size(1100, 520);

Offset _centreOf(Size page) => Offset(page.width / 2, page.height * 0.44);

/// The floor the Sound page's pedals stand on, lit from the middle.
class SoundFloor extends StatelessWidget {
  /// Creates a [SoundFloor].
  const new({super.key});

  /// The floor's colour at [place] on a page of size [page], for what fades
  /// into it.
  static Color colorAt(SoundBoardPalette palette, Size page, Offset place) {
    final from = place - _centreOf(page);
    final out = Offset(
      from.dx / _reach.width,
      from.dy / _reach.height,
    ).distance;
    if (out >= 1) return palette.ground;
    final i = out < _stops[1] ? 0 : 1;
    final shade = Color.lerp(
      palette.floor[i],
      palette.floor[i + 1],
      (out - _stops[i]) / (_stops[i + 1] - _stops[i]),
    )!;
    return Color.alphaBlend(shade, palette.ground);
  }

  @override
  Widget build(BuildContext context) => StillPicture(
    look: context.soundBoardPalette,
    soft: true,
    child: CustomPaint(
      painter: _FloorPainter(soundBoardPalette: context.soundBoardPalette),
    ),
  );
}

class _FloorPainter extends CustomPainter {
  const new({required this.soundBoardPalette});

  final SoundBoardPalette soundBoardPalette;

  @override
  void paint(Canvas canvas, Size size) {
    final centre = _centreOf(size);
    canvas
      ..drawRect(Offset.zero & size, Paint()..color = soundBoardPalette.ground)
      ..save()
      ..translate(centre.dx, centre.dy)
      ..scale(_reach.width, _reach.height)
      ..drawCircle(
        Offset.zero,
        1,
        Paint()
          ..shader = RadialGradient(
            colors: soundBoardPalette.floor,
            stops: _stops,
          ).createShader(Rect.fromCircle(center: Offset.zero, radius: 1)),
      )
      ..restore();
  }

  @override
  bool shouldRepaint(_FloorPainter oldDelegate) =>
      oldDelegate.soundBoardPalette != soundBoardPalette;
}
