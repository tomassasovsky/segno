import 'package:companion/l10n/l10n.dart';
import 'package:companion/outputs/outputs.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/helpers.dart';
import '../../sounds/pump_sounds.dart';
import '../../sounds/sounds_console.dart';
import '../routing.dart';

const Size _tablet = Size(1194, 834);
const Size _phone = Size(390, 844);

void main() {
  final l10n = lookupAppLocalizations(const Locale('en'));

  late SoundsConsole console;

  setUpAll(loadScreenshotFonts);

  Future<void> tap(WidgetTester tester, Finder what) async {
    await tester.ensureVisible(what);
    await tester.pump();
    await tester.tap(what);
    await tester.pumpAndSettle();
  }

  Finder square(String source, String output) => find.byWidgetPredicate(
    (widget) =>
        widget is CompanionTap &&
        widget.label == l10n.outputsPlaysIn(source, output),
  );

  bool isOn(WidgetTester tester, Finder what) =>
      tester.widget<CompanionTap>(what).toggled!;

  group(OutputsButton, () {
    setUp(() => console = SoundsConsole());

    testWidgets('is there as soon as the console has outputs, on a tablet', (
      tester,
    ) async {
      await tester.pumpSounds(console, size: _tablet);
      expect(find.text(l10n.outputsButton), findsNothing);
      expect(find.byType(PlaysInButton), findsNothing);

      console.route();
      await tester.pumpAndSettle();

      expect(find.text(l10n.outputsButton), findsOneWidget);
    });

    testWidgets('leaves its room to the sound on a phone', (tester) async {
      console.route();
      await tester.pumpSounds(console, size: _phone);

      expect(find.text(l10n.outputsButton), findsNothing);
      expect(find.byType(PlaysInButton), findsOneWidget);
    });
  });

  group(PlaysInButton, () {
    testWidgets('waits until the console says where the input plays', (
      tester,
    ) async {
      console = SoundsConsole()
        ..say(
          StateKeys.routing,
          const RoutingInfo(
            outputs: twoOutputs,
            plays: {
              'click': [0],
            },
          ),
        );
      await tester.pumpSounds(console, size: _tablet);
      expect(find.text(l10n.outputsNowhere), findsNothing);

      console.route();
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(PlaysInButton),
          matching: find.text('Main'),
        ),
        findsOneWidget,
      );
    });
  });

  group(OutputsTableDialog, () {
    setUp(() => console = SoundsConsole()..route());

    Future<void> open(WidgetTester tester) async {
      await tester.pumpSounds(console, size: _tablet);
      await tap(tester, find.text(l10n.outputsButton));
    }

    testWidgets('has a square for each source in each output', (tester) async {
      console.route(
        plays: const {
          'input:0': [0, 1],
          'track:7': [1],
        },
      );
      await open(tester);

      for (final (source, main, monitor) in [
        ('Vocal mic', true, true),
        ('Guitar', true, false),
        ('Track 8', false, true),
        (l10n.outputsBacking, true, false),
        (l10n.outputsClick, true, false),
      ]) {
        expect(isOn(tester, square(source, 'Main')), main, reason: source);
        expect(
          isOn(tester, square(source, 'Monitor')),
          monitor,
          reason: source,
        );
      }
    });

    testWidgets('changes one with a tap, and shows what the console made of '
        'it', (tester) async {
      await open(tester);
      await tap(tester, square('Track 3', 'Monitor'));

      expect(
        console.sent.single,
        const SetPlaysIn(source: 'track:2', output: 1, on: true),
      );

      console.route(
        plays: const {
          'track:2': [0, 1],
        },
      );
      await tester.pumpAndSettle();
      expect(isOn(tester, square('Track 3', 'Monitor')), isTrue);
    });

    testWidgets('goes away when the console closes its interface', (
      tester,
    ) async {
      await open(tester);
      console.route(outputs: const []);
      await tester.pumpAndSettle();

      expect(find.byType(OutputsTableDialog), findsNothing);
      expect(find.byType(PlaysInButton), findsNothing);
    });

    testWidgets('scrolls its squares sideways under their outputs when there '
        'are more than fit', (tester) async {
      console.route(outputs: manyOutputs(8));
      await tester.pumpSounds(
        console,
        size: _phone,
        view: const OutputsTableDialog(),
      );
      final last = manyOutputs(8).last.name;
      final name = find.text('Vocal mic');
      final before = tester.getTopLeft(name);

      await tester.ensureVisible(square('Vocal mic', last));
      await tester.pumpAndSettle();

      expect(tester.getTopLeft(name), before);
      expect(
        tester.getCenter(find.text(last)).dx,
        closeTo(tester.getCenter(square('Vocal mic', last)).dx, .1),
      );
      expect(find.text(last).hitTestable(), findsOneWidget);
    });

    for (final (size, textScale, outputs) in [
      (_tablet, 1.3, twoOutputs),
      (_phone, 1.0, twoOutputs),
      (const Size(360, 600), 1.3, twoOutputs),
      (const Size(932, 330), 1.0, twoOutputs),
      (_tablet, 1.3, manyOutputs(8)),
      (_phone, 1.3, manyOutputs(8)),
      (_phone, 2.0, manyOutputs(8)),
    ]) {
      testWidgets(
        'cuts no text of ${outputs.length} outputs at ${size.width.toInt()} by '
        '${size.height.toInt()} at a scale of $textScale, in Spanish',
        (tester) async {
          tester.platformDispatcher.textScaleFactorTestValue = textScale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          console.route(outputs: outputs);
          await tester.pumpSounds(
            console,
            size: size,
            locale: const Locale('es'),
            view: const OutputsTableDialog(),
          );

          expect(tester.takeException(), isNull);
          expect([
            for (final why in clippedTexts(tester))
              // What has scrolled away is whole all the same, and the table
              // may cut a name that the player gave.
              if (!why.contains('past the clip') &&
                  !why.contains('Vocal mic') &&
                  !why.contains('Front of house left'))
                why,
          ], isEmpty);
        },
      );
    }

    testWidgets('has room for a whole square beside the names at the largest '
        'letters', (tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpSounds(
        console,
        size: const Size(360, 600),
        view: const OutputsTableDialog(),
      );

      expect(tester.takeException(), isNull);
      final first = tester.getRect(square('Vocal mic', 'Main'));
      final room = tester.getRect(
        find
            .ancestor(
              of: square('Vocal mic', 'Main'),
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is SingleChildScrollView &&
                    widget.scrollDirection == Axis.horizontal,
              ),
            )
            .first,
      );
      expect(first.right, lessThanOrEqualTo(room.right + .1));
      expect(first.left, greaterThanOrEqualTo(room.left));
    });

    testWidgets('has squares that a finger can hit and a screen reader names', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      console.route(outputs: manyOutputs(8));
      await tester.pumpSounds(
        console,
        size: _phone,
        view: const OutputsTableDialog(),
      );
      await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
      await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
      handle.dispose();
    });
  });

  group(WhatPlaysDialog, () {
    setUp(() => console = SoundsConsole()..route());

    Finder tile(String source) => find.ancestor(
      of: find.text(source),
      matching: find.byType(CompanionTap),
    );

    testWidgets('has a tile for each source, and follows the console', (
      tester,
    ) async {
      console.route(
        plays: const {
          'input:0': [0, 1],
        },
      );
      await tester.pumpSounds(
        console,
        size: _tablet,
        view: const WhatPlaysDialog(output: 1),
      );

      expect(find.text(l10n.outputsPlays('Monitor')), findsOneWidget);
      for (final (source, plays) in [
        ('Vocal mic', true),
        ('Guitar', false),
        ('Track 8', false),
        (l10n.outputsBacking, false),
        (l10n.outputsClick, false),
      ]) {
        expect(isOn(tester, tile(source)), plays, reason: source);
      }

      await tap(tester, tile(l10n.outputsClick));
      expect(
        console.sent.single,
        const SetPlaysIn(source: 'click', output: 1, on: true),
      );
      console.route(
        plays: const {
          'click': [0, 1],
        },
      );
      await tester.pumpAndSettle();
      expect(isOn(tester, tile(l10n.outputsClick)), isTrue);
      expect(isOn(tester, tile('Vocal mic')), isFalse);
    });

    testWidgets('goes away with its output', (tester) async {
      await tester.pumpSounds(
        console,
        size: _tablet,
        view: Builder(
          builder: (context) => CompanionButton(
            label: 'Open',
            onPressed: () => WhatPlaysDialog.show(context, 1),
          ),
        ),
      );
      await tap(tester, find.text('Open'));
      expect(find.byType(WhatPlaysDialog), findsOneWidget);

      console.route(outputs: [twoOutputs.first]);
      await tester.pumpAndSettle();

      expect(find.byType(WhatPlaysDialog), findsNothing);
    });

    for (final (size, textScale) in const [
      (_tablet, 1.3),
      (_phone, 1.3),
      (Size(360, 600), 1.3),
    ]) {
      testWidgets(
        'cuts no text at ${size.width.toInt()} by ${size.height.toInt()} at a '
        'scale of $textScale, in Spanish',
        (tester) async {
          tester.platformDispatcher.textScaleFactorTestValue = textScale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          await tester.pumpSounds(
            console,
            size: size,
            locale: const Locale('es'),
            view: const WhatPlaysDialog(output: 0),
          );

          expect(tester.takeException(), isNull);
          expect([
            for (final why in clippedTexts(tester))
              if (!why.contains('past the clip')) why,
          ], isEmpty);
        },
      );
    }
  });

  group(WhereItPlaysDialog, () {
    setUp(() => console = SoundsConsole()..route());

    Finder card(String output) => find.ancestor(
      of: find.descendant(
        of: find.byType(WhereItPlaysDialog),
        matching: find.text(output),
      ),
      matching: find.byType(CompanionTap),
    );

    Finder button(String name, String outputs) =>
        find.bySemanticsLabel(l10n.outputsWhereNow(name, outputs));

    testWidgets('opens from the outputs under the speaker, and both follow '
        'the console', (tester) async {
      await tester.pumpSounds(console, size: _tablet);
      await tap(tester, button('Vocal mic', 'Main'));

      expect(find.text(l10n.outputsWhere('Vocal mic')), findsOneWidget);
      expect(isOn(tester, card('Main')), isTrue);
      expect(isOn(tester, card('Monitor')), isFalse);
      expect(
        find.text(l10n.outputsNobody('Vocal mic')).hitTestable(),
        findsNothing,
      );

      await tap(tester, card('Monitor'));
      expect(
        console.sent.single,
        const SetPlaysIn(source: 'input:0', output: 1, on: true),
      );
      console.route(
        plays: const {
          'input:0': [0, 1],
        },
      );
      await tester.pumpAndSettle();
      expect(isOn(tester, card('Monitor')), isTrue);

      await tap(tester, find.bySemanticsLabel(l10n.close));
      expect(find.text('Main + Monitor'), findsOneWidget);
    });

    testWidgets('says that nobody hears it, and keeps its size', (
      tester,
    ) async {
      await tester.pumpSounds(console, size: _phone);
      await tester.tapTile('Track 1');
      await tap(tester, find.byType(PlaysInButton));
      final size = tester.getSize(find.byType(CompanionDialog));

      console.route(plays: const {'track:0': []});
      await tester.pumpAndSettle();

      expect(
        find.text(l10n.outputsNobody('Track 1')).hitTestable(),
        findsOneWidget,
      );
      expect(tester.getSize(find.byType(CompanionDialog)), size);
      expect(find.text(l10n.outputsNowhere), findsOneWidget);
    });

    testWidgets('goes away with an input that is unplugged', (tester) async {
      await tester.pumpSounds(console, size: _tablet);
      await tap(tester, button('Vocal mic', 'Main'));
      console
        ..plugIn([1])
        ..say(
          StateKeys.routing,
          const RoutingInfo(
            outputs: twoOutputs,
            plays: {
              'input:1': [0],
            },
          ),
        );
      await tester.pumpAndSettle();

      expect(find.byType(WhereItPlaysDialog), findsNothing);
      expect(button('Guitar', 'Main'), findsOneWidget);
    });

    testWidgets('sets when an input is heard live', (tester) async {
      console.listen();
      await tester.pumpSounds(console, size: _tablet);
      await tap(tester, button('Vocal mic', 'Main'));
      expect(find.text(l10n.outputsHear), findsOneWidget);
      expect(find.text(l10n.outputsThrough), findsNothing);

      await tap(tester, find.text(l10n.outputsHearRecording));
      expect(
        console.edits.single.to,
        const SetInputHeard(input: 0, heard: InputHeard.auto),
      );

      console.input(0, name: 'Vocal mic', heard: InputHeard.auto);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<CompanionSegmented<InputHeard>>(
              find.byType(CompanionSegmented<InputHeard>),
            )
            .selected,
        InputHeard.auto,
      );
    });

    testWidgets('sets what goes through the pedals of a track, says what that '
        'does and keeps its size', (tester) async {
      console.listen();
      await tester.pumpSounds(console, size: _phone);
      await tester.tapTile('Track 1');
      await tap(tester, find.byType(PlaysInButton));
      expect(find.text(l10n.outputsHear), findsNothing);
      final size = tester.getSize(find.byType(CompanionDialog));

      for (final (mode, word, help) in [
        (
          MonitorThrough.armed,
          l10n.outputsThroughArmed,
          l10n.outputsThroughArmedHelp,
        ),
        (
          MonitorThrough.recording,
          l10n.outputsThroughRecording,
          l10n.outputsThroughRecordingHelp,
        ),
        (
          MonitorThrough.off,
          l10n.outputsThroughOff,
          l10n.outputsThroughOffHelp,
        ),
      ]) {
        await tap(tester, find.text(word));
        expect(
          console.edits.last.to,
          SetMonitorThrough(channel: 0, mode: mode),
        );
        console.listen(through: {0: mode});
        await tester.pumpAndSettle();

        expect(
          [
            l10n.outputsThroughOffHelp,
            l10n.outputsThroughArmedHelp,
            l10n.outputsThroughRecordingHelp,
          ].where(
            (text) => find.text(text).hitTestable().evaluate().isNotEmpty,
          ),
          [help],
        );
        expect(tester.getSize(find.byType(CompanionDialog)), size);
      }
    });

    testWidgets('offers neither to a console that does not say how it '
        'listens', (tester) async {
      await tester.pumpSounds(console, size: _tablet);
      await tap(tester, button('Vocal mic', 'Main'));

      expect(find.text(l10n.outputsHear), findsNothing);
    });

    for (final source in const [PlaySource.input(0), PlaySource.track(0)]) {
      for (final (size, textScale) in const [
        (_tablet, 1.3),
        (_phone, 1.3),
        (Size(360, 600), 1.3),
        (_phone, 2.0),
      ]) {
        testWidgets(
          'cuts no text for ${source.kind.name} at ${size.width.toInt()} by '
          '${size.height.toInt()} at a scale of $textScale, in Spanish',
          (tester) async {
            final handle = tester.ensureSemantics();
            tester.platformDispatcher.textScaleFactorTestValue = textScale;
            addTearDown(
              tester.platformDispatcher.clearTextScaleFactorTestValue,
            );
            console.listen();
            await tester.pumpSounds(
              console,
              size: size,
              locale: const Locale('es'),
              view: WhereItPlaysDialog(source: source),
            );

            expect(tester.takeException(), isNull);
            expect([
              for (final why in clippedTexts(tester))
                if (!why.contains('past the clip')) why,
            ], isEmpty);
            await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
            await expectLater(
              tester,
              meetsGuideline(labeledTapTargetGuideline),
            );
            handle.dispose();
          },
        );
      }
    }
  });
}
