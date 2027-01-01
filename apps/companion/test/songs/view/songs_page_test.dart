import 'package:companion/connect/connect.dart';
import 'package:companion/songs/songs.dart';
import 'package:companion/songs/view/part_editor.dart';
import 'package:companion/songs/view/song_editor.dart';
import 'package:companion/songs/view/song_list.dart';
import 'package:companion/songs/view/song_row.dart';
import 'package:companion/songs/view/song_text_field.dart';
import 'package:companion/words/view/part_bar.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:songs_repository/songs_repository.dart';

import '../../connect/test_console.dart';
import '../../helpers/helpers.dart';
import '../planned_songs.dart';

const Size _tablet = Size(1194, 834);
const Size _phone = Size(390, 844);

void main() {
  group(SongsPage, () {
    // The harness's own face is twice as wide, and nothing would fit.
    setUpAll(loadScreenshotFonts);

    late SongsRepository songs;

    /// The songs now, past the page.
    late SongBook book;

    /// Opens the app on Songs, without a console unless there is one.
    Future<void> open(
      WidgetTester tester, {
      Size size = _tablet,
      SongBook? planned,
      TestConsole? console,
    }) async {
      tester.useScreen(size);
      songs = await plannedSongs(book: planned);
      final hearing = songs.book.listen((now) => book = now);
      addTearDown(hearing.cancel);
      await tester.pumpWholeApp(
        repositories: TestRepositories(
          console: console?.repository,
          songs: songs,
        ),
      );
    }

    /// The songs are kept a moment after a change, and a message goes away.
    Future<void> rest(WidgetTester tester) async {
      await tester.pump(const Duration(seconds: 7));
      await tester.pump(const Duration(seconds: 1));
    }

    Finder field(String label) => find.descendant(
      // An empty one has its hint after the label.
      of: find.bySemanticsLabel(RegExp('^$label')),
      matching: find.byType(EditableText),
    );

    Finder button(String label) => find.bySemanticsLabel(label);

    group('with no song and no console ever paired', () {
      testWidgets('says how to begin, and leads to the first song', (
        tester,
      ) async {
        await open(tester, size: _phone, planned: const SongBook());
        expect(find.text('Plan your set'), findsOneWidget);
        expect(find.byType(SongList), findsNothing);

        await tester.tap(find.text('New song'));
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(EditableText), 'Tin Roof');
        await tester.tap(find.text('Make it'));
        await tester.pumpAndSettle();

        expect(find.byType(SongEditor), findsOneWidget);
        expect(find.text('Tin Roof'), findsOneWidget);
        expect(find.text('Track 1'), findsOneWidget);
        expect(book.inSet.single.name, 'Tin Roof');
        await rest(tester);
      });
    });

    group('on a phone', () {
      testWidgets('leads from the list to a song, and back by the tab, the '
          'button and the system', (tester) async {
        await open(tester, size: _phone);
        expect(find.byType(SongEditor), findsNothing);

        Future<void> openNightBus() async {
          await tester.tap(find.text('Night Bus'));
          await tester.pumpAndSettle();
          expect(find.byType(SongEditor), findsOneWidget);
          expect(find.byType(SongList), findsNothing);
          expect(find.text('Night Bus'), findsWidgets);
        }

        void expectList() {
          expect(find.byType(SongList), findsOneWidget);
          expect(find.byType(SongEditor), findsNothing);
        }

        await openNightBus();
        await tester.tap(find.text('Songs'));
        await tester.pumpAndSettle();
        expectList();

        await openNightBus();
        await tester.tap(button('Back to the set'));
        await tester.pumpAndSettle();
        expectList();

        await openNightBus();
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expectList();
        await rest(tester);
      });

      testWidgets('is still at the song after another tab', (tester) async {
        await open(tester, size: _phone);
        await tester.tap(find.text('Night Bus'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Takes'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Songs'));
        await tester.pumpAndSettle();

        expect(find.byType(SongEditor), findsOneWidget);
        await rest(tester);
      });

      testWidgets('shows whether the console is on over the list', (
        tester,
      ) async {
        await open(tester, size: _phone);
        expect(
          find.descendant(
            of: find.byType(SongList),
            matching: find.byType(LinkStatus),
          ),
          findsOneWidget,
        );
        await rest(tester);
      });

      testWidgets('leads from a pretend console to a real one', (tester) async {
        final console = TestConsole();
        await open(tester, size: _phone, console: console);
        await tester.tap(find.text('Mix'));
        await tester.settle();
        await tester.tap(find.text('Try it without a console'));
        await tester.settle();
        await tester.tap(find.text('Songs'));
        await tester.settle();
        expect(find.text('Not a real Segno'), findsOneWidget);

        await tester.tap(find.text('Find my Segno'));
        await tester.settle();
        expect(find.byType(ConnectPage), findsOneWidget);
        await console.close(tester);
      });

      testWidgets('scrolls to the words when the keyboard takes half of it', (
        tester,
      ) async {
        await open(tester, size: _phone);
        await tester.tap(find.text('Paper Lanterns'));
        await tester.pumpAndSettle();
        final words = field('Words for Intro');
        tester.view.viewInsets = const FakeViewPadding(bottom: 336);
        await tester.showKeyboard(words);
        await tester.pumpAndSettle();

        expect(tester.takeException(), isNull);
        expect(tester.getRect(words).bottom, lessThanOrEqualTo(844 - 336));
        await rest(tester);
      });
    });

    group('the list', () {
      testWidgets('changes the order by a drag, by keys and by a screen '
          'reader', (tester) async {
        final semantics = tester.ensureSemantics();
        await open(tester);
        final first = find.byType(SongGrip).first;
        final drag = await tester.startGesture(tester.getCenter(first));
        await tester.pump(const Duration(milliseconds: 50));
        for (var i = 0; i < 9; i++) {
          await drag.moveBy(const Offset(0, 10));
          await tester.pump(const Duration(milliseconds: 50));
        }
        await drag.up();
        await tester.pumpAndSettle();
        expect(book.order.take(2), ['Night Bus', 'Paper Lanterns']);

        Focus.of(
          tester.element(
            find.descendant(
              of: find.byType(SongGrip).at(1),
              matching: find.byType(CompanionIcon),
            ),
          ),
        ).requestFocus();
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        // The focus goes with the row.
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(book.order.last, 'Paper Lanterns');

        final grip = find.semantics.byLabel(RegExp('Move Paper Lanterns'));
        expect(grip, findsOne);
        expect(grip.evaluate().single.value, 'Song 4 of 4');
        tester.semantics.increase(grip);
        await tester.pumpAndSettle();
        expect(book.order[2], 'Paper Lanterns');
        await rest(tester);
        semantics.dispose();
      });

      testWidgets('puts a song in the set, and takes that back', (
        tester,
      ) async {
        await open(tester);
        await tester.tap(button('Add Idea from Tuesday to the set'));
        await tester.pumpAndSettle();
        expect(book.order, hasLength(5));
        expect(find.text('Idea from Tuesday is in the set'), findsOneWidget);
        expect(find.text('Every song is in the set.'), findsOneWidget);

        await tester.tap(find.text('Undo'));
        await tester.pumpAndSettle();
        expect(book.order, hasLength(4));
        await rest(tester);
      });

      testWidgets('names the set', (tester) async {
        await open(tester);
        expect(find.text('4 songs · 7 min'), findsOneWidget);
        await tester.tap(find.text('Rename'));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.descendant(
            of: find.byType(CompanionDialog),
            matching: find.byType(EditableText),
          ),
          'Saturday',
        );
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
        expect(find.text('Saturday'), findsOneWidget);
        await rest(tester);
      });
    });

    group('the song', () {
      testWidgets('keeps a name once the player taps something else, and undo '
          'takes all of it back', (tester) async {
        await open(tester);
        final name = field('Song name');
        await tester.enterText(name, 'Paper');
        await tester.enterText(name, 'Paper Moon');
        await tester.pump();
        // The list says it too, while it is typed.
        expect(find.text('Paper Moon'), findsNWidgets(2));
        expect(book.songs.first.name, 'Paper Lanterns');

        await tester.tap(find.text('Bridge'));
        await tester.pumpAndSettle();
        expect(book.songs.first.name, 'Paper Moon');

        await tester.tap(button('Undo'));
        await tester.pumpAndSettle();
        expect(book, plannedBook);
        expect(
          tester.widget<EditableText>(name).controller.text,
          'Paper Lanterns',
        );
        await rest(tester);
      });

      testWidgets('undoes a space alone, and not the change before it', (
        tester,
      ) async {
        await open(tester);
        await tester.tap(button('Remove the part'));
        await tester.pumpAndSettle();
        final name = field('Song name');
        await tester.enterText(name, 'Paper Lanterns ');
        await tester.pumpAndSettle();
        await tester.tap(button('Undo'));
        await tester.pumpAndSettle();

        expect(book.songs.first.parts, hasLength(7));
        expect(
          tester.widget<EditableText>(name).controller.text,
          'Paper Lanterns',
        );
        await rest(tester);
      });

      testWidgets('takes the message with a way back away at the next change', (
        tester,
      ) async {
        await open(tester);
        await tester.tap(button('Remove the part'));
        await tester.pumpAndSettle();
        expect(find.text('Intro removed'), findsOneWidget);

        await tester.tap(button('Shorter'));
        await tester.pumpAndSettle();
        expect(find.text('Intro removed'), findsNothing);
        await rest(tester);
      });

      testWidgets('keeps the message when the console renames a session', (
        tester,
      ) async {
        await open(tester);
        await tester.tap(button('Remove the part'));
        await tester.pumpAndSettle();
        await songs.keepSessionNames({'s-gone': 'Another name'});
        await tester.pumpAndSettle();
        expect(book.song('Slow Tide')!.sessionName, 'Another name');
        expect(find.text('Intro removed'), findsOneWidget);

        await tester.tap(find.text('Undo'));
        await tester.pumpAndSettle();
        expect(book.songs.first.parts, hasLength(8));
        await rest(tester);
      });

      testWidgets('undoes one step after the other from the keyboard', (
        tester,
      ) async {
        await open(tester);
        final bars = book.songs.first.parts.first.bars;
        for (var step = 0; step < 3; step++) {
          await tester.tap(button('Longer'));
          await tester.pumpAndSettle();
        }
        expect(book.songs.first.parts.first.bars, bars + 3);

        Focus.of(
          tester.element(
            find
                .descendant(
                  of: button('Undo'),
                  matching: find.byType(ConstrainedBox),
                )
                .first,
          ),
        ).requestFocus();
        await tester.pump();
        for (var step = 0; step < 3; step++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.enter);
          await tester.pumpAndSettle();
        }
        expect(book.songs.first.parts.first.bars, bars);
        await rest(tester);
      });

      testWidgets('leaves the field when a finger undoes what is typed', (
        tester,
      ) async {
        await open(tester);
        await tester.enterText(field('Song name'), 'Paper');
        await tester.pump();
        await tester.tap(button('Undo'));
        await tester.pumpAndSettle();

        expect(tester.testTextInput.isVisible, isFalse);
        expect(book, plannedBook);
        await rest(tester);
      });

      testWidgets('keeps what is typed when the app goes away', (tester) async {
        await open(tester);
        await tester.enterText(field('Words for Intro'), 'Hello');
        tester.binding
          ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
          ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();
        expect(book.songs.first.parts.first.words, 'Hello');
        await rest(tester);
      });

      testWidgets('switches a track in a part, and shows that part', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        await open(tester);
        final square = button('Track 1 in Intro 1');
        expect(
          tester.getSemantics(square),
          isSemantics(isButton: true, hasToggledState: true, isToggled: false),
        );
        await tester.tap(square);
        await tester.pumpAndSettle();
        expect(book.songs.first.parts.first.tracks, {0, 2});
        expect(
          tester.getSemantics(square),
          isSemantics(isButton: true, hasToggledState: true, isToggled: true),
        );
        await rest(tester);
        semantics.dispose();
      });

      testWidgets('brings an added part into view and removes it again', (
        tester,
      ) async {
        await open(tester, size: _phone);
        await tester.tap(find.text('Paper Lanterns'));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(
          button('Add a part'),
          200,
          scrollable: find
              .byWidgetPredicate(
                (widget) =>
                    widget is Scrollable && widget.axis == Axis.horizontal,
              )
              .first,
        );
        await tester.tap(button('Add a part'));
        await tester.pumpAndSettle();
        expect(find.text('Part 9').hitTestable(), findsNWidgets(2));

        await tester.tap(button('Remove the part'));
        await tester.pumpAndSettle();
        expect(find.text('Part 9 removed'), findsOneWidget);
        expect(book, plannedBook);
        await rest(tester);
      });

      testWidgets('changes its parts and its tempo with the buttons', (
        tester,
      ) async {
        await open(tester);
        await tester.tap(button('Faster'));
        await tester.pump();
        expect(find.text('97 BPM'), findsOneWidget);
        for (final label in ['Longer', 'Move the part later', 'Shorter']) {
          await tester.tap(button(label));
          await tester.pump();
        }
        await tester.tap(find.text('Copy'));
        await tester.pumpAndSettle();
        final parts = book.songs.first.parts;
        expect(parts.map((part) => (part.name, part.bars)).take(3), [
          ('Verse', 8),
          ('Intro', 4),
          ('Intro', 4),
        ]);
        await rest(tester);
      });

      testWidgets('leaves the set or goes for good, and undo brings it back', (
        tester,
      ) async {
        await open(tester);
        final remove = button('Remove Paper Lanterns');
        await tester.tap(remove);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(book, plannedBook);

        await tester.tap(remove);
        await tester.pumpAndSettle();
        await tester.tap(find.text('Take out of the set'));
        await tester.pumpAndSettle();
        expect(book.notInSet.first.name, 'Paper Lanterns');

        await tester.tap(remove);
        await tester.pumpAndSettle();
        expect(find.text('Take out of the set'), findsNothing);
        await tester.tap(find.text('Delete'));
        await tester.pumpAndSettle();
        expect(book.song('Paper Lanterns'), isNull);
        expect(find.text('Paper Lanterns deleted'), findsOneWidget);

        await tester.tap(find.text('Undo'));
        await tester.pumpAndSettle();
        expect(book.song('Paper Lanterns'), isNotNull);
        await rest(tester);
      });

      testWidgets('goes away with the last song', (tester) async {
        await open(
          tester,
          planned: SongBook(songs: [plannedBook.song('Night Bus')!]),
        );
        await tester.tap(button('Remove Night Bus'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete'));
        await tester.pumpAndSettle();
        expect(find.text('Plan your set'), findsOneWidget);
        await rest(tester);
      });

      testWidgets('goes from Words too when it is the last one', (
        tester,
      ) async {
        await open(
          tester,
          planned: SongBook(
            order: const ['Night Bus'],
            songs: [plannedBook.song('Night Bus')!],
          ),
        );
        await tester.tap(find.text('Words'));
        await tester.pumpAndSettle();
        expect(find.byType(PartBar), findsOneWidget);
        await tester.tap(find.text('Songs'));
        await tester.pumpAndSettle();

        await tester.tap(button('Remove Night Bus'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Delete'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(PartBar, skipOffstage: false), findsNothing);
        await rest(tester);
      });
    });

    for (final size in const [_tablet, _phone]) {
      testWidgets('has room for a finger, and a name, on everything to tap at '
          '${size.width.toInt()}x${size.height.toInt()}', (tester) async {
        final semantics = tester.ensureSemantics();
        await open(tester, size: size);
        await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await tester.tap(find.text('Night Bus').first);
        await tester.pumpAndSettle();
        await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
        await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
        await rest(tester);
        semantics.dispose();
      });
    }

    group('the session of a song', () {
      testWidgets('is chosen from those of the console', (tester) async {
        final console = TestConsole(isKnown: true);
        await open(tester, console: console);
        expect(find.text('Session on Segno'), findsOneWidget);
        // The open session is this song's, so its tracks have their names.
        expect(find.text('Drums'), findsOneWidget);

        await tester.tap(find.text('Salt and Copper'));
        await tester.pumpAndSettle();
        expect(find.text('Drums'), findsNothing);
        await tester.tap(find.text('Choose a session'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('78 BPM'));
        await tester.pumpAndSettle();
        expect(book.song('Salt and Copper')?.sessionName, 'Slow Tide');
        expect(find.text('78 BPM'), findsOneWidget);

        await tester.tap(find.text('Session on Segno'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('No session'));
        await tester.pumpAndSettle();
        expect(book.song('Salt and Copper')?.sessionId, isNull);
        await console.close(tester);
      });

      testWidgets('says when the console does not have it', (tester) async {
        final console = TestConsole(isKnown: true);
        await open(tester, console: console);
        await tester.tap(find.text('Slow Tide'));
        await tester.pumpAndSettle();
        expect(find.text('Not on this Segno'), findsOneWidget);
        await console.close(tester);
      });

      testWidgets('leads to the connection without a console', (tester) async {
        await open(tester);
        await tester.tap(find.text('Session on Segno'));
        await tester.pumpAndSettle();
        expect(
          find.text('Connect to Segno to see its sessions.'),
          findsOneWidget,
        );
        await tester.tap(find.text('Find my Segno'));
        await tester.pumpAndSettle();
        expect(find.byType(ConnectPage), findsOneWidget);
        await rest(tester);
      });
    });

    for (final (size, isOneRow, device) in const [
      (Size(1024, 768), true, 'in one row on a small tablet'),
      (Size(667, 375), false, 'in two rows on a small phone on its side'),
    ]) {
      testWidgets('fits the buttons of a part in Spanish $device', (
        tester,
      ) async {
        tester.platformDispatcher.localesTestValue = const [Locale('es')];
        addTearDown(tester.platformDispatcher.clearAllTestValues);
        final song = plannedBook.song('Night Bus')!;
        await open(
          tester,
          size: size,
          planned: SongBook(
            order: const ['Night Bus'],
            songs: [
              song.copyWith(
                parts: [for (final part in song.parts) part.copyWith(bars: 16)],
              ),
            ],
          ),
        );
        // A phone shows the list first.
        if (find.byType(PartEditor).evaluate().isEmpty) {
          await tester.tap(find.text('Night Bus').first);
          await tester.pumpAndSettle();
        }
        expect(tester.takeException(), isNull);

        Finder inEditor(Finder finder) =>
            find.descendant(of: find.byType(PartEditor), matching: finder);
        final copy = tester.getCenter(inEditor(find.text('Copiar')));
        final length = tester.getCenter(inEditor(find.text('16 compases')));
        expect((copy.dy - length.dy).abs() < 10, isOneRow);
        await rest(tester);
      });
    }

    for (final size in const [_tablet, Size(1133, 744)]) {
      testWidgets('does not break a word of the name of the set in Spanish at '
          '${size.width.toInt()}x${size.height.toInt()}', (tester) async {
        tester.platformDispatcher.localesTestValue = const [Locale('es')];
        addTearDown(tester.platformDispatcher.clearAllTestValues);
        await open(
          tester,
          size: size,
          planned: SongBook(songs: [plannedBook.song('Night Bus')!]),
        );
        const name = 'Tu repertorio';
        final lines = tester
            .renderObject<RenderParagraph>(
              find.descendant(
                of: find.text(name),
                matching: find.byType(RichText),
              ),
            )
            .getBoxesForSelection(
              TextSelection(
                baseOffset: name.indexOf('repertorio'),
                extentOffset: name.length,
              ),
            )
            .map((box) => box.top)
            .toSet();
        expect(lines, hasLength(1));
        await rest(tester);
      });
    }

    testWidgets('shows a short name whole on a small phone on its side', (
      tester,
    ) async {
      // The longest button beside it is the one of a song without a session.
      const song = Song(
        id: 'Night Bus',
        name: 'Night Bus',
        parts: [SongPart(name: 'Verse', bars: 4)],
      );
      await open(
        tester,
        size: const Size(667, 375),
        planned: const SongBook(order: ['Night Bus'], songs: [song]),
      );
      await tester.tap(find.text('Night Bus').first);
      await tester.pumpAndSettle();

      final name = tester.state<EditableTextState>(
        find.descendant(
          of: find.widgetWithText(SongTextField, 'Night Bus'),
          matching: find.byType(EditableText),
        ),
      );
      expect(name.renderEditable.maxScrollExtent, 0);
      await rest(tester);
    });

    for (final size in const [
      _tablet,
      Size(1024, 768),
      Size(860, 700),
      Size(768, 1024),
      _phone,
      Size(360, 640),
    ]) {
      testWidgets('fits large Spanish text at '
          '${size.width.toInt()}x${size.height.toInt()}', (tester) async {
        tester.platformDispatcher
          ..textScaleFactorTestValue = 1.3
          ..localesTestValue = const [Locale('es')];
        addTearDown(tester.platformDispatcher.clearAllTestValues);
        await open(tester, size: size);
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Night Bus').first);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.byType(PartEditor), findsOneWidget);
        await rest(tester);
      });
    }
  });
}
