import 'dart:typed_data';

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:qr/qr.dart';
import 'package:segno/companion/view/qr_picture.dart';

void main() {
  group(QrPicture, () {
    const text = 'segno:pair?v=1';

    /// Ten pixels for each square of the code and of its margin.
    const perSquare = 10;
    final code = QrImage(
      QrCode(
        payload: QrPayload.fromString(text),
        errorCorrectLevel: QrErrorCorrectLevel.low,
      ),
    );
    final across = code.moduleCount + 8;

    Future<ByteData> paint(WidgetTester tester, String text) async {
      await tester.pumpWidget(
        Center(
          child: RepaintBoundary(
            child: SizedBox.square(
              dimension: across * perSquare * 1.0,
              child: Directionality(
                textDirection: TextDirection.ltr,
                child: QrPicture(text: text, label: 'Code'),
              ),
            ),
          ),
        ),
      );
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byType(RepaintBoundary).first,
      );
      final bytes = await tester.runAsync(() async {
        final image = await boundary.toImage();
        final bytes = await image.toByteData();
        image.dispose();
        return bytes;
      });
      return bytes!;
    }

    /// Whether the middle of the square is black, and not white.
    bool isDark(ByteData bytes, int row, int column) {
      final y = row * perSquare + perSquare ~/ 2;
      final x = column * perSquare + perSquare ~/ 2;
      final red = bytes.getUint8((y * across * perSquare + x) * 4);
      expect(red, anyOf(0, 255));
      return red == 0;
    }

    testWidgets('draws every square of the code in a white margin of four', (
      tester,
    ) async {
      final bytes = await paint(tester, text);

      for (var row = 0; row < across; row++) {
        for (var column = 0; column < across; column++) {
          final (codeRow, codeColumn) = (row - 4, column - 4);
          final isInside =
              codeRow >= 0 &&
              codeRow < code.moduleCount &&
              codeColumn >= 0 &&
              codeColumn < code.moduleCount;
          // The corners are round.
          if (!isInside && (row == 0 || row == across - 1)) continue;
          expect(
            isDark(bytes, row, column),
            isInside && code.isDark(codeRow, codeColumn),
            reason: 'row $row, column $column',
          );
        }
      }
    });

    testWidgets('draws another text anew', (tester) async {
      final before = await paint(tester, text);
      final after = await paint(tester, 'segno:pair?v=2');

      expect(after.buffer.asUint8List(), isNot(before.buffer.asUint8List()));
    });
  });
}
