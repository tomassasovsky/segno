import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/setlists/setlists.dart';
import 'package:session_repository/session_repository.dart';

import '../../helpers/test_log.dart';

class _MockSessionRepository extends Mock implements SessionRepository;

class _MockLooperRepository extends Mock implements LooperRepository;

const _gig = Setlist(
  id: 'setlist-1',
  name: 'Friday gig',
  songs: [
    SetlistSong(session: 'a'),
    SetlistSong(session: 'b', savedLoops: true),
    SetlistSong(session: 'c'),
  ],
);

const _playing = LooperState(
  tracks: [Track(state: TrackState.playing, lengthFrames: 48000)],
);

void main() {
  late _MockSessionRepository sessions;
  late _MockLooperRepository looper;
  late StreamController<LooperState> looperStates;
  late SessionControls controls;
  late List<OpenSongCommand> asked;
  late SavedSetlists stored;
  late bool refuseWrites;

  setUpAll(() => registerFallbackValue(const SavedSetlists()));

  setUp(() {
    sessions = _MockSessionRepository();
    looper = _MockLooperRepository();
    looperStates = StreamController.broadcast(sync: true);
    controls = SessionControls();
    asked = [];
    controls.commands.listen(
      (command) => asked.add(command as OpenSongCommand),
    );
    stored = const SavedSetlists(setlists: [_gig]);
    refuseWrites = false;
    when(() => sessions.controls).thenReturn(controls);
    when(sessions.readSetlists).thenAnswer((_) async => stored);
    when(() => sessions.writeSetlists(any())).thenAnswer((call) async {
      if (refuseWrites) throw StateError('refused');
      stored = call.positionalArguments.first as SavedSetlists;
    });
    when(() => looper.looperState).thenAnswer((_) => looperStates.stream);
    when(() => looper.state).thenReturn(const LooperState());
  });

  void loops({required bool playing}) {
    final state = playing ? _playing : const LooperState();
    when(() => looper.state).thenReturn(state);
    looperStates.add(state);
  }

  Future<SetlistsCubit> build() async {
    final cubit = SetlistsCubit(
      sessions: sessions,
      looper: looper,
      log: silentLog,
    );
    addTearDown(cubit.close);
    await cubit.load();
    return cubit;
  }

  void follow(
    SetlistsCubit cubit, {
    String? open,
    Set<String> known = const {'a', 'b', 'c', 'd'},
    bool working = false,
    bool opened = true,
    int failures = 0,
  }) => cubit.followSessions(
    open: open,
    sessions: known,
    working: working,
    opened: opened,
    failures: failures,
  );

  /// The set played from [song], which is open.
  Future<SetlistsCubit> play(String song) async {
    final cubit = await build();
    cubit.start('setlist-1', song: song);
    follow(cubit, working: true);
    follow(cubit, open: song);
    expect(cubit.state.now, song);
    asked.clear();
    return cubit;
  }

  group('the setlists', () {
    test(
      'are made, named, copied and deleted, and written each time',
      () async {
        final cubit = await build();
        await cubit.create('Ed covers');
        expect(cubit.state.setlists.last.id, 'setlist-2');
        await cubit.rename('setlist-2', 'Covers');
        await cubit.duplicate('setlist-1', 'Friday gig copy');
        expect(cubit.state.setlists.map((s) => s.name), [
          'Friday gig',
          'Covers',
          'Friday gig copy',
        ]);
        expect(cubit.state.setlists.last.songs, _gig.songs);
        await cubit.delete('setlist-1');
        expect(stored.setlists.map((s) => s.id), ['setlist-2', 'setlist-3']);
      },
    );

    test('take songs at the end once, in another order, and out', () async {
      final cubit = await build();
      List<String> songs() => [
        for (final song in stored.setlists.first.songs) song.session,
      ];
      await cubit.addSongs('setlist-1', ['a', 'd']);
      expect(songs(), ['a', 'b', 'c', 'd']);
      await cubit.moveSong('setlist-1', 'd', 0);
      expect(songs(), ['d', 'a', 'b', 'c']);
      await cubit.moveSong('setlist-1', 'd', 2);
      expect(songs(), ['a', 'b', 'd', 'c']);
      await cubit.removeSong('setlist-1', 'b');
      expect(songs(), ['a', 'd', 'c']);
      await cubit.startWith('setlist-1', 'a', savedLoops: true);
      expect(stored.setlists.first.songs.first.savedLoops, isTrue);
    });

    test('a change that was not written is taken back and told', () async {
      final cubit = await build();
      refuseWrites = true;
      final change = cubit.rename('setlist-1', 'Saturday');
      expect(cubit.state.setlists.single.name, 'Saturday');
      await change;
      expect(cubit.state.setlists.single.name, 'Friday gig');
      expect(cubit.state.saveFailed, isTrue);

      refuseWrites = false;
      await cubit.rename('setlist-1', 'Saturday');
      expect(cubit.state.saveFailed, isFalse);
      expect(stored.setlists.single.name, 'Saturday');
    });

    test('a file that cannot be read is not written over, and its setlists '
        'come back once it can', () async {
      when(sessions.readSetlists).thenThrow(StateError('unreadable'));
      final cubit = await build();
      expect(cubit.state, const SetlistsState());
      await cubit.create('One');
      expect(cubit.state, const SetlistsState(saveFailed: true));

      when(sessions.readSetlists).thenAnswer((_) async => stored);
      await cubit.create('One');
      expect(cubit.state.setlists, [_gig]);
      expect(cubit.state.saveFailed, isTrue);
      verifyNever(() => sessions.writeSetlists(any()));

      await cubit.create('One');
      expect(cubit.state.saveFailed, isFalse);
      expect(stored.setlists.map((s) => s.name), ['Friday gig', 'One']);
    });

    test('a read that fails later keeps the setlists that are shown', () async {
      final cubit = await build();
      when(sessions.readSetlists).thenThrow(StateError('unreadable'));
      await cubit.load();
      expect(cubit.state.setlists, [_gig]);
      await cubit.create('One');
      expect(stored.setlists.map((s) => s.name), ['Friday gig', 'One']);
    });

    test('a change made while the file is read stays', () async {
      final cubit = await build();
      final read = Completer<SavedSetlists>();
      when(sessions.readSetlists).thenAnswer((_) => read.future);
      final reading = cubit.load();
      await pumpEventQueue();
      final change = cubit.rename('setlist-1', 'Saturday');
      when(sessions.readSetlists).thenAnswer((_) async => stored);
      read.complete(stored);
      await reading;
      expect(cubit.state.setlists.single.name, 'Saturday');
      await change;
      await pumpEventQueue();
      expect(cubit.state.setlists.single.name, 'Saturday');
      expect(stored.setlists.single.name, 'Saturday');
    });

    test('a deleted session leaves them', () async {
      final cubit = await build();
      follow(cubit);
      stored = SavedSetlists(
        setlists: [_gig.copyWith(songs: _gig.songs.sublist(1))],
      );
      follow(cubit, known: {'b', 'c', 'd'});
      await pumpEventQueue();
      expect(cubit.state.setlists.single.songs, hasLength(2));
    });
  });

  group('a set', () {
    test('starts at the first song, or at the one asked for, and stays on '
        'after a restart', () async {
      final cubit = await build();
      cubit.start('setlist-1');
      expect(
        (asked.single.id, asked.single.setlist, asked.single.savedLoops),
        ('a', 'Friday gig', false),
      );
      expect(cubit.state.playing, isNull);
      follow(cubit, open: 'a');
      expect(cubit.state.now, 'a');
      await pumpEventQueue();

      final again = await build();
      expect(again.state.playing?.name, 'Friday gig');
      expect(again.state.now, 'a');
      again.goTo('b');
      expect(asked.last.savedLoops, isTrue);
    });

    test('an empty setlist does not start', () async {
      stored = const SavedSetlists(
        setlists: [Setlist(id: 'setlist-1', name: 'Empty')],
      );
      (await build()).start('setlist-1');
      expect(asked, isEmpty);
    });

    test('Next and Previous open at once while nothing plays, and end at the '
        'ends', () async {
      final cubit = await play('a');
      controls.setlistCommand(const PreviousSongCommand());
      expect(asked, isEmpty);
      controls.setlistCommand(const NextSongCommand());
      expect(asked.single.id, 'b');
      // Nothing more until it has opened.
      controls.setlistCommand(const NextSongCommand());
      expect(asked, hasLength(1));
      follow(cubit, open: 'b');
      expect(cubit.state.now, 'b');
      controls.setlistCommand(const NextSongCommand());
      follow(cubit, open: 'c');
      asked.clear();
      controls.setlistCommand(const NextSongCommand());
      expect(asked, isEmpty);
      expect(cubit.state.waiting, isNull);
    });

    test('while loops play the song waits, the same press takes it back, and '
        'the other one replaces it', () async {
      final cubit = await play('b');
      loops(playing: true);
      controls.setlistCommand(const NextSongCommand());
      expect(cubit.state.waiting, 'c');
      controls.setlistCommand(const NextSongCommand());
      expect(cubit.state.waiting, isNull);
      controls
        ..setlistCommand(const NextSongCommand())
        ..setlistCommand(const PreviousSongCommand());
      expect(cubit.state.waiting, 'a');
      expect(asked, isEmpty);

      loops(playing: false);
      expect(asked.single.id, 'a');
      expect(cubit.state.waiting, isNull);
    });

    test('a song waits while a take counts in', () async {
      final cubit = await play('a');
      when(() => looper.state).thenReturn(
        const LooperState(
          tracks: [Track(pendingLaunch: PendingLaunchAction.record)],
        ),
      );
      controls.setlistCommand(const NextSongCommand());
      expect(cubit.state.waiting, 'b');
      expect(asked, isEmpty);
    });

    test('a state from before the loops started does not open the waiting '
        'song', () async {
      final cubit = await play('a');
      loops(playing: true);
      controls.setlistCommand(const NextSongCommand());
      looperStates.add(const LooperState());
      expect(asked, isEmpty);
      expect(cubit.state.waiting, 'b');
    });

    test('another session that opens takes the place of the waiting '
        'song', () async {
      final cubit = await play('a');
      loops(playing: true);
      controls.setlistCommand(const NextSongCommand());
      follow(cubit, open: 'a', working: true, opened: false);
      loops(playing: false);
      expect(asked, isEmpty);
      follow(cubit, open: 'd');
      expect(asked, isEmpty);
      expect(cubit.state.waiting, isNull);
      expect(cubit.state.now, 'a');
    });

    test('a Save while a song waits leaves it waiting', () async {
      final cubit = await play('a');
      loops(playing: true);
      controls.setlistCommand(const NextSongCommand());
      follow(cubit, open: 'a', working: true);
      follow(cubit, open: 'apart', opened: false);
      expect(cubit.state.waiting, 'b');
    });

    test('loops that stop during a Save open the waiting song once it is '
        'done', () async {
      final cubit = await play('a');
      loops(playing: true);
      controls.setlistCommand(const NextSongCommand());
      follow(cubit, open: 'a', working: true);
      loops(playing: false);
      expect(asked, isEmpty);
      follow(cubit, open: 'a', opened: false);
      expect(asked.single.id, 'b');
    });

    test('a song that does not open leaves the set where it was', () async {
      final cubit = await play('a');
      controls.setlistCommand(const NextSongCommand());
      follow(cubit, open: 'a', opened: false);
      expect(cubit.state.opening?.song, 'b');
      follow(cubit, open: 'a', opened: false, failures: 1);
      expect(cubit.state.opening, isNull);
      expect(cubit.state.now, 'a');
    });

    test('a set ended, or a setlist deleted, while a song opens does not '
        'start again', () async {
      final cubit = await play('a');
      controls.setlistCommand(const NextSongCommand());
      await cubit.end();
      follow(cubit, open: 'b');
      expect(cubit.state.saved.playing, isNull);

      cubit.start('setlist-1');
      await cubit.delete('setlist-1');
      follow(cubit, open: 'a');
      await pumpEventQueue();
      expect(cubit.state.saved, const SavedSetlists());
      expect(stored, const SavedSetlists());
    });

    test('a waiting song is taken back before the loops are stopped to shut '
        'down', () async {
      final cubit = await play('a');
      loops(playing: true);
      controls.setlistCommand(const NextSongCommand());
      cubit.stopWaiting();
      loops(playing: false);
      expect(cubit.state.waiting, isNull);
      expect(asked, isEmpty);
      expect(cubit.state.now, 'a');
    });

    test('a song opened from the Library is the song now', () async {
      final cubit = await play('a');
      follow(cubit, open: 'c');
      expect(cubit.state.now, 'c');
    });

    test('the song now stays in its setlist; ending it, or deleting its '
        'setlist, ends the set', () async {
      final cubit = await play('a');
      await cubit.removeSong('setlist-1', 'a');
      expect(cubit.state.playing!.songs, hasLength(3));
      loops(playing: true);
      controls.setlistCommand(const NextSongCommand());
      await cubit.end();
      expect((cubit.state.playing, cubit.state.waiting), (null, null));
      expect(stored.playing, isNull);
      controls.setlistCommand(const NextSongCommand());
      expect(asked, isEmpty);

      loops(playing: false);
      cubit.start('setlist-1');
      follow(cubit, open: 'a');
      await cubit.delete('setlist-1');
      expect(stored, const SavedSetlists());
    });
  });
}
