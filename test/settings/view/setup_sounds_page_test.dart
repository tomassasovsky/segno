import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/settings/settings.dart';

import 'destination_harness.dart';

void main() {
  late DestinationHarness harness;

  setUp(() {
    resetSegnoNavigatorForTest();
    harness = DestinationHarness();
  });

  Future<void> open(WidgetTester tester, {int count = 2}) async {
    await harness.settings.saveFxUserPresets(
      FxUserPreset.encodeAll([
        for (var i = 0; i < count; i++)
          FxUserPreset(
            id: 'p$i',
            name: 'Sound $i',
            entries: [
              BuiltInEffect(type: TrackEffectType.delay),
              if (i.isEven) BuiltInEffect(type: TrackEffectType.reverb),
            ],
            isRack: false,
          ),
      ]),
    );
    await harness.pump(tester);
    unawaited(openSoundsSettings());
    await tester.pumpAndSettle();
  }

  String status(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const Key('sounds_status'))).data!;

  group(SetupSoundsPage, () {
    testWidgets('lists every saved sound and the first is chosen', (
      tester,
    ) async {
      await open(tester);
      expect(find.byKey(const Key('sounds_card_p0')), findsOneWidget);
      expect(find.byKey(const Key('sounds_card_p1')), findsOneWidget);
      expect(find.text('2 effects'), findsOneWidget);
      expect(find.text('1 effect'), findsOneWidget);
      expect(find.byKey(const Key('sounds_save_chain')), findsOneWidget);
      expect(status(tester), '2 saved. Sound 0 selected.');
    });

    testWidgets('a tap chooses a card', (tester) async {
      await open(tester);
      await tester.tap(find.byKey(const Key('sounds_card_p1')));
      await tester.pumpAndSettle();
      expect(status(tester), '2 saved. Sound 1 selected.');
    });

    testWidgets('Delete asks, and Delete in the sheet removes it', (
      tester,
    ) async {
      await open(tester);
      await tester.tap(find.byKey(const Key('sounds_delete')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('sounds_delete_sheet')), findsOneWidget);

      await tester.tap(find.byKey(const Key('sounds_delete_cancel')));
      await tester.pumpAndSettle();
      expect(harness.presets.state, hasLength(2));

      await tester.tap(find.byKey(const Key('sounds_delete')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('sounds_delete_confirm')));
      await tester.pumpAndSettle();
      expect(harness.presets.state.map((preset) => preset.id), ['p1']);
      expect(find.byKey(const Key('sounds_card_p0')), findsNothing);
    });

    testWidgets('USB import and export are drawn and do nothing', (
      tester,
    ) async {
      await open(tester);
      for (final key in ['sounds_import', 'sounds_export']) {
        expect(tester.widget<SetupButton>(find.byKey(Key(key))).onTap, isNull);
      }
    });

    testWidgets('with none saved, only Save a chain shows and nothing is '
        'chosen', (tester) async {
      await open(tester, count: 0);
      expect(find.byKey(const Key('sounds_save_chain')), findsOneWidget);
      expect(status(tester), 'None saved.');
      expect(
        tester.widget<SetupButton>(find.byKey(const Key('sounds_add'))).onTap,
        isNull,
      );
    });
  });
}
