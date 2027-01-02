@Tags(['screenshots'])
library;

import 'dart:async';

import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../gallery/gallery.dart';
import '../helpers/helpers.dart';

void main() {
  setUpAll(() async {
    if (rendersScreenshots) await loadInter();
  });

  void useScreen(WidgetTester tester, Size size) {
    tester.useScreen(size);
    // A test draws a shadow as a hard edge unless it is told not to, and wants
    // that back before it ends.
    debugDisableShadows = false;
  }

  Future<void> shoot(WidgetTester tester, String name) async {
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/$name.png'),
    );
    debugDisableShadows = true;
  }

  for (final (size, textScale) in const [
    (Size(1194, 834), 1.0),
    (Size(1500, 960), 1.0),
    (Size(1280, 800), 1.0),
    (Size(1024, 768), 1.0),
    (Size(768, 1024), 1.0),
    (Size(440, 956), 1.0),
    (Size(390, 844), 1.0),
    (Size(1024, 768), 1.3),
    (Size(390, 844), 1.3),
  ]) {
    final name =
        '${size.width.toInt()}x${size.height.toInt()}'
        '${textScale == 1 ? '' : '-large-text'}';

    testWidgets('mix at $name', (tester) async {
      useScreen(tester, size);
      await tester.pumpLook(
        DemoPage(tab: 0, child: DemoMix(playhead: ValueNotifier<double?>(.09))),
        textScale: textScale,
      );
      await shoot(tester, 'mix-$name');
    }, skip: !rendersScreenshots);

    testWidgets('knobs at $name', (tester) async {
      useScreen(tester, size);
      await tester.pumpLook(
        const DemoPage(tab: 1, child: SizedBox.expand()),
        textScale: textScale,
      );
      unawaited(
        showCompanionDialog<void>(
          context: tester.element(find.byType(DemoPage)),
          builder: (_) => const DemoKnobs(),
        ),
      );
      await tester.pumpAndSettle();
      await shoot(tester, 'knobs-$name');
    }, skip: !rendersScreenshots);

    testWidgets('name at $name', (tester) async {
      useScreen(tester, size);
      await tester.pumpLook(
        const DemoPage(tab: 4, header: false, child: SizedBox.expand()),
        textScale: textScale,
      );
      unawaited(
        showNameDialog(
          context: tester.element(find.byType(DemoPage)),
          title: 'Name the set',
          name: 'Friday at The Vault',
          fieldLabel: 'Name',
          saveLabel: 'Save',
          cancelLabel: 'Cancel',
          emptyError: 'Type a name first.',
        ),
      );
      await tester.pumpAndSettle();
      await shoot(tester, 'name-$name');
    }, skip: !rendersScreenshots);

    testWidgets('edit at $name', (tester) async {
      useScreen(tester, size);
      await tester.pumpLook(const DemoDock(), textScale: textScale);
      CompanionToasts.of(tester.element(find.byType(DemoDock)))
          .show('Outro removed', action: 'Undo', atTop: true);
      await tester.pumpAndSettle();
      await shoot(tester, 'edit-$name');
    }, skip: !rendersScreenshots);
  }

  testWidgets('the ring of the keyboard', (tester) async {
    FocusManager.instance.highlightStrategy =
        FocusHighlightStrategy.alwaysTraditional;
    addTearDown(
      () => FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.automatic,
    );
    useScreen(tester, const Size(500, 260));
    await tester.pumpLook(
      const Center(
        child: CompanionKnob(
          label: 'Low',
          text: '52%',
          value: .52,
          color: Color(0xFF9B85FF),
          onChanged: print,
        ),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await shoot(tester, 'ring');
  }, skip: !rendersScreenshots);
}
