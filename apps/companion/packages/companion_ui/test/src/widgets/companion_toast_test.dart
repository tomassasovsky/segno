import 'dart:async';

import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/helpers.dart';

void main() {
  group(CompanionToasts, () {
    CompanionToastsState toasts(WidgetTester tester) =>
        CompanionToasts.of(tester.element(find.text('page')));

    const page = SizedBox.expand(child: Text('page'));

    testWidgets('shows a message for a short time', (tester) async {
      await tester.pumpLook(page);
      toasts(tester).show('Saved');
      await tester.pumpAndSettle();

      expect(find.text('Saved'), findsOneWidget);

      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();

      expect(find.text('Saved'), findsNothing);
    });

    testWidgets('puts a new message in place of the last, with its own time', (
      tester,
    ) async {
      await tester.pumpLook(page);
      toasts(tester).show('One');
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 2));
      toasts(tester).show('Two');
      await tester.pump(const Duration(seconds: 2));

      expect(find.text('One'), findsNothing);
      expect(find.text('Two'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
    });

    testWidgets('is above the keyboard', (tester) async {
      tester.useScreen(const Size(390, 844));
      tester.view.viewInsets = const FakeViewPadding(bottom: 336);
      await tester.pumpLook(page);
      toasts(tester).show('From 30 to 300');
      await tester.pumpAndSettle();

      expect(
        tester.getRect(find.text('From 30 to 300')).bottom,
        lessThan(844 - 336),
      );
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    });

    for (final atTop in [false, true]) {
      testWidgets('offers a way back ${atTop ? 'at the top' : 'below'}', (
        tester,
      ) async {
        var undone = 0;
        await tester.pumpLook(page);
        toasts(tester).show(
          'Outro removed',
          action: 'Undo',
          onAction: () => undone++,
          atTop: atTop,
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 4));

        await tester.tap(find.text('Undo'));
        await tester.pumpAndSettle();

        expect(undone, 1);
        expect(find.text('Outro removed'), findsNothing);
      });
    }

    testWidgets('goes when it is no longer true, and leaves the next alone', (
      tester,
    ) async {
      final until = StreamController<void>.broadcast();
      addTearDown(until.close);
      await tester.pumpLook(page);
      toasts(tester).show('One', action: 'Undo', until: until.stream);
      await tester.pumpAndSettle();
      until.add(null);
      await tester.pumpAndSettle();
      expect(find.text('One'), findsNothing);

      toasts(tester).show('Two', action: 'Undo', until: until.stream);
      toasts(tester).show('Three');
      until.add(null);
      await tester.pumpAndSettle();
      expect(find.text('Three'), findsOneWidget);
      expect(until.hasListener, isFalse);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
    });

    testWidgets('lets the grid under a message at the top be touched', (
      tester,
    ) async {
      var touched = 0;
      await tester.pumpLook(
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => touched++,
          child: page,
        ),
      );
      toasts(tester).show('Moved', atTop: true);
      await tester.pumpAndSettle();
      await tester.tapAt(tester.getCenter(find.text('Moved')));

      expect(touched, 1);
    });

    testWidgets('does not slide when motion is reduced', (tester) async {
      await tester.pumpLook(page, stillPictures: true);
      toasts(tester).show('Saved');
      await tester.pump();
      final at = tester.getCenter(find.text('Saved'));
      await tester.pumpAndSettle();

      expect(tester.getCenter(find.text('Saved')), at);
      await tester.pump(const Duration(seconds: 3));
      await tester.pumpAndSettle();
      expect(find.text('Saved'), findsNothing);
    });

    testWidgets('speaks, and waits for a screen reader to reach the button', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await tester.pumpLook(page, screenReader: true);
      toasts(tester).show('Outro removed', action: 'Undo');
      await tester.pumpAndSettle();
      await tester.pump(const Duration(minutes: 1));

      final node = find.semantics.byLabel('Outro removed');
      expect(
        node.evaluate().single,
        isSemantics(isLiveRegion: true, hasDismissAction: true),
      );
      tester.semantics.dismiss(node);
      await tester.pumpAndSettle();

      expect(find.text('Outro removed'), findsNothing);
      semantics.dispose();
    });

    testWidgets('stops its clock with the app', (tester) async {
      await tester.pumpLook(page);
      toasts(tester).show('Saved');
      await tester.pump();
      // A clock that still ran would fail the test.
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('showNameDialog', () {
    late Future<String?> answer;

    Future<void> open(WidgetTester tester, {String name = 'Set'}) async {
      await tester.pumpLook(const Text('page'));
      answer = showNameDialog(
        context: tester.element(find.text('page')),
        title: 'Name the set',
        name: name,
        fieldLabel: 'Name',
        saveLabel: 'Save',
        cancelLabel: 'Cancel',
        emptyError: 'Type a name first.',
      );
      await tester.pumpAndSettle();
    }

    testWidgets('replaces the old name with what is typed', (tester) async {
      await open(tester);
      final field = tester.state<EditableTextState>(find.byType(EditableText));

      expect(field.textEditingValue.selection.textInside('Set'), 'Set');

      await tester.enterText(find.byType(TextField), '  Friday  ');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(await answer, 'Friday');
    });

    testWidgets('saves with the key of the keyboard', (tester) async {
      await open(tester);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      expect(await answer, 'Set');
    });

    testWidgets('asks again when there is no name', (tester) async {
      await open(tester, name: '');
      await tester.enterText(find.byType(TextField), '   ');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(find.text('Type a name first.'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      expect(await answer, isNull);
    });

    testWidgets('takes no more than $kNameLength characters', (tester) async {
      await open(tester);
      await tester.enterText(find.byType(TextField), 'a' * 50);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(await answer, 'a' * kNameLength);
    });

    testWidgets('shows its whole field above the keyboard of a phone on its '
        'side', (tester) async {
      const keyboard = 219.0;
      tester.useScreen(const Size(844, 390));
      tester.view.viewInsets = const FakeViewPadding(bottom: keyboard);
      await open(tester);

      final field = tester.getRect(find.byType(TextField));
      expect(field.bottom, lessThan(390 - keyboard));
      // No view it scrolls in cuts it.
      final views = find.ancestor(
        of: find.byType(TextField),
        matching: find.byType(Scrollable),
      );
      for (var i = 0; i < views.evaluate().length; i++) {
        final seen = tester.getRect(views.at(i));
        expect(seen.expandToInclude(field), seen);
      }

      await tester.ensureVisible(find.text('Save'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      expect(await answer, 'Set');
    });
  });

  group(CompanionDialog, () {
    Future<void> open(WidgetTester tester, {bool scrolls = true}) async {
      await tester.pumpLook(const Text('page'));
      showCompanionDialog<void>(
        context: tester.element(find.text('page')),
        builder: (_) => CompanionDialog(
          title: 'Pedals',
          closeLabel: 'Close',
          scrolls: scrolls,
          child: const SizedBox(height: 3000, child: Text('body')),
        ),
      ).ignore();
      await tester.pumpAndSettle();
    }

    final closers = <String, Future<void> Function(WidgetTester)>{
      'its cross': (tester) => tester.tap(
        find.byWidgetPredicate(
          (widget) =>
              widget is CompanionIcon && widget.icon == CompanionIcons.close,
        ),
      ),
      'a tap beside it': (tester) => tester.tapAt(const Offset(4, 4)),
      'the escape key': (tester) =>
          tester.sendKeyEvent(LogicalKeyboardKey.escape),
    };
    for (final MapEntry(key: name, value: close) in closers.entries) {
      testWidgets('is closed by $name', (tester) async {
        await open(tester);
        expect(find.text('body'), findsOneWidget);

        await close(tester);
        await tester.pumpAndSettle();

        expect(find.text('body'), findsNothing);
      });
    }

    testWidgets('scrolls what is too long, unless that scrolls by itself', (
      tester,
    ) async {
      await open(tester);
      final scroll = find.descendant(
        of: find.byType(CompanionDialog),
        matching: find.byElementPredicate(
          (element) =>
              element is StatefulElement &&
              element.state is ScrollableState &&
              (element.state as ScrollableState).position.maxScrollExtent > 0,
        ),
      );

      expect(scroll, findsOneWidget);
      expect(
        tester.getSize(find.byType(Dialog)).height,
        lessThanOrEqualTo(600),
      );

      await tester.pumpWidget(const SizedBox());
      await open(tester, scrolls: false);

      expect(scroll, findsNothing);
    });
  });
}
