@Tags(['screenshots'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/screenshot_fonts.dart';
import '../instruments/helpers/instruments_harness.dart';
import '../instruments/helpers/instruments_rig.dart';

/// The pages Instruments opens, opening and closing, as 60 fps frames for
/// the review videos (`goldens/motion/<name>/frame_NNNN.png`).
void main() {
  late InstrumentsRig rig;

  setUpAll(() async {
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });

  setUp(() async {
    rig = InstrumentsRig();
    await rig.start();
  });

  tearDown(() => rig.dispose());

  const tick = Duration(microseconds: 16667);

  /// Shoots [count] frames of [name], one tick apart, from [first].
  Future<int> frames(
    WidgetTester tester,
    String name,
    int first,
    int count,
  ) async {
    for (var i = 0; i < count; i++) {
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile(
          'goldens/motion/$name/frame_${(first + i).toString().padLeft(4, '0')}.png',
        ),
      );
      await tester.pump(tick);
    }
    return first + count;
  }

  Future<void> openAndClose(
    WidgetTester tester,
    String name, {
    required String open,
    required String close,
  }) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    await pumpInstruments(tester, rig);
    var n = await frames(tester, name, 0, 12);
    await tester.tap(find.byKey(Key(open)));
    n = await frames(tester, name, n, 30);
    await tester.tap(find.byKey(Key(close)).hitTestable());
    n = await frames(tester, name, n, 24);
    await tester.pumpAndSettle();
    await unmount(tester);
  }

  testWidgets('Choose a sound opens and closes', (tester) async {
    await openAndClose(
      tester,
      'choose_sound',
      open: 'instruments_sound',
      close: 'instruments_dialog_cancel',
    );
  }, skip: !rendersScreenshots);

  testWidgets('Played by opens and closes', (tester) async {
    await openAndClose(
      tester,
      'played_by',
      open: 'instruments_played_by_midi',
      close: 'board_header_leading',
    );
  }, skip: !rendersScreenshots);

  testWidgets('the confirm button takes the picked name', (tester) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    await pumpInstruments(tester, rig);
    await tester.tap(find.byKey(const Key('instruments_add')));
    await tester.pumpAndSettle();
    var n = await frames(tester, 'confirm_label', 0, 6);
    await tester.tap(find.byKey(const Key('instruments_sound_piano')));
    n = await frames(tester, 'confirm_label', n, 18);
    await tester.tap(find.byKey(const Key('instruments_family_strings')));
    n = await frames(tester, 'confirm_label', n, 18);
    await tester.pumpAndSettle();
    await unmount(tester);
  }, skip: !rendersScreenshots);
}
