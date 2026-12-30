import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/library/view/library_widgets.dart';
import 'package:segno/session/session.dart';
import 'package:session_repository/session_repository.dart';

import '../../helpers/setlists_library.dart';

void main() {
  Finder key(String name) => find.byKey(Key(name));

  Future<void> tap(WidgetTester tester, String name) async {
    await tester.tap(key(name));
    await tester.pumpAndSettle();
  }

  LibraryButton button(WidgetTester tester, String name) =>
      tester.widget<LibraryButton>(key(name));

  /// Types [name] on the keyboard sheet and saves it.
  Future<void> name(WidgetTester tester, String name) async {
    for (var i = 0; i < 30; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    }
    for (final character in name.split('')) {
      await tester.sendKeyEvent(LogicalKeyboardKey.keyA, character: character);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
  }

  List<String> songsOf(SetlistsLibrary rig) => [
    for (final song in rig.stored.setlists.first.songs) song.session,
  ];

  testWidgets('with no setlist there is the way to the first one, which '
      'opens with nothing in it', (tester) async {
    final rig = SetlistsLibrary(saved: const SavedSetlists());
    await rig.pump(tester);
    expect(key('setlists_empty'), findsOneWidget);
    expect(key('setlist_start'), findsNothing);

    await tap(tester, 'setlist_new');
    await name(tester, 'Friday gig');
    expect(rig.stored.setlists.single.name, 'Friday gig');
    expect(key('setlist_add_songs'), findsOneWidget);
    expect(button(tester, 'setlist_start').onTap, isNull);
  });

  testWidgets('lists the songs in their order, and a tap shows one', (
    tester,
  ) async {
    await SetlistsLibrary().pump(tester);
    expect(
      find.descendant(
        of: key('setlist_song_1'),
        matching: find.text('Azizam Bass, Azizam Lead'),
      ),
      findsOneWidget,
    );
    expect(
      tester
          .widget<Text>(
            find.descendant(
              of: key('setlist_song_name'),
              matching: find.byType(Text),
            ),
          )
          .data,
      'Shape of You',
    );
    await tester.tap(find.text('Sapphire'));
    await tester.pumpAndSettle();
    expect(find.text('Sapphire'), findsNWidgets(2));
    expect(find.text('Sapphire Lead'), findsOneWidget);
  });

  testWidgets('a handle drags its song to another place', (tester) async {
    final rig = SetlistsLibrary();
    await rig.pump(tester);
    final drag = await tester.startGesture(
      tester.getCenter(key('setlist_handle_0')),
    );
    await tester.pump(const Duration(milliseconds: 100));
    for (var step = 0; step < 10; step++) {
      await drag.moveBy(const Offset(0, 20));
      await tester.pump(const Duration(milliseconds: 16));
    }
    await drag.up();
    await tester.pumpAndSettle();
    expect(songsOf(rig), ['azizam', 'sapphire', 'shape', 'evening', 'band']);
  });

  testWidgets('Start setlist opens the first song, and Start here the one '
      'shown', (tester) async {
    final rig = SetlistsLibrary();
    await rig.pump(tester);
    await tester.tap(find.text('Sapphire'));
    await tester.pumpAndSettle();
    await tap(tester, 'setlist_open');
    final here = rig.asked.single as OpenSongCommand;
    expect(
      (here.id, here.setlist, here.savedLoops),
      ('sapphire', 'Friday gig', false),
    );
  });

  testWidgets('while a loop plays it asks before it opens a song', (
    tester,
  ) async {
    final rig = SetlistsLibrary();
    await rig.pump(tester, playing: true);
    await tap(tester, 'setlist_start');
    await tap(tester, 'console_confirm_cancel');
    expect(rig.asked, isEmpty);
    await tap(tester, 'setlist_start');
    await tap(tester, 'console_confirm_confirm');
    expect((rig.asked.single as OpenSongCommand).id, 'shape');
  });

  testWidgets('during a set the songs say NOW and NEXT, the song now cannot '
      'be removed, and another can be gone to', (tester) async {
    final rig = SetlistsLibrary(saved: SetlistsLibrary.running);
    await rig.pump(tester, open: 'azizam');
    Finder tag(int row, String text) => find.descendant(
      of: key('setlist_song_$row'),
      matching: find.text(text),
    );
    expect(tag(1, 'NOW'), findsOneWidget);
    expect(tag(2, 'NEXT'), findsOneWidget);
    expect(find.text('Song 2 of 5'), findsOneWidget);
    expect(button(tester, 'setlist_open').label, 'Return to tracks');
    expect(button(tester, 'setlist_remove').onTap, isNull);

    await tester.tap(find.text('Sapphire'));
    await tester.pumpAndSettle();
    expect(button(tester, 'setlist_open').label, 'Go to this song');
    await tap(tester, 'setlist_remove');
    expect(songsOf(rig), ['shape', 'azizam', 'evening', 'band']);

    await tap(tester, 'setlist_start');
    expect(rig.stored.playing, isNull);
    expect(button(tester, 'setlist_start').label, 'Start setlist');
  });

  testWidgets('after a restart the song now is opened again', (tester) async {
    final rig = SetlistsLibrary(saved: SetlistsLibrary.running);
    await rig.pump(tester);
    expect(button(tester, 'setlist_open').label, 'Go to this song');
    await tap(tester, 'setlist_open');
    expect((rig.asked.single as OpenSongCommand).id, 'azizam');
  });

  testWidgets('Start with is saved, and is not offered for a session with no '
      'recordings', (tester) async {
    final rig = SetlistsLibrary();
    await rig.pump(tester);
    await tap(tester, 'setlist_start_loops');
    expect(rig.stored.setlists.first.songs.first.savedLoops, isTrue);
    await tester.tap(find.text('Band practice'));
    await tester.pumpAndSettle();
    expect(key('setlist_start_loops'), findsNothing);
  });

  testWidgets('Add songs offers the sessions that are not in it and adds the '
      'ones picked', (tester) async {
    final rig = SetlistsLibrary();
    await rig.pump(tester);
    await tap(tester, 'setlist_add_songs');
    expect(key('add_songs_row_azizam'), findsNothing);
    expect(button(tester, 'add_songs_add').onTap, isNull);
    await tap(tester, 'add_songs_row_vocal');
    expect(button(tester, 'add_songs_add').label, 'Add 1 song');
    await tap(tester, 'add_songs_row_sunday');
    await tap(tester, 'add_songs_row_ambient');
    await tap(tester, 'add_songs_row_vocal');
    expect(button(tester, 'add_songs_add').label, 'Add 2 songs');
    await tap(tester, 'add_songs_add');
    expect(songsOf(rig).skip(5), ['sunday', 'ambient']);
  });

  testWidgets('More renames, copies and deletes a setlist', (tester) async {
    final rig = SetlistsLibrary();
    await rig.pump(tester);
    List<String> names() => [
      for (final setlist in rig.stored.setlists) setlist.name,
    ];
    await tap(tester, 'setlist_more');
    await tap(tester, 'fx_option_rename');
    await name(tester, 'Ed covers');
    expect(key('console_rename_error'), findsOneWidget);
    await name(tester, 'Saturday gig');
    expect(names(), ['Saturday gig', 'Ed covers']);

    await tap(tester, 'setlist_more');
    await tap(tester, 'fx_option_duplicate');
    expect(names().last, 'Saturday gig copy');
    // The copy is the one shown.
    await tap(tester, 'setlist_more');
    await tap(tester, 'fx_option_delete');
    await tap(tester, 'console_confirm_confirm');
    expect(names(), ['Saturday gig', 'Ed covers']);
  });

  testWidgets('Open in Sessions shows the session there', (tester) async {
    await SetlistsLibrary().pump(tester);
    await tester.tap(find.text('Sapphire'));
    await tester.pumpAndSettle();
    await tap(tester, 'setlist_open_in_sessions');
    expect(key('library_row_sapphire'), findsOneWidget);
    expect(key('setlist_open'), findsNothing);
  });

  testWidgets('a change that was not written is told', (tester) async {
    final rig = SetlistsLibrary()..refuseWrites = true;
    await rig.pump(tester);
    await tap(tester, 'setlist_start_loops');
    expect(key('setlist_failure'), findsOneWidget);
    expect(key('setlist_note'), findsNothing);
  });

  testWidgets('a song that could not open says why', (tester) async {
    await SetlistsLibrary().pump(
      tester,
      state: SessionState(
        status: SessionStatus.failure,
        error: SessionError.sampleRateMismatch,
        failedSessionId: 'shape',
        failureCount: 1,
        sessions: SetlistsLibrary.catalog,
      ),
    );
    expect(key('library_open_refused'), findsOneWidget);
  });
}
