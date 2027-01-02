@Tags(['screenshots'])
library;

import 'dart:math' as math;

import 'package:bloc_test/bloc_test.dart';
import 'package:companion/app/app.dart';
import 'package:companion/app/app_tab.dart';
import 'package:companion/connect/connect.dart';
import 'package:companion/takes/cubit/edited_cubit.dart';
import 'package:companion/takes/takes.dart';
import 'package:companion/takes/view/take_detail.dart';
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

import '../connect/test_console.dart';
import '../helpers/helpers.dart';
import '../takes/drawn_files.dart';
import '../takes/scripted_takes.dart';

class _MockLinkCubit extends MockCubit<LinkState> implements LinkCubit;

const _sizes = [
  Size(1194, 834),
  Size(1500, 960),
  Size(1280, 800),
  Size(1024, 768),
  Size(768, 1024),
  Size(440, 956),
  Size(390, 844),
];

/// Something like a song: verses, and louder choruses.
final _picture = Uint8List.fromList([
  for (var i = 0; i < kPeakCount; i++)
    (255 *
            (i ~/ 64).isEven.loudness *
            (.55 + .45 * math.sin(i * 12.9898).abs()))
        .round(),
]);

extension on bool {
  double get loudness => this ? .55 : .95;
}

void main() {
  setUpAll(() async {
    if (rendersScreenshots) await loadScreenshotFonts();
    // It would lie over the header.
    WidgetsApp.debugAllowBannerOverride = false;
  });

  String at(Size size) => '${size.width.toInt()}x${size.height.toInt()}';

  // In the whole app, on the takes of the pretend console.
  for (final size in _sizes) {
    testWidgets('takes at ${at(size)}', (tester) async {
      tester.useScreen(size);
      final console = TestConsole(isKnown: true, tab: AppTab.takes);
      final own = console.repositories;
      final takes = ScriptedTakes()
        ..picture = _picture
        ..bytes = 92000000;
      await tester.pumpWholeApp(
        repositories: TestRepositories(
          console: own.console,
          songs: own.songs,
          screen: own.screen,
          takes: takes,
        ),
      );
      final list = console.repository.value<TakesInfo>(StateKeys.takes)!.items;
      takes.keep([
        localTake(list[0].id, kept: true),
        localTake(list[1].id, files: null, kept: true),
      ]);
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(App),
        matchesGoldenFile('goldens/takes-list-${at(size)}.png'),
      );
      if (size.width < kWideWidth) {
        await tester.tap(find.text(list[0].name));
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byType(CompanionPlayButton));
      await tester.pump();
      takes.hear(const Duration(seconds: 47));
      await tester.pumpAndSettle();
      await expectLater(
        find.byType(App),
        matchesGoldenFile('goldens/takes-playing-${at(size)}.png'),
      );
      await console.close(tester);
      await tester.pumpWidget(const SizedBox());
    }, skip: !rendersScreenshots);
  }

  /// The page alone, as the console and this device have it after [script].
  void shows(
    String name,
    void Function(TakesConsole console, ScriptedTakes takes) script, {
    Future<void> Function(
      WidgetTester tester,
      TakesConsole console,
      WritingEdits edits,
    )?
    act,
    bool opens = true,
    Locale? locale,
    List<Size> sizes = const [Size(1194, 834), Size(390, 844)],
  }) {
    for (final size in sizes) {
      testWidgets('$name at ${at(size)}', (tester) async {
        tester.useScreen(size);
        final console = TakesConsole([
          item(
            'a',
            name: 'Rehearsal at home',
            seconds: 840,
            at: DateTime.now(),
          ),
          item('b', name: 'Open mic, Harbour Bar', seconds: 3900),
        ]);
        final takes = ScriptedTakes()
          ..picture = _picture
          ..bytes = 1400000000;
        final edits = WritingEdits(take: drawnFiles(), pictureOf: drawnPicture);
        script(console, takes);
        final link = _MockLinkCubit();
        when(() => link.state).thenReturn(LinkState(console: console.state));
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
            child: const TakesPage(),
          ),
        );
        await tester.pumpAndSettle();
        if (opens && size.width < kWideWidth) {
          await tester.tap(find.text('Rehearsal at home'));
          await tester.pumpAndSettle();
        }
        await act?.call(tester, console, edits);
        await tester.settle();
        await expectLater(
          find.byType(MaterialApp),
          matchesGoldenFile('goldens/takes-$name-${at(size)}.png'),
        );
        await tester.pumpWidget(const SizedBox());
      }, skip: !rendersScreenshots);
    }
  }

  shows('on-console', (_, _) {});
  shows(
    'coming',
    (console, takes) =>
        takes.come(comingTake('a', bytes: 480000000, total: 1400000000)),
  );
  for (final halt in DownloadHalt.values) {
    shows(
      'halted-${halt.name}',
      (console, takes) => takes.come(
        comingTake('a', halt: halt, bytes: 480000000, total: 1400000000),
      ),
    );
  }
  shows('no-picture-playing', (console, takes) {
    console.transport();
    takes.picture = null;
  });
  shows('stems-coming', (console, takes) {
    console.list([
      item(
        'a',
        name: 'Rehearsal at home',
        seconds: 840,
        at: DateTime.now(),
        stems: StemsStatus.coming,
      ),
    ]);
  });
  shows('off', (console, takes) {
    console.link(ConsoleLinkStatus.lost);
    takes.picture = null;
  });
  shows(
    'gone',
    (_, _) {},
    act: (tester, console, _) async {
      await tester.tap(find.text('Rehearsal at home').first);
      await tester.pump();
      console.list([item('b', name: 'Open mic, Harbour Bar', seconds: 3900)]);
    },
  );
  shows('none', (console, takes) => console.list([]), opens: false);
  shows(
    'none-kept',
    (_, _) {},
    opens: false,
    act: (tester, _, _) => tester.tap(find.text('Kept')),
  );

  // Every track of the take is here, as in the drawing.
  void hasTracks(TakesConsole console, ScriptedTakes takes) {
    console.list([
      item('a', name: 'Rehearsal at home', at: DateTime.now()),
      item('b', name: 'Open mic, Harbour Bar', seconds: 3900),
    ]);
    takes.keep([
      localTake(
        'a',
        files: TakeFiles.everyTrack,
        kept: true,
        trim: const TakeStretch(from: 48000 * 6, to: 48000 * 118),
        balance: const TakeBalance(
          tracks: {0: 1.16, 1: .85, 2: .9, 3: .77, 4: .39, 5: .56},
          inputs: {0: .4, 3: 1.2},
        ),
      ),
    ]);
  }

  Future<void> press(WidgetTester tester, String label) async {
    await tester.tap(find.widgetWithText(CompanionButton, label).last);
    await tester.pump();
    await tester.pump();
    await tester.pump();
  }

  shows('tracks', hasTracks, sizes: _sizes);

  // An edit of it with the names and the levels of the drawing.
  Future<void> edits(
    WidgetTester tester,
    TakesConsole _,
    WritingEdits edits,
  ) async {
    var edit = asPlayed(drawnFiles());
    for (final (part, name) in [
      (0, 'Intro'),
      (1, 'Verse'),
      (3, 'Chorus'),
      (9, 'Bridge'),
      (12, 'Outro'),
    ]) {
      edit = edit.namePart(part, name);
    }
    for (final (track, level) in [
      1.16,
      .85,
      .9,
      .77,
      .52,
      .56,
      .39,
      .77,
    ].indexed) {
      edit = edit.mixTrack(track, level: level);
    }
    edits.edit = edit.fadePart(12, EditFade.fadeOut);
    // It is there once the page is back in front.
    await tester
        .element(find.byType(TakeDetailView))
        .read<EditedCubit>()
        .refresh();
    await tester.pumpAndSettle();
  }

  shows('edited', hasTracks, act: edits, sizes: _sizes);
  shows(
    'edited-playing',
    hasTracks,
    act: (tester, console, it) async {
      await edits(tester, console, it);
      await tester.tap(find.widgetWithText(CompanionPlayButton, 'Listen'));
      await tester.pump();
      it.heardAt(3.4);
      await tester.pump();
    },
    sizes: _sizes,
  );
  shows(
    'edited-spanish',
    hasTracks,
    act: edits,
    locale: const Locale('es'),
    sizes: const [Size(768, 1024), Size(390, 844)],
  );
  shows(
    'edited-as-played',
    hasTracks,
    act: (tester, console, it) async {
      await edits(tester, console, it);
      await tester.tap(find.text('As played'));
    },
  );
  shows(
    'send-edited',
    hasTracks,
    act: (tester, console, it) async {
      await edits(tester, console, it);
      await press(tester, 'Send');
    },
    sizes: _sizes,
  );
  shows(
    'tracks-spanish',
    hasTracks,
    locale: const Locale('es'),
    sizes: const [Size(768, 1024), Size(390, 844)],
  );
  shows(
    'download',
    (_, _) {},
    act: (tester, _, _) => press(tester, 'Edit'),
    sizes: _sizes,
  );
  shows(
    'downloading',
    (console, takes) => takes.come(
      comingTake(
        'a',
        files: TakeFiles.everyTrack,
        bytes: 480000000,
        total: 1400000000,
      ),
    ),
    act: (tester, _, _) => press(tester, 'Edit'),
  );
  shows(
    'download-off',
    (console, takes) => console.link(ConsoleLinkStatus.lost),
    act: (tester, _, _) => press(tester, 'Edit'),
  );
  shows(
    'send',
    hasTracks,
    act: (tester, _, _) => press(tester, 'Send'),
    sizes: _sizes,
  );
  shows('send-mix', (_, _) {}, act: (tester, _, _) => press(tester, 'Send'));
  shows(
    'sending',
    hasTracks,
    act: (tester, _, edits) async {
      await press(tester, 'Send');
      await press(tester, 'Send');
      edits.writing!.add(const Mixdown(progress: .4));
      await tester.pump();
    },
  );
  shows(
    'spanish',
    (console, takes) => takes.keep([localTake('a', kept: true)]),
    locale: const Locale('es'),
  );
}
