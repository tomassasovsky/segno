import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../helpers/helpers.dart';
import 'gallery.dart';

void main() {
  group('The gallery', () {
    setUpAll(loadInter);

    for (final size in const [
      Size(1194, 834),
      Size(1500, 960),
      Size(1280, 800),
      Size(1024, 768),
      Size(768, 1024),
      Size(440, 956),
      Size(390, 844),
    ]) {
      final name = '${size.width.toInt()}x${size.height.toInt()}';

      testWidgets('cuts no text at 1.3 at $name', (tester) async {
        tester.useScreen(size);
        await tester.pumpLook(
          DemoPage(
            tab: 0,
            child: DemoMix(playhead: ValueNotifier<double?>(null)),
          ),
          textScale: 1.3,
        );
        expect(clippedTexts(tester), isEmpty);

        await tester.pumpLook(const DemoDock(), textScale: 1.3);
        CompanionToasts.of(tester.element(find.byType(DemoDock)))
            .show('Outro removed', action: 'Undo');
        await tester.pumpAndSettle();
        expect(clippedTexts(tester), isEmpty);
        CompanionToasts.of(tester.element(find.byType(DemoDock))).hide();
        await tester.pumpAndSettle();

        final context = tester.element(find.byType(DemoDock));
        showCompanionDialog<void>(
          context: context,
          builder: (_) => const DemoKnobs(),
        ).ignore();
        await tester.pumpAndSettle();
        expect(await clippedTextsAtScrollEnds(tester), isEmpty);
        Navigator.of(context).pop();
        await tester.pumpAndSettle();

        showNameDialog(
          context: context,
          title: 'Name the set',
          name: '',
          fieldLabel: 'Name',
          saveLabel: 'Save',
          cancelLabel: 'Cancel',
          emptyError: 'Type a name first.',
        ).ignore();
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        expect(clippedTexts(tester), isEmpty);
      });
    }
  });
}
