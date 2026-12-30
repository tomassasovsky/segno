import 'dart:async';
import 'dart:math' as math;

import 'package:bloc_test/bloc_test.dart';
import 'package:companion/connect/connect.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/takes/takes.dart';
import 'package:companion/takes/view/edited_wave.dart';
import 'package:companion/takes/view/trim_end.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:console_repository/console_repository.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:takes_repository/takes_repository.dart';

import '../../helpers/helpers.dart';
import '../drawn_files.dart';
import '../scripted_takes.dart';

class _MockLinkCubit extends MockCubit<LinkState> implements LinkCubit;

const _wide = Size(1194, 834);
const _phone = Size(390, 844);

final AppLocalizations _l10n = lookupAppLocalizations(const Locale('en'));

void main() {
  group(TakesPage, () {
    late TakesConsole console;
    late ScriptedTakes takes;
    late WritingEdits edits;

    setUp(() {
      edits = WritingEdits(take: drawnFiles(), pictureOf: drawnPicture);
      console = TakesConsole([
        item('a', name: 'Paper Lanterns', at: DateTime.now()),
        item('b', name: 'Night Bus'),
      ]);
      takes = ScriptedTakes()..bytes = 92000000;
    });

    Future<void> pumpPage(
      WidgetTester tester, {
      Size size = _wide,
      bool isShown = true,
      Locale? locale,
    }) async {
      tester.useScreen(size);
      final link = _MockLinkCubit();
      when(() => link.state).thenReturn(const LinkState());
      await tester.pumpApp(
        locale: locale,
        repositories: TestRepositories(
          console: console,
          takes: takes,
          edits: edits,
        ),
        MultiBlocProvider(
          providers: [
            BlocProvider<LinkCubit>.value(value: link),
            BlocProvider(
              create: (_) => DownloadCubit(console: console, takes: takes),
            ),
          ],
          child: TickerMode(enabled: isShown, child: const TakesPage()),
        ),
      );
      await tester.pump();
      await tester.pump();
    }

    /// Ends the page, so that nothing waits for the picture any more.
    Future<void> close(WidgetTester tester) =>
        tester.pumpWidget(const SizedBox());

    Finder button(String label) =>
        find.widgetWithText(CompanionPlayButton, label);

    bool isEnabled(WidgetTester tester, String label) =>
        tester
            .widget<CompanionButton>(
              find.widgetWithText(CompanionButton, label),
            )
            .onPressed !=
        null;

    group('on a wide screen', () {
      testWidgets('shows the newest take beside the list, and another after a '
          'tap', (tester) async {
        await pumpPage(tester);
        expect(find.text('Paper Lanterns'), findsNWidgets(2));
        expect(find.text('Today, 2 min'), findsNWidgets(2));

        await tester.tap(find.text('Night Bus'));
        await tester.pump();
        expect(find.text('Night Bus'), findsNWidgets(2));
        await close(tester);
      });

      testWidgets('says of the open take that it was deleted', (tester) async {
        await pumpPage(tester);
        await tester.tap(find.text('Night Bus'));
        await tester.pump();
        console.list([item('a')]);
        await tester.pump();
        await tester.pump();
        expect(find.text(_l10n.takesGone), findsOneWidget);
        expect(button('Listen'), findsNothing);
        await close(tester);
      });
    });

    group('the take that plays', () {
      setUp(() => takes.keep([localTake('a')]));

      testWidgets('goes on when a newer one comes', (tester) async {
        await pumpPage(tester);
        await tester.tap(button('Listen'));
        await tester.pump();
        console.list([item('new'), item('a', name: 'Paper Lanterns')]);
        await tester.pump();
        await tester.pump();

        expect(button('Stop'), findsOneWidget);
        expect(find.text('Paper Lanterns'), findsNWidgets(2));
        expect(takes.calls, isNot(contains('pause')));
        await close(tester);
      });

      testWidgets('goes on when the screen is turned', (tester) async {
        await pumpPage(tester);
        await tester.tap(button('Listen'));
        await tester.pump();

        for (final size in [_phone, _wide]) {
          tester.useScreen(size);
          await tester.pump();
          await tester.pump();
          expect(button('Stop'), findsOneWidget);
        }
        expect(takes.calls, isNot(contains('pause')));
        await close(tester);
      });
    });

    group('on a phone', () {
      testWidgets('shows the list, then the take, and goes back with the '
          'button and with the system', (tester) async {
        await pumpPage(tester, size: _phone);
        expect(button('Listen'), findsNothing);

        for (final back in [
          () => tester.tap(find.bySemanticsLabel('Back to takes')),
          () => tester.binding.handlePopRoute(),
        ]) {
          await tester.tap(find.text('Paper Lanterns'));
          await tester.pump();
          expect(button('Listen'), findsOneWidget);
          expect(find.text('Night Bus'), findsNothing);
          await back();
          await tester.pump();
          expect(find.text('Night Bus'), findsOneWidget);
        }
        await close(tester);
      });

      testWidgets('going back stops the sound', (tester) async {
        takes.keep([localTake('a')]);
        await pumpPage(tester, size: _phone);
        await tester.tap(find.text('Paper Lanterns'));
        await tester.pump();
        await tester.tap(button('Listen'));
        await tester.pump();
        expect(button('Stop'), findsOneWidget);

        await tester.tap(find.bySemanticsLabel('Back to takes'));
        await tester.pump();
        expect(takes.calls.last, 'pause');
        await close(tester);
      });
    });

    testWidgets('stops the sound when another tab shows', (tester) async {
      takes.keep([localTake('a')]);
      await pumpPage(tester);
      await tester.tap(button('Listen'));
      await tester.pump();
      expect(button('Stop'), findsOneWidget);

      await pumpPage(tester, isShown: false);
      expect(takes.calls.last, 'pause');
      expect(button('Listen'), findsOneWidget);
      await close(tester);
    });

    testWidgets('keeps a star, and shows only those with one', (tester) async {
      final semantics = tester.ensureSemantics();
      await pumpPage(tester);
      await tester.tap(find.bySemanticsLabel('Keep Night Bus'));
      expect(takes.calls.last, 'setKept b true');

      await tester.tap(find.text('Kept'));
      await tester.pump();
      expect(find.text(_l10n.takesNoneKept), findsOneWidget);

      takes.keep([localTake('b', files: null, kept: true)]);
      await tester.pump();
      await tester.pump();
      expect(find.text('Night Bus'), findsOneWidget);
      expect(find.text(_l10n.takesStarsHere), findsOneWidget);
      semantics.dispose();
      await close(tester);
    });

    testWidgets('tells in the list how each take is', (tester) async {
      console.list([
        for (final id in ['a', 'b', 'c']) item(id),
      ]);
      takes
        ..keep([
          localTake('b'),
          localTake(
            'c',
            files: null,
            balance: const TakeBalance(tracks: {0: .5}),
          ),
        ])
        ..come(comingTake('a'));
      await pumpPage(tester, size: _phone);
      expect(find.text('2 min · Downloading'), findsOneWidget);
      expect(find.text('2 min · Downloaded'), findsOneWidget);
      expect(find.text('2 min · Balance fixed'), findsOneWidget);
      await close(tester);
    });

    group('without takes', () {
      testWidgets('says so when the console has none', (tester) async {
        console.list([]);
        await pumpPage(tester);
        expect(find.text(_l10n.takesNone), findsOneWidget);
      });

      testWidgets('asks for the console when it is off', (tester) async {
        console = TakesConsole()..link(ConsoleLinkStatus.lost);
        await pumpPage(tester);
        expect(find.text(_l10n.takesOff), findsOneWidget);
      });

      testWidgets('says nothing while it may still tell', (tester) async {
        console = TakesConsole();
        await pumpPage(tester);
        expect(find.text(_l10n.takesOff), findsNothing);
        expect(find.text(_l10n.takesNone), findsNothing);
      });
    });

    group('the open take', () {
      testWidgets('says how much comes first, and then how far it is', (
        tester,
      ) async {
        await pumpPage(tester);
        expect(
          find.text('Listening first brings 92 MB to this device'),
          findsOneWidget,
        );
        await tester.tap(button('Listen'));
        expect(takes.calls.last, 'get a mix Paper Lanterns');

        takes.come(comingTake('a'));
        await tester.pump();
        await tester.pump();
        expect(find.text('12 MB of 92 MB'), findsOneWidget);
        expect(button('Stop'), findsOneWidget);
        await close(tester);
      });

      for (final (halt, words) in [
        (DownloadHalt.recording, 'Waits while Segno records'),
        (DownloadHalt.console, 'Waiting for Segno to be switched on'),
        (
          DownloadHalt.space,
          'This take needs 92 MB and did not fit on this device',
        ),
        (DownloadHalt.gone, 'Segno does not have this take any more.'),
      ]) {
        testWidgets('says why nothing comes: ${halt.name}', (tester) async {
          takes.come(comingTake('a', halt: halt));
          await pumpPage(tester);
          expect(find.text(words), findsOneWidget);
          await close(tester);
        });
      }

      testWidgets('says that the console has no tracks of it', (tester) async {
        console.list([item('a', stems: StemsStatus.none)]);
        await pumpPage(tester);
        expect(find.text(_l10n.takesNoTracks), findsOneWidget);
        expect(isEnabled(tester, 'Edit'), isFalse);
        await close(tester);
      });

      testWidgets('says that its tracks are still being made ready', (
        tester,
      ) async {
        console.list([item('a', stems: StemsStatus.coming)]);
        await pumpPage(tester);
        expect(find.text(_l10n.takesComing), findsOneWidget);
        expect(isEnabled(tester, 'Edit'), isFalse);
        expect(find.text(_l10n.takesBalance), findsNothing);
        expect(button('Listen'), findsOneWidget);
        await close(tester);
      });

      testWidgets('says that it is only on this device any more', (
        tester,
      ) async {
        console.list([]);
        takes.keep([localTake('a')]);
        await pumpPage(tester);
        expect(find.text(_l10n.takesOnlyHere), findsOneWidget);
        await close(tester);
      });

      testWidgets('says why there is no picture', (tester) async {
        console.transport();
        await pumpPage(tester);
        expect(find.text(_l10n.takesPicturePlaying), findsOneWidget);

        console.rig(takeArmed: true);
        await tester.pump();
        await tester.pump();
        expect(find.text(_l10n.takesPictureRecording), findsOneWidget);
        await close(tester);
      });

      testWidgets('cannot be heard without the console, unless it is here', (
        tester,
      ) async {
        console.link(ConsoleLinkStatus.lost);
        takes.keep([localTake('b')]);
        await pumpPage(tester);
        expect(find.text(_l10n.takesListenOff), findsOneWidget);
        expect(
          tester.widget<CompanionPlayButton>(button('Listen')).onPressed,
          isNull,
        );

        await tester.tap(find.text('Night Bus'));
        await tester.pump();
        expect(find.text(_l10n.takesListenOff), findsNothing);
        await tester.tap(button('Listen'));
        await tester.pump();
        expect(takes.calls.last, 'listen b 0');
        await close(tester);
      });

      testWidgets('says that this device cannot play it', (tester) async {
        takes
          ..keep([localTake('a')])
          ..unplayable = const TakePlayerException('/takes/a/master.wav');
        await pumpPage(tester);
        await tester.tap(button('Listen'));
        await tester.pump();
        await tester.pump();
        expect(find.text(_l10n.takesUnplayable), findsOneWidget);
        await close(tester);
      });
    });

    group('the waveform', () {
      setUp(
        () => takes
          ..picture = Uint8List(kPeakCount)
          ..keep([
            localTake(
              'a',
              trim: const TakeStretch(from: 48000 * 30, to: 48000 * 130),
            ),
          ]),
      );

      Finder wave() => find.byWidgetPredicate(
        (widget) => widget is CompanionDrag && widget.label == _l10n.takesPlace,
      );

      testWidgets('plays from where it is tapped, in the trim', (tester) async {
        await pumpPage(tester);
        final area = tester.getRect(wave());
        await tester.tapAt(area.center);
        await tester.pump();
        expect(takes.calls.last, 'listen a 35');

        // Before the trim is its start.
        await tester.tapAt(area.centerLeft + const Offset(20, 0));
        await tester.pump();
        expect(takes.calls.last, 'listen a 0');
        await close(tester);
      });

      testWidgets('plays from where a drag ends', (tester) async {
        await pumpPage(tester);
        final width = tester.getSize(wave()).width;
        final finger = await tester.startGesture(tester.getCenter(wave()));
        await finger.moveBy(const Offset(10, 0));
        await finger.moveBy(Offset(width / 4, 0));
        await tester.pump();
        expect(takes.calls, isNot(contains(startsWith('listen'))));
        await finger.up();
        await tester.pump();
        // A quarter of 130 s from the start of the trim, as the value goes on
        // from where it was, and the few pixels before that.
        expect(
          takes.calls.last,
          isIn(['listen a 32', 'listen a 33', 'listen a 34']),
        );
        await close(tester);
      });

      testWidgets('goes as far as a finger that drifts far down', (
        tester,
      ) async {
        await pumpPage(tester);
        final width = tester.getSize(wave()).width;
        final finger = await tester.startGesture(tester.getCenter(wave()));
        await finger.moveBy(const Offset(10, 0));
        await finger.moveBy(Offset(width / 4, 300));
        await finger.up();
        await tester.pump();

        // As far as without the drift.
        expect(
          takes.calls.last,
          isIn(['listen a 32', 'listen a 33', 'listen a 34']),
        );
        await close(tester);
      });

      testWidgets('goes on with the keyboard and a screen reader', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        await pumpPage(tester);
        final node = tester.getSemantics(wave());
        expect(node.label, 'Place in the take');
        expect(node.value, '0:00 of 1:40');
        tester.semantics.increase(find.semantics.byLabel('Place in the take'));
        await tester.pump();
        expect(takes.calls.last, 'listen a 6');
        semantics.dispose();
        await close(tester);
      });

      testWidgets('has the time under it, which follows the sound', (
        tester,
      ) async {
        await pumpPage(tester);
        await tester.tap(button('Listen'));
        await tester.pump();
        takes.hear(const Duration(seconds: 62));
        await tester.pump();
        await tester.pump();
        expect(find.text('1:02 of 1:40'), findsOneWidget);

        takes.hear(null);
        await tester.pump();
        await tester.pump();
        expect(find.text('0:00 of 1:40'), findsOneWidget);
        expect(button('Listen'), findsOneWidget);
        await close(tester);
      });
    });

    group('the download dialog', () {
      Future<void> open(WidgetTester tester) async {
        await pumpPage(tester);
        await tester.tap(find.text('Edit'));
        await tester.pump();
        await tester.pump();
      }

      testWidgets('says how much comes, and then how far it is', (
        tester,
      ) async {
        await open(tester);
        expect(find.text(_l10n.takesDownloadTitle), findsOneWidget);
        expect(find.text('92 MB'), findsOneWidget);

        await tester.tap(find.widgetWithText(CompanionButton, 'Download').last);
        expect(takes.calls.last, 'get a everyTrack Paper Lanterns');
        takes.come(comingTake('a', files: TakeFiles.everyTrack));
        await tester.pump();
        await tester.pump();
        expect(find.text('12 MB of 92 MB'), findsWidgets);
        expect(find.text(_l10n.takesKeepOpen), findsOneWidget);

        await tester.tap(find.text('Stop'));
        await tester.pump();
        await tester.pump();
        expect(takes.calls, contains('stopDownload'));
        expect(find.text(_l10n.takesKeepOpen), findsNothing);
        await close(tester);
      });

      testWidgets('does not start before the size is known', (tester) async {
        takes.bytes = null;
        await open(tester);
        expect(
          tester
              .widget<CompanionButton>(
                find.widgetWithText(CompanionButton, 'Download').last,
              )
              .onPressed,
          isNull,
        );
        await close(tester);
      });

      testWidgets('asks for the console when it is off', (tester) async {
        console.link(ConsoleLinkStatus.lost);
        await open(tester);
        expect(find.text(_l10n.takesDownloadOff), findsOneWidget);
        await close(tester);
      });

      for (final (stems, text) in [
        (StemsStatus.coming, _l10n.takesComing),
        (StemsStatus.none, _l10n.takesNoTracks),
      ]) {
        testWidgets('says why the tracks cannot come: ${stems.name}', (
          tester,
        ) async {
          // The mix is here, and the console has not said more yet.
          console = TakesConsole()..link(ConsoleLinkStatus.lost);
          takes.keep([localTake('a')]);
          await open(tester);
          console
            ..list([item('a', stems: stems)])
            ..link(ConsoleLinkStatus.online);
          await tester.pump();
          await tester.pump();
          expect(
            find.descendant(
              of: find.byType(CompanionDialog),
              matching: find.text(text),
            ),
            findsOneWidget,
          );
          expect(isEnabled(tester, 'Download'), isFalse);
          await close(tester);
        });
      }

      testWidgets('waits after another recording, and can be left', (
        tester,
      ) async {
        takes.come(comingTake('a', files: TakeFiles.everyTrack));
        await open(tester);
        takes.come(comingTake('b'));
        await tester.pump();
        await tester.pump();
        expect(find.text(_l10n.takesDownloadQueued), findsOneWidget);
        await tester.tap(find.text('Stop'));
        await tester.pump();
        expect(find.text(_l10n.takesDownloadQueued), findsNothing);
        expect(takes.calls, isNot(contains('stopDownload')));
        await close(tester);
      });

      testWidgets('closes only itself when it is closed as they come', (
        tester,
      ) async {
        await open(tester);
        takes.come(comingTake('a', files: TakeFiles.everyTrack));
        await tester.pump();
        await tester.pump();
        // Both before the next frame.
        await tester.tap(find.bySemanticsLabel(_l10n.close));
        takes
          ..keep([localTake('a', files: TakeFiles.everyTrack)])
          ..come(null);
        await tester.idle();
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.byType(TakesPage), findsOneWidget);
        await tester.pump(const Duration(seconds: 3));
        await tester.pump(const Duration(seconds: 1));
        await close(tester);
      });

      testWidgets('closed before, a message says that the tracks are here', (
        tester,
      ) async {
        await open(tester);
        takes.come(comingTake('a', files: TakeFiles.everyTrack));
        await tester.pump();
        await tester.tap(find.bySemanticsLabel(_l10n.close));
        await tester.pump();
        takes
          ..keep([localTake('a', files: TakeFiles.everyTrack)])
          ..come(null);
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text(_l10n.takesDownloadDone), findsOneWidget);
        await tester.pump(const Duration(seconds: 3));
        await tester.pump(const Duration(seconds: 1));
        await close(tester);
      });
    });

    group('the ends', () {
      setUp(() => takes.keep([localTake('a')]));

      testWidgets('trim the take under a finger that begins beside the '
          'picture', (tester) async {
        await pumpPage(tester);
        expect(
          find.text('Drag the ends to trim · 0:00 to 2:10', findRichText: true),
          findsOneWidget,
        );
        final picture = tester.getRect(
          find.byWidgetPredicate(
            (widget) =>
                widget is CompanionDrag && widget.label == _l10n.takesPlace,
          ),
        );
        final finger = await tester.startGesture(
          picture.centerLeft - const Offset(20, 0),
        );
        await finger.moveBy(const Offset(5, 0));
        // It drifts far down on its way, and the end stays under it.
        await finger.moveBy(Offset(picture.width / 2 - 5, 300));
        await tester.pump();
        expect(
          find.textContaining('to 2:10', findRichText: true),
          findsOneWidget,
        );
        expect(takes.calls, isNot(contains(startsWith('setTrim'))));
        await finger.up();
        await tester.pump();
        await tester.pump();
        final from = int.parse(
          takes.calls
              .firstWhere((call) => call.startsWith('setTrim'))
              .split(' ')[2],
        );
        // Half of 130 s.
        expect(from / 48000, closeTo(65, 1));
        await close(tester);
      });

      testWidgets('move with a screen reader', (tester) async {
        final semantics = tester.ensureSemantics();
        await pumpPage(tester);
        tester.semantics.decrease(find.semantics.byLabel(_l10n.takesEndsAt));
        await tester.pump();
        expect(takes.calls.last, startsWith('setTrim a 0'));
        semantics.dispose();
        await close(tester);
      });
    });

    group('the balance', () {
      testWidgets('needs every track, and gets them', (tester) async {
        await pumpPage(tester);
        expect(find.text(_l10n.takesBalanceNeeds), findsOneWidget);
        await tester.tap(find.text('Download'));
        await tester.pump();
        expect(find.text(_l10n.takesDownloadTitle), findsOneWidget);

        // There is no router here: opening Edit would fail.
        takes.come(comingTake('a', files: TakeFiles.everyTrack));
        await tester.pump();
        takes
          ..keep([localTake('a', files: TakeFiles.everyTrack)])
          ..come(null);
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.text(_l10n.takesDownloadTitle), findsNothing);
        expect(find.byType(LevelFader), findsNWidgets(8));
        await close(tester);
      });

      testWidgets('has a fader for each track, and goes back to how it was', (
        tester,
      ) async {
        takes.keep([localTake('a', files: TakeFiles.everyTrack)]);
        await pumpPage(tester);
        expect(find.byType(LevelFader), findsNWidgets(8));
        expect(isEnabled(tester, 'As it was'), isFalse);

        await tester.drag(
          find.byType(LevelFader).first,
          const Offset(0, 60),
          warnIfMissed: false,
        );
        await tester.pump();
        await tester.pump();
        final moved = takes.balanceOf('a');
        expect(moved.tracks[0], lessThan(1));

        await tester.tap(find.text('As it was'));
        await tester.pump();
        expect(takes.balanceOf('a').isAsPlayed, isTrue);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(find.text('Undo'));
        await tester.pump();
        expect(takes.balanceOf('a'), moved);
        await tester.pump(const Duration(seconds: 1));
        await close(tester);
      });

      testWidgets('moves with the take only while it plays', (tester) async {
        takes.keep([
          localTake(
            'a',
            files: TakeFiles.everyTrack,
            trim: const TakeStretch(from: 48000 * 13, to: 48000 * 130),
          ),
        ]);
        await pumpPage(tester);
        LoopSound? sound() =>
            tester.widget<LevelFader>(find.byType(LevelFader).first).loop;
        expect(sound(), isNull);

        await tester.tap(button('Listen'));
        await tester.pump();
        takes.hear(const Duration(seconds: 52));
        await tester.pump();
        await tester.pump();
        // The trim begins 13 s into the 130 s of the take.
        expect(sound()!.position(), closeTo(.5, .001));
        expect(sound()!.repeats, isFalse);

        takes.hear(null);
        await tester.pump();
        await tester.pump();
        expect(sound(), isNull);
        await close(tester);
      });

      testWidgets('a double tap puts one track back', (tester) async {
        takes.keep([
          localTake(
            'a',
            files: TakeFiles.everyTrack,
            balance: const TakeBalance(tracks: {0: .25}),
          ),
        ]);
        await pumpPage(tester);
        final fader = tester.getCenter(find.byType(LevelFader).first);
        await tester.tapAt(fader);
        await tester.pump(const Duration(milliseconds: 100));
        await tester.tapAt(fader);
        await tester.pump();
        expect(takes.balanceOf('a').isAsPlayed, isTrue);
        await close(tester);
      });

      testWidgets('says that the files cannot be read', (tester) async {
        edits = WritingEdits();
        takes.keep([localTake('a', files: TakeFiles.everyTrack)]);
        await pumpPage(tester);
        expect(find.text(_l10n.takesUnreadable), findsOneWidget);
        await close(tester);
      });
    });

    group('Send', () {
      Future<void> open(WidgetTester tester) async {
        await pumpPage(tester);
        await tester.tap(find.text('Send'));
        await tester.pump();
        await tester.pump();
        await tester.pump();
      }

      Finder send() => find.widgetWithText(CompanionButton, 'Send').last;

      testWidgets('writes what is chosen, says how far it is, and closes when '
          'the share menu is gone', (tester) async {
        takes.keep([
          localTake(
            'a',
            files: TakeFiles.everyTrack,
            trim: const TakeStretch(from: 0, to: 48000 * 100),
            balance: const TakeBalance(tracks: {0: .5}),
          ),
        ]);
        await open(tester);
        expect(find.text('Send Paper Lanterns'), findsOneWidget);
        expect(find.text('1:40, trimmed, with your balance'), findsOneWidget);
        await tester.tap(find.text(_l10n.takesSendTracks));
        await tester.pump();
        await tester.tap(send());
        await tester.pump();
        expect(edits.written.single.kind, MixdownKind.everyTrack);

        edits.writing!.add(const Mixdown(progress: .25));
        await tester.pump();
        await tester.pump();
        expect(find.text('Getting it ready: 25%'), findsOneWidget);

        edits.writing!.add(const Mixdown(progress: 1, files: ['/x.wav']));
        await tester.pump();
        await tester.pump();
        expect(takes.shared, ['/x.wav']);
        expect(find.text('Send Paper Lanterns'), findsNothing);
        await close(tester);
      });

      testWidgets('closes only itself when the console goes away just then', (
        tester,
      ) async {
        final sharing = Completer<void>();
        takes
          ..keep([localTake('a')])
          ..onShare = () => sharing.future;
        await open(tester);
        await tester.tap(send());
        await tester.pump();
        edits.writing!.add(const Mixdown(progress: 1, files: ['/x.wav']));
        await tester.pump();

        // Both before the next frame.
        sharing.complete();
        await tester.idle();
        console.link(ConsoleLinkStatus.lost);
        await tester.idle();
        await tester.pump();
        // A page takes a while to go.
        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
        expect(find.text('Send Paper Lanterns'), findsNothing);
        expect(find.byType(TakesPage), findsOneWidget);
        await close(tester);
      });

      testWidgets('closes only itself when it is closed as it is done', (
        tester,
      ) async {
        final sharing = Completer<void>();
        takes
          ..keep([localTake('a')])
          ..onShare = () => sharing.future;
        await open(tester);
        await tester.tap(send());
        await tester.pump();
        edits.writing!.add(const Mixdown(progress: 1, files: ['/x.wav']));
        await tester.pump();

        // Both before the next frame.
        await tester.tap(find.bySemanticsLabel(_l10n.close));
        sharing.complete();
        await tester.idle();
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('Send Paper Lanterns'), findsNothing);
        expect(find.byType(TakesPage), findsOneWidget);
        await close(tester);
      });

      testWidgets('cannot give every track of a take that is only on the '
          'console, and says what comes first', (tester) async {
        await open(tester);
        expect(
          find.text('Sending first brings 92 MB to this device'),
          findsOneWidget,
        );
        expect(find.text(_l10n.takesSendNeedsTracks), findsOneWidget);
        await tester.tap(find.text(_l10n.takesSendTracks), warnIfMissed: false);
        await tester.pump();
        await tester.tap(send());
        expect(takes.calls.last, 'get a mix Paper Lanterns');
        await close(tester);
      });

      testWidgets('says why it did not work', (tester) async {
        takes.keep([localTake('a')]);
        await open(tester);
        await tester.tap(send());
        await tester.pump();
        edits.writing!.addError(const MixdownException('/x.wav'));
        await tester.pump();
        await tester.pump();
        expect(find.text(_l10n.takesSendNoRoom), findsOneWidget);
        await close(tester);
      });

      testWidgets('asks for the console when it is off', (tester) async {
        console.link(ConsoleLinkStatus.lost);
        await open(tester);
        expect(find.text(_l10n.takesSendOff), findsOneWidget);
        expect(tester.widget<CompanionButton>(send()).onPressed, isNull);
        await close(tester);
      });
    });

    group('a take with an edit', () {
      // Without its first ten seconds.
      final edit = asPlayed(drawnFiles()).cutPart(0);

      setUp(() {
        edits.edit = edit;
        takes.keep([
          localTake(
            'a',
            files: TakeFiles.everyTrack,
            balance: const TakeBalance(tracks: {0: .5}),
          ),
        ]);
      });

      Future<void> open(WidgetTester tester) async {
        await pumpPage(tester);
        await tester.pump();
        await tester.pump();
      }

      LevelFader drums(WidgetTester tester) =>
          tester.widget(find.byType(LevelFader).first);

      testWidgets('shows the edit, or the take as it was played', (
        tester,
      ) async {
        await open(tester);
        expect(find.text('0:00 of 2:00'), findsOneWidget);
        expect(find.text(_l10n.takesNeverChanged), findsOneWidget);
        expect(find.byType(TrimEnd), findsNothing);
        expect(drums(tester).text, '0.0 dB');

        await tester.tap(find.text(_l10n.takesAsPlayed));
        await tester.pump();
        expect(find.text('0:00 of 2:10'), findsOneWidget);
        expect(find.text(_l10n.takesNeverChanged), findsNothing);
        expect(find.byType(TrimEnd), findsNWidgets(2));
        expect(drums(tester).text, '−6.0 dB');
        await close(tester);
      });

      testWidgets('plays what shows, and only one of them', (tester) async {
        await open(tester);
        await tester.tap(button('Listen'));
        await tester.pump();
        edits.heardAt(4.5);
        await tester.pump();
        await tester.pump();
        expect(find.text('0:45 of 2:00'), findsOneWidget);

        await tester.tap(find.text(_l10n.takesAsPlayed));
        await tester.pump();
        expect(button('Listen'), findsOneWidget);
        await tester.tap(button('Listen'));
        await tester.pump();
        expect(takes.calls.last, 'listen a 0');
        await tester.tap(find.text(_l10n.takesEdited).last);
        await tester.pump();
        expect(takes.calls.last, 'pause');
        expect(find.text('0:45 of 2:00'), findsOneWidget);
        await close(tester);
      });

      testWidgets('moves the faders with the edit while it plays', (
        tester,
      ) async {
        await open(tester);
        LoopSound? sound() => drums(tester).loop;
        expect(sound(), isNull);

        await tester.tap(button('Listen'));
        await tester.pump();
        edits.heardAt(4.5);
        await tester.pump();
        await tester.pump();
        final playing = sound()!;
        expect(playing.isPlaying, isTrue);
        expect(playing.repeats, isFalse);
        // 45 s of the 120 s that are left.
        expect(playing.position(), closeTo(.375, .001));
        // The loops of the edit: the drums begin with it, as the ten seconds
        // before them are cut, and rest in the ninth.
        int loudestIn(int loop) {
          final length = playing.peaks.length / 12;
          return playing.peaks
              .sublist(
                (loop * length).ceil() + 1,
                ((loop + 1) * length).floor() - 1,
              )
              .reduce(math.max);
        }

        expect(loudestIn(0), greaterThan(0));
        expect(loudestIn(8), 0);
        expect(loudestIn(9), greaterThan(0));

        // A finger on a fader changes nothing about where the bars are.
        await tester.drag(find.byType(LevelFader).first, const Offset(0, 60));
        await tester.pump();
        expect(sound()!.peaks, same(playing.peaks));

        await tester.tap(button('Stop'));
        await tester.pump();
        await tester.pump();
        expect(sound(), isNull);
        await close(tester);
      });

      testWidgets('plays from where the picture is tapped', (tester) async {
        await open(tester);
        await tester.tap(find.byType(EditedWave));
        await tester.pump();
        expect(edits.played.single.from, closeTo(6, .01));
        await close(tester);
      });

      testWidgets('changes how loud a track of the edit is', (tester) async {
        await open(tester);
        final opens = edits.opens;
        await tester.drag(find.byType(LevelFader).first, const Offset(0, 60));
        await tester.pump();
        await tester.pump();
        // Its own change is nothing to read again.
        expect(edits.opens, opens);
        final EditTrack(:level) = edits.saved.single.tracks.first;
        expect(level, lessThan(1));
        // The take as it was played stays.
        expect(takes.balanceOf('a').tracks, {0: .5});
        await close(tester);
      });

      testWidgets('sends what shows', (tester) async {
        await open(tester);
        Finder send() => find.widgetWithText(CompanionButton, 'Send').last;
        Future<void> press() async {
          await tester.tap(send());
          await tester.pump();
          await tester.pump();
        }

        await press();
        expect(find.text(_l10n.takesSendEdited('2:00')), findsOneWidget);
        await press();
        expect(edits.written.single.edit, edit);
        expect(
          edits.written.single.name,
          _l10n.takesEditedName('Paper Lanterns'),
        );
        await tester.tap(find.bySemanticsLabel(_l10n.close));
        await tester.pump();

        await tester.tap(find.text(_l10n.takesAsPlayed));
        await tester.pump();
        await press();
        expect(find.text(_l10n.takesSendOnlyBalanced('2:10')), findsOneWidget);
        await press();
        expect(edits.written.last.name, 'Paper Lanterns');
        await close(tester);
      });

      testWidgets('stops when another tab shows, and has what was changed '
          'after that', (tester) async {
        await open(tester);
        await tester.tap(button('Listen'));
        await tester.pump();
        await pumpPage(tester, isShown: false);
        expect(edits.stops, 1);

        edits.edit = edit.cutPart(0);
        await pumpPage(tester);
        await tester.pump();
        expect(find.text('0:00 of 1:40'), findsOneWidget);
        await close(tester);
      });

      testWidgets('says that the edit cannot be read', (tester) async {
        edits.isUnreadable = true;
        await open(tester);
        expect(find.text(_l10n.editUnread), findsOneWidget);
        expect(find.text(_l10n.takesAsPlayed), findsNothing);
        await close(tester);
      });
    });

    group('at a text size of 1.3', () {
      // The harness's own font is wider than any.
      setUpAll(loadScreenshotFonts);

      for (final locale in const [Locale('en'), Locale('es')]) {
        for (final size in const [_wide, _phone]) {
          testWidgets('clips nothing in ${locale.languageCode} at '
              '${size.width.toInt()}', (tester) async {
            tester.platformDispatcher.textScaleFactorTestValue = 1.3;
            addTearDown(
              tester.platformDispatcher.clearTextScaleFactorTestValue,
            );
            console.list([
              item('a', at: DateTime(2025, 9, 21), stems: StemsStatus.coming),
            ]);
            takes.come(comingTake('a', halt: DownloadHalt.space));
            await pumpPage(tester, size: size, locale: locale);
            expect(clippedTexts(tester), isEmpty);
            if (size == _phone) {
              await tester.tap(find.text('Take a'));
              await tester.pump();
              await tester.pump();
              expect(clippedTexts(tester), isEmpty);
            }
            await close(tester);
          });

          testWidgets('clips no track nor dialog in ${locale.languageCode} at '
              '${size.width.toInt()}', (tester) async {
            final l10n = lookupAppLocalizations(locale);
            tester.platformDispatcher.textScaleFactorTestValue = 1.3;
            addTearDown(
              tester.platformDispatcher.clearTextScaleFactorTestValue,
            );
            takes.keep([
              localTake(
                'a',
                files: TakeFiles.everyTrack,
                trim: const TakeStretch(from: 0, to: 48000 * 100),
                balance: const TakeBalance(tracks: {0: .5}),
              ),
            ]);
            await pumpPage(
              tester,
              // All of the faders are on the screen.
              size: Size(size.width, 1300),
              locale: locale,
            );
            if (size == _phone) {
              await tester.tap(find.text('Paper Lanterns'));
              await tester.pump();
              await tester.pump();
            }
            expect(find.byType(LevelFader), findsWidgets);
            expect(clippedTexts(tester), isEmpty);
            await tester.tap(find.text(l10n.takesSend));
            await tester.pump();
            await tester.pump();
            expect(find.byType(CompanionDialog), findsOneWidget);
            expect(clippedTexts(tester), isEmpty);
            await close(tester);

            takes.keep([]);
            await pumpPage(
              tester,
              // All of the faders are on the screen.
              size: Size(size.width, 1300),
              locale: locale,
            );
            if (size == _phone) {
              await tester.tap(find.text('Paper Lanterns'));
              await tester.pump();
              await tester.pump();
            }
            await tester.tap(find.text(l10n.takesEdit));
            await tester.pump();
            await tester.pump();
            expect(find.byType(CompanionDialog), findsOneWidget);
            expect(clippedTexts(tester), isEmpty);
            await close(tester);
          });
        }
      }
    });
  });
}
