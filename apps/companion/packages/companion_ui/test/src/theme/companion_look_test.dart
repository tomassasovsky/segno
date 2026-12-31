import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/helpers.dart';

void main() {
  group(CompanionScale, () {
    test('grows from 1 on a tablet to 1.25 on a large screen', () {
      expect(CompanionScale.forWidth(390).factor, 1);
      expect(CompanionScale.forWidth(1194).factor, 1);
      expect(CompanionScale.forWidth(1400).factor, 1.125);
      expect(CompanionScale.forWidth(2400).factor, 1.25);
    });

    test('changes over to another one half way', () {
      const small = CompanionScale(1);

      expect(small.lerp(const CompanionScale(1.2), .4).factor, 1);
      expect(small.lerp(const CompanionScale(1.2), .6).factor, 1.2);
      expect(small.lerp(null, .5).factor, 1);
      expect(small.copyWith(factor: 1.2).factor, 1.2);
      expect(const CompanionScale(1.2).copyWith().factor, 1.2);
    });
  });

  group(CompanionColors, () {
    final colors = CompanionColors();

    test('gives a ninth track the colour of the first', () {
      expect(colors.track(8), colors.track(0));
      expect(colors.track(7), isNot(colors.track(0)));
    });

    test('gives an input the colour of the first track it records to', () {
      expect(colors.input([4, 6]), colors.track(4));
      expect(colors.input([]), colors.noTrack);
    });

    test('lights the squares an edit changes together', () {
      final track = colors.track(0);

      expect(
        colors.linkedSquare(track).computeLuminance(),
        greaterThan(colors.square(track).computeLuminance()),
      );
    });
  });

  group('the theme', () {
    test('can be blended and copied, as every theme can', () {
      final large = companionThemeAt(const CompanionScale(1.25));
      final late = ThemeData.lerp(companionTheme, large, .6);

      expect(late.extension<CompanionScale>()!.factor, 1.25);
      expect(
        late.extension<CompanionType>()!.label.fontSize,
        CompanionType(const CompanionScale(1.25)).label.fontSize,
      );
      expect(
        late.extension<CompanionSpacing>()!.dialog,
        CompanionSpacing(const CompanionScale(1.25)).dialog,
      );
      for (final extension in companionTheme.extensions.values) {
        expect(extension.copyWith().type, extension.type);
      }
      expect(
        CompanionType(const CompanionScale(1)).lerp(null, .5).label.fontSize,
        16,
      );
      expect(
        CompanionSpacing(const CompanionScale(1)).lerp(null, .5).dialog,
        24,
      );
    });
  });

  group('the pages', () {
    for (final (size, isWide, name) in const [
      (Size(1024, 768), true, 'a tablet'),
      (Size(932, 430), false, 'a large phone on its side'),
      (Size(768, 1024), false, 'an upright tablet'),
    ]) {
      testWidgets('${isWide ? 'show' : 'do not show'} two things side by side '
          'on $name', (tester) async {
        tester.useScreen(size);
        await tester.pumpLook(const Text('Mix'));

        expect(tester.element(find.text('Mix')).isWide, isWide);
      });
    }
  });

  group(CompanionScaled, () {
    testWidgets('makes the text larger on a large screen, and small again', (
      tester,
    ) async {
      double size() => tester.element(find.text('Mix')).type.label.fontSize!;
      tester.useScreen(const Size(1600, 1000));
      await tester.pumpLook(const Text('Mix'));

      expect(size(), 20);

      tester.useScreen(const Size(1024, 768));
      await tester.pumpAndSettle();

      expect(size(), 16);
    });
  });
}
