import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:companion/app/app_tab.dart';
import 'package:companion/app/cubit/tabs_cubit.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:console_repository/console_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:screen_client/testing.dart';
import 'package:screen_repository/screen_repository.dart';
import 'package:songs_repository/songs_repository.dart';

class _MockConsole extends Mock implements ConsoleRepository;

class _MockSongs extends Mock implements SongsRepository;

void main() {
  group(TabsCubit, () {
    late _MockConsole console;
    late _MockSongs songs;
    late FakeScreenClient screen;
    late StreamController<ConsoleState> states;
    late StreamController<SongsException> failures;

    void links(ConsoleLinkStatus link) =>
        when(() => console.state).thenReturn(ConsoleState(link: link));

    setUpAll(() => registerFallbackValue((PlayingPlace place) => place));

    setUp(() {
      console = _MockConsole();
      songs = _MockSongs();
      screen = FakeScreenClient();
      states = StreamController();
      failures = StreamController();
      links(ConsoleLinkStatus.online);
      when(() => console.states).thenAnswer((_) => states.stream);
      when(songs.load).thenAnswer((_) async {});
      when(() => songs.place)
          .thenAnswer((_) => Stream.value(const PlayingPlace(page: 'words')));
      when(() => songs.failures).thenAnswer((_) => failures.stream);
      when(() => songs.setPlace(any())).thenAnswer((_) async {});
    });

    TabsCubit build() => TabsCubit(
      console: console,
      songs: songs,
      screen: ScreenRepository(screen: screen),
    );

    blocTest<TabsCubit, TabsState>(
      'opens the tab of the last time, without writing it again',
      build: build,
      act: (tabs) => tabs.start(),
      expect: () => [const TabsState(tab: AppTab.words)],
      verify: (_) {
        verify(() => console.show(CompanionPage.words)).called(1);
        verifyNever(() => songs.setPlace(any()));
      },
    );

    blocTest<TabsCubit, TabsState>(
      'opens Mix the first time, and for a page that is gone',
      setUp: () =>
          when(() => songs.place)
              .thenAnswer((_) => Stream.value(const PlayingPlace(page: 'jam'))),
      build: build,
      act: (tabs) => tabs.start(),
      expect: () => [const TabsState(tab: AppTab.mix)],
    );

    blocTest<TabsCubit, TabsState>(
      'does not take the player away from a tab that was quicker',
      build: build,
      act: (tabs) async {
        final started = tabs.start();
        await tabs.opened(AppTab.songs);
        await started;
      },
      expect: () => [const TabsState(tab: AppTab.songs)],
    );

    blocTest<TabsCubit, TabsState>(
      'keeps the tab for the next time and tells the console',
      build: build,
      seed: () => const TabsState(tab: AppTab.mix),
      act: (tabs) => tabs.opened(AppTab.sounds),
      verify: (_) {
        final move =
            verify(() => songs.setPlace(captureAny())).captured.single
                as PlayingPlace Function(PlayingPlace);
        expect(
          move(const PlayingPlace(songId: 'a', part: 2)),
          const PlayingPlace(songId: 'a', part: 2, page: 'sounds'),
        );
        verify(() => console.show(CompanionPage.sounds)).called(1);
      },
    );

    test('keeps the screen on while a tab is played with', () async {
      final tabs = build();
      await tabs.opened(AppTab.mix);
      expect(screen.calls, [true]);
      await tabs.opened(AppTab.beat);
      expect(screen.calls, [true]);
      await tabs.opened(AppTab.takes);
      expect(screen.calls, [true, false]);
      await tabs.opened(AppTab.words);
      await tabs.close();
      expect(screen.calls, [true, false, true, false]);
    });

    test(
      'lets the screen go off with the console, but not over the words',
      () async {
        final tabs = build();
        await tabs.opened(AppTab.mix);

        links(ConsoleLinkStatus.lost);
        states.add(console.state);
        await pumpEventQueue();
        expect(screen.calls, [true, false]);

        await tabs.opened(AppTab.words);
        expect(screen.calls, [true, false, true]);
        await tabs.close();
      },
    );

    blocTest<TabsCubit, TabsState>(
      'says that the songs could not be read, and opens all the same',
      setUp: () => when(songs.load).thenThrow(const SongsException()),
      build: build,
      act: (tabs) => tabs.start(),
      expect: () => [
        const TabsState(tab: AppTab.words, trouble: SongsUnread()),
      ],
    );

    blocTest<TabsCubit, TabsState>(
      'says each time that the songs could not be kept',
      build: build,
      act: (_) => failures
        ..add(const SongsException())
        ..add(const SongsException()),
      expect: () => const [
        TabsState(trouble: SongsUnkept(number: 1)),
        TabsState(trouble: SongsUnkept(number: 2)),
      ],
    );
  });
}
