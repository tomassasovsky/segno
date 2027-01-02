import 'package:companion/sounds/board/sound_board.dart';
import 'package:companion/sounds/view/board_note.dart';
import 'package:companion/sounds/view/sounds_header.dart';
import 'package:companion/sounds/view/sounds_page.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/helpers.dart';
import '../../outputs/routing.dart';
import '../pump_sounds.dart';
import '../sounds_console.dart';

void main() {
  group(SoundsView, () {
    setUpAll(loadScreenshotFonts);

    for (final (size, textScale) in const [
      (Size(1194, 700), 1.0),
      (Size(1024, 620), 1.3),
      (Size(768, 900), 1.3),
      (Size(390, 660), 1.3),
      (Size(360, 600), 1.0),
      // A phone on its side scrolls down.
      (Size(932, 330), 1.0),
    ]) {
      testWidgets('cuts no text on a page of ${size.width.toInt()} by '
          '${size.height.toInt()} at a scale of $textScale, in Spanish', (
        tester,
      ) async {
        tester.platformDispatcher.textScaleFactorTestValue = textScale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final console = SoundsConsole()
          ..twoCables()
          ..route()
          ..input(0, name: 'Vocal mic', heard: InputHeard.auto);
        await tester.pumpSounds(
          console,
          size: size,
          locale: const Locale('es'),
        );

        // The strip may cut a name, which is whole on the board.
        void isWhole() {
          expect(tester.takeException(), isNull);
          for (final part in [SoundsHeader, BoardNote, SoundBoard]) {
            expect(
              clippedTexts(
                tester,
                within: find.byType(part),
                // What has scrolled away is whole all the same.
              ).where((why) => !why.contains('past the clip')),
              isEmpty,
              reason: '$part',
            );
          }
        }

        isWhole();
        await tester.tapTile('Track 1');
        isWhole();
      });
    }
  });
}
