import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/common/on_screen_keyboard/on_screen_keyboard.dart';
import 'package:segno/theme/theme.dart';

import '../../helpers/helpers.dart';

void main() {
  group('$OnScreenKeyboard', () {
    late String typed;

    setUp(() => typed = '');

    Future<void> pumpKeyboard(WidgetTester tester, {Locale? locale}) =>
        tester.pumpApp(
          Center(
            child: OnScreenKeyboard(
              layout: OnScreenKeyboardLayout.text,
              doneLabel: 'Set',
              onKey: (key) => typed += key,
              onBackspace: () => typed = typed.substring(0, typed.length - 1),
              onDone: () {},
            ),
          ),
          locale: locale,
        );

    /// The shift key's ground.
    Color? shiftGround(WidgetTester tester) {
      final box = tester.widget<Container>(
        find
            .descendant(
              of: find.byKey(const Key('keyboard_shift')),
              matching: find.byType(Container),
            )
            .first,
      );
      return (box.decoration! as BoxDecoration).color;
    }

    Future<void> tapKey(WidgetTester tester, String label) async {
      await tester.tap(find.text(label).first);
      await tester.pump();
    }

    testWidgets('shift is one-shot', (tester) async {
      // Holding a modifier is not an option with a guitar in your hands.
      await pumpKeyboard(tester);

      await tester.tap(find.bySemanticsLabel('Shift'));
      await tester.pump();
      await tapKey(tester, 'A');
      await tapKey(tester, 'b');

      expect(typed, 'Ab');
    });

    testWidgets('a quick double-tap latches caps-lock across keys', (
      tester,
    ) async {
      // Renaming a track "FX BUS" should not mean tapping shift six times.
      await pumpKeyboard(tester);

      // A double-tap: the second tap lands well inside the 300 ms window, so
      // the arm is promoted to a lock rather than toggled off.
      await tester.tap(find.bySemanticsLabel('Shift'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.bySemanticsLabel('Shift'));
      await tester.pump();

      await tapKey(tester, 'A');
      await tapKey(tester, 'B');
      await tapKey(tester, 'C');

      expect(typed, 'ABC');
    });

    testWidgets('a slow second tap toggles the arm off instead of locking', (
      tester,
    ) async {
      // A deliberate, separate second tap — not a double-tap — is the phone
      // idiom for turning a one-shot back off.
      await pumpKeyboard(tester);

      await tester.tap(find.bySemanticsLabel('Shift'));
      // Past the 300 ms double-tap window: this is a fresh tap, not the pair.
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.bySemanticsLabel('Shift'));
      await tester.pump();

      // Back to off — the modifier ground, no lock bar, and lowercase.
      expect(shiftGround(tester), SetupPalette.standard.keyMod);
      expect(find.byKey(const Key('keyboard_caps_bar')), findsNothing);
      await tapKey(tester, 'a');
      expect(typed, 'a');
    });

    testWidgets('tapping shift again releases caps-lock', (tester) async {
      await pumpKeyboard(tester);

      // Double-tap to lock, then a single tap back to off.
      await tester.tap(find.bySemanticsLabel('Shift'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.bySemanticsLabel('Shift'));
      await tester.pump();
      await tapKey(tester, 'A');
      // Locked now reports itself as the caps-lock control.
      await tester.tap(find.bySemanticsLabel('Caps lock'));
      await tester.pump();

      await tapKey(tester, 'b');

      expect(typed, 'Ab');
    });

    testWidgets('the three shift states render distinctly', (tester) async {
      await pumpKeyboard(tester);

      // off: an outline arrow on the modifier ground.
      expect(shiftGround(tester), SetupPalette.standard.keyMod);
      expect(find.byKey(const Key('keyboard_caps_bar')), findsNothing);

      // one-shot: a filled arrow on the lit ground.
      await tester.tap(find.bySemanticsLabel('Shift'));
      await tester.pump();
      expect(shiftGround(tester), SetupPalette.standard.trackFill);
      expect(find.byKey(const Key('keyboard_caps_bar')), findsNothing);

      // locked (quick second tap): the bar under the arrow.
      await tester.tap(find.bySemanticsLabel('Shift'));
      await tester.pump();
      expect(shiftGround(tester), SetupPalette.standard.trackFill);
      expect(find.byKey(const Key('keyboard_caps_bar')), findsOneWidget);
      expect(find.bySemanticsLabel('Caps lock'), findsOneWidget);
    });

    testWidgets('switching layers spends a one-shot shift', (tester) async {
      await pumpKeyboard(tester);

      await tester.tap(find.bySemanticsLabel('Shift'));
      await tester.pump();
      // The symbols layer hides the shift key, so go back to letters to read
      // the state off the arrow.
      await tapKey(tester, '123');
      await tapKey(tester, 'ABC');

      expect(shiftGround(tester), SetupPalette.standard.keyMod);

      await tapKey(tester, 'a');
      expect(typed, 'a');
    });

    testWidgets('switching layers preserves caps-lock', (tester) async {
      // Typing "FX-3" wants the lock to survive the trip to the symbols layer.
      await pumpKeyboard(tester);

      await tester.tap(find.bySemanticsLabel('Shift'));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.bySemanticsLabel('Shift'));
      await tester.pump();
      await tapKey(tester, '123');
      await tapKey(tester, 'ABC');

      // The latch is still shown and still forces uppercase — the letter caps
      // now read uppercase, so the key is labelled 'A'.
      expect(find.byKey(const Key('keyboard_caps_bar')), findsOneWidget);
      await tapKey(tester, 'A');
      expect(typed, 'A');
    });

    testWidgets('Delete reports a backspace', (tester) async {
      await pumpKeyboard(tester);
      await tapKey(tester, 'a');
      await tapKey(tester, 'b');
      await tester.tap(find.bySemanticsLabel('Delete'));
      await tester.pump();

      expect(typed, 'a');
    });

    testWidgets("its labels are in the app's language", (tester) async {
      await pumpKeyboard(tester, locale: const Locale('es'));

      expect(find.bySemanticsLabel('Mayúsculas'), findsOneWidget);
      expect(find.bySemanticsLabel('Espacio'), findsOneWidget);
      expect(find.bySemanticsLabel('Borrar'), findsOneWidget);
    });
  });
}
