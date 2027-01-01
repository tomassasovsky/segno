import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';

/// [text] as a QR code, as large as the room it gets.
///
/// Dark on white whatever the theme: not every reader takes it the other way
/// round.
class QrPicture extends StatelessWidget {
  /// Creates a [QrPicture], which a screen reader calls [label].
  const new({required this.text, required this.label, super.key});

  /// What a device reads from it.
  final String text;

  /// What a screen reader says.
  final String label;

  /// Its corner.
  static const double corner = 11;

  @override
  Widget build(BuildContext context) => Semantics(
    image: true,
    label: label,
    // What changes beside it must not draw it again.
    child: RepaintBoundary(
      child: CustomPaint(
        painter: _QrPainter(text),
        child: const SizedBox.expand(),
      ),
    ),
  );
}

class _QrPainter extends CustomPainter {
  new(this.text);

  final String text;

  /// How many squares wide the white around it is. A reader needs it.
  static const int _margin = 4;

  // A screen has no scratches to make up for, and with the lowest level its
  // squares are the largest.
  late final QrImage _image = QrImage(
    QrCode(
      payload: QrPayload.fromString(text),
      errorCorrectLevel: QrErrorCorrectLevel.low,
    ),
  );

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRRect(
      RRect.fromRectAndRadius(
        Offset.zero & size,
        const Radius.circular(QrPicture.corner),
      ),
      Paint()..color = const Color(0xFFFFFFFF),
    );
    final count = _image.moduleCount;
    final side = size.shortestSide / (count + 2 * _margin);
    final dark = Path();
    for (var row = 0; row < count; row++) {
      for (var column = 0; column < count; column++) {
        if (!_image.isDark(row, column)) continue;
        dark.addRect(
          Rect.fromLTWH(
            (column + _margin) * side,
            (row + _margin) * side,
            side,
            side,
          ),
        );
      }
    }
    canvas.drawPath(
      dark,
      Paint()
        ..color = const Color(0xFF000000)
        // No light between two squares that touch.
        ..isAntiAlias = false,
    );
  }

  @override
  bool shouldRepaint(_QrPainter oldDelegate) => oldDelegate.text != text;
}
