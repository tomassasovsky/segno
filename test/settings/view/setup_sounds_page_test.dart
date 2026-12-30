import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/focus_ring.dart';
import 'package:segno/common/on_screen_keyboard/on_screen_keyboard.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/settings/settings.dart';

import '../../helpers/helpers.dart';
import 'sounds_rig.dart';

void main() {
  late SoundsRig rig;

  setUp(() => rig = SoundsRig());

  Future<void> tap(WidgetTester tester, Key key) async {
    await tester.tap(find.byKey(key));
    await tester.pumpAndSettle();
  }

  Key track(int channel) => ValueKey(FxDestination.recordedTrack(channel));
  Key card(int i) => Key('sounds_card_p$i');
  const cancel = Key('sound_sheet_cancel');
  const keep = Key('sound_sheet_keep');
  const sheet = Key('sound_place_sheet');

  String status(WidgetTester tester) => tester
      .widget<RichText>(
        find.descendant(
          of: find.byKey(const Key('sound_sheet_status')),
          matching: find.byType(RichText),
        ),
      )
      .text
      .toPlainText();

  Finder on(Key place, String text) =>
      find.descendant(of: find.byKey(place), matching: find.text(text));

  group(SetupSoundsPage, () {
    testWidgets('the knob reaches and marks every sound and Back', (
      tester,
    ) async {
      await rig.pump(tester, sounds: boardSounds);
      expectKnobReachesEveryTap(tester);
    });

    testWidgets('a tapped place plays the sound, and Keep leaves it there', (
      tester,
    ) async {
      await rig.pump(tester, sounds: boardSounds);
      await tap(tester, card(0));
      final size = tester.getSize(find.byKey(sheet));
      await tap(tester, track(1));

      expect(rig.track(1), hasLength(7));
      expect(
        find.bySemanticsLabel('2 BOOM, 4 effects + Night drive'),
        findsOneWidget,
      );
      expect(status(tester), 'Night drive is playing on 2 BOOM');
      expect(find.byKey(const Key('sound_sheet_rename')), findsNothing);
      expect(tester.getSize(find.byKey(sheet)), size);

      await tap(tester, keep);
      expect(find.byKey(sheet), findsNothing);
      expect(rig.track(1), hasLength(7));
      expect(rig.track(1).take(4), ['b1', 'b2', 'b3', 'b4']);
    });

    testWidgets('another place moves it, and Cancel takes it off', (
      tester,
    ) async {
      await rig.pump(tester, sounds: boardSounds);
      await tap(tester, card(0));
      await tap(tester, track(1));
      await tap(tester, track(0));
      expect(rig.track(1), ['b1', 'b2', 'b3', 'b4']);
      expect(rig.track(0), hasLength(5));

      await tap(tester, cancel);
      expect(find.byKey(sheet), findsNothing);
      expect(rig.track(0), ['a1', 'a2']);
    });

    testWidgets('quick taps leave it only on the last place', (tester) async {
      await rig.pump(tester, sounds: boardSounds);
      await tap(tester, card(0));
      for (final channel in [0, 1, 0, 4]) {
        await tester.tap(find.byKey(track(channel)));
      }
      await tester.pumpAndSettle();
      expect(rig.track(0), hasLength(2));
      expect(rig.track(1), hasLength(4));
      expect(rig.track(4), hasLength(4));
    });

    testWidgets('a tap outside the sheet takes it off', (tester) async {
      await rig.pump(tester, sounds: boardSounds);
      await tap(tester, card(0));
      await tap(tester, track(1));
      await tester.tapAt(const Offset(900, 200));
      await tester.pumpAndSettle();
      expect(find.byKey(sheet), findsNothing);
      expect(rig.track(1), hasLength(4));
    });

    testWidgets('a track with nothing recorded takes it on Keep', (
      tester,
    ) async {
      await rig.pump(tester, sounds: boardSounds);
      await tap(tester, card(0));
      await tap(tester, track(6));
      expect(rig.track(6), isEmpty);
      expect(status(tester), 'Keep adds Night drive to TRACK 7');
      await tap(tester, keep);
      expect(rig.track(6), hasLength(3));
    });

    testWidgets('a place with no room says so and takes no tap', (
      tester,
    ) async {
      rig.chains[const FxAddress(stage: FxStage.track, index: 2)] = [
        for (var i = 0; i < kTrackEffectMax - 2; i++)
          soundsFx('c$i', TrackEffectType.filter),
      ];
      rig.tooHeavy.add(const FxAddress(stage: FxStage.track, index: 3));
      await rig.pump(tester, sounds: boardSounds);
      await tap(tester, card(0));
      expect(on(track(2), 'No room left'), findsOneWidget);
      expect(on(track(3), 'Too heavy here'), findsOneWidget);
      await tap(tester, track(2));
      await tap(tester, track(3));
      expect(rig.track(2), hasLength(kTrackEffectMax - 2));
      expect(rig.track(3), hasLength(2));
      expect(find.byKey(keep), findsNothing);
    });

    testWidgets('Rename to a taken name asks, and Replace takes it over', (
      tester,
    ) async {
      await rig.pump(
        tester,
        sounds: [('Aa', boardSounds[0].$2), boardSounds[3]],
      );
      await tap(tester, card(1));
      await tap(tester, const Key('sound_sheet_rename'));
      await tap(tester, const Key('keyboard_clear'));
      await tester.tap(find.text('a').last);
      await tester.pump();
      await tester.tap(find.text('a').last);
      await tester.pump();
      await tester.tap(find.text('Save').last);
      await tester.pumpAndSettle();
      await tap(tester, const Key('fx_replace_sound_replace'));
      expect(rig.presets.state.map((p) => (p.id, p.name.toLowerCase())), [
        ('p1', 'aa'),
      ]);
    });

    testWidgets('a press on Clear empties the name and leaves the knob on '
        'the keys', (tester) async {
      await rig.pump(tester, sounds: boardSounds);
      await tap(tester, card(0));
      await tap(tester, const Key('sound_sheet_rename'));
      final clear = find.byKey(const Key('keyboard_clear'));
      final target = tester.element(
        find.descendant(of: clear, matching: find.byType(FocusRing)),
      );
      Focus.of(target).requestFocus();
      await tester.pump();
      Actions.invoke(target, const ActivateIntent());
      await tester.pumpAndSettle();
      expect(clear, findsNothing);
      final knob = FocusManager.instance.primaryFocus!.context!;
      expect(knob.findAncestorWidgetOfExactType<OnScreenKeyboard>(), isNotNull);
    });

    testWidgets('Delete asks, then the card and the sheet go', (tester) async {
      await rig.pump(tester, sounds: boardSounds);
      await tap(tester, card(0));
      await tap(tester, const Key('sound_sheet_delete'));
      await tap(tester, const Key('console_confirm_cancel'));
      expect(rig.presets.state, hasLength(12));
      await tap(tester, const Key('sound_sheet_delete'));
      await tap(tester, const Key('console_confirm_confirm'));
      expect(rig.presets.state, hasLength(11));
      expect(find.byKey(sheet), findsNothing);
      expect(find.byKey(card(0)), findsNothing);
    });

    testWidgets("Save a new sound saves a place's effects and shows the card", (
      tester,
    ) async {
      await rig.pump(tester, sounds: boardSounds);
      await tap(tester, const Key('sounds_save_new'));
      // A place with no effects does nothing.
      await tap(tester, track(2));
      expect(find.byKey(const Key('console_rename_sheet')), findsNothing);
      await tap(tester, track(1));
      await tester.tap(find.text('Save').last);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('sound_save_sheet')), findsNothing);
      final saved = rig.presets.state.last;
      expect(saved.name, '2 BOOM');
      expect(saved.entries, hasLength(4));
      expect(
        find.byKey(Key('sounds_card_${saved.id}')).hitTestable(),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 5));
    });

    testWidgets('with none saved it says what appears here', (tester) async {
      await rig.pump(tester, sounds: const []);
      expect(find.byKey(const Key('sounds_empty')), findsOneWidget);
      expect(find.byKey(const Key('sounds_save_new')), findsOneWidget);
    });
  });
}
