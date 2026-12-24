import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/visualizer/readout_face/readout_pedals_view.dart';

import '../../helpers/helpers.dart';
import '../../helpers/text_fit.dart';

/// A pedal's job that names a track fits its card on the 7-inch readout
/// whole, in the face the console draws (SEG-167).
void main() {
  setUpAll(loadBundledFonts);

  for (final job in [
    'Reverse',
    'Undo TRACK 2',
    'Rec/Play TRACK 2',
    'Stop LEAD GUITAR',
    'Deshacer GUITARRA',
  ]) {
    testWidgets('$job is drawn whole', (tester) async {
      tester.view
        ..physicalSize = const Size(1024, 600)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpApp(
        Scaffold(
          body: ReadoutPedalsView(
            readout: PerformanceReadout(
              mode: 'custom',
              pedals: ReadoutPedals(
                title: 'CUSTOM MODE',
                help: '',
                tone: ReadoutModeTone.custom,
                pedals: [ReadoutPedal(button: 'undo', name: 'Undo', job: job)],
              ),
            ),
          ),
        ),
      );
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: find.text(job), matching: find.byType(RichText)),
      );
      expect(paragraph.didExceedMaxLines, isFalse);
      // No word breaks across lines.
      for (final word in RegExp(r'\S+').allMatches(job)) {
        final boxes = paragraph.getBoxesForSelection(
          TextSelection(baseOffset: word.start, extentOffset: word.end),
        );
        expect({for (final box in boxes) box.top}, hasLength(1));
      }
    });
  }
}
