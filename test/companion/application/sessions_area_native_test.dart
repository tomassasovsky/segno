@Tags(['fuzz'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:companion_protocol/companion_protocol.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/companion/application/sessions_area.dart';
import 'package:segno/setlists/setlists.dart';

import '../helpers/companion_rig.dart';

const _ok = CommandAnswer.ok();

Matcher _refused(CommandReason reason) => equals(CommandAnswer.refused(reason));

void main() {
  group('$SessionsArea over the native engine', () {
    late CompanionRig rig;

    SessionsInfo shown() => rig.shown(StateKeys.sessions);

    /// Once the sessions were listed for the first time.
    Future<SessionsInfo> listed() async {
      await rig.until(
        () => rig.bridge
            .view(boards: const {}, language: 'en', shelf: false)
            .containsKey(StateKeys.sessions),
        what: 'list of the sessions',
      );
      return shown();
    }

    /// Lets the session that opens finish, one way or the other.
    Future<SessionsInfo> opened() async {
      await rig.until(
        () => shown().status != SessionsStatus.working,
        what: 'end of the opening',
      );
      return shown();
    }

    /// Saves the sessions `First`, with one loop, and `Second`, with the
    /// signature of a waltz, which stays the open one.
    Future<({String first, String second})> save() async {
      await rig.record(0);
      expect(await rig.run(const Stop()), _ok);
      await rig.runtime.session.saveAs('First');
      final first = rig.runtime.session.state.currentSessionId!;
      expect(rig.looper.clearAll([0]), EngineResult.ok);
      await rig.until(
        () => rig.looper.state.tempoFollow == TempoFollowState.free,
        what: 'empty tracks',
      );
      expect(
        await rig.run(const SetSignature(numerator: 3, denominator: 4)),
        _ok,
      );
      await rig.runtime.session.saveAs('Second');
      await listed();
      return (
        first: first,
        second: rig.runtime.session.state.currentSessionId!,
      );
    }

    setUp(() async => rig = await CompanionRig.boot());

    test('lists what is saved, on a console that never showed it', () async {
      expect((await listed()).items, isEmpty);
      final (:first, :second) = await save();
      await rig.close();

      rig = await CompanionRig.boot(store: rig.store, folder: rig.folder);
      final info = await listed();
      expect(info.status, SessionsStatus.idle);
      expect([
        for (final item in info.items)
          (item.id, item.name, item.tracks, item.numerator),
      ], unorderedEquals([(first, 'First', 1, 4), (second, 'Second', 0, 3)]));
    });

    test('opens one, and says so when it is done', () async {
      final (:first, :second) = await save();
      expect(await rig.run(OpenSession(first)), _ok);
      // The answer finds the state already there.
      expect(shown().status, SessionsStatus.working);
      expect(
        await rig.run(OpenSession(second)),
        _refused(CommandReason.sessionBusy),
      );

      final info = await opened();
      expect((info.status, info.current), (SessionsStatus.idle, first));
      expect(info.currentName, 'First');
      expect(rig.track(0).state, isNot(TrackState.empty));
      expect(rig.transport.numerator, 4);
      // Opening it again does nothing.
      expect(await rig.run(OpenSession(first)), _ok);
      expect(shown().status, SessionsStatus.idle);
    });

    test('opens one that was saved since the list', () async {
      final (:first, second: _) = await save();
      final sessions = Directory('${rig.folder.path}/sessions');
      Directory('${sessions.path}/copy').createSync();
      for (final file in Directory(
        '${sessions.path}/$first',
      ).listSync(recursive: true).whereType<File>()) {
        final copy = file.path.replaceFirst('/$first/', '/copy/');
        File(copy).parent.createSync(recursive: true);
        file.copySync(copy);
      }
      expect(shown().items.map((item) => item.id), isNot(contains('copy')));

      expect(await rig.run(const OpenSession('copy')), _ok);
      expect((await opened()).current, 'copy');
    });

    test('opens none that is gone, and none while the console is '
        'locked', () async {
      final (:first, :second) = await save();
      expect(
        await rig.run(const OpenSession('gone')),
        _refused(CommandReason.notFound),
      );
      rig.locked = true;
      expect(
        await rig.run(OpenSession(first)),
        _refused(CommandReason.notReady),
      );
      expect(shown().current, second);
      expect(shown().status, SessionsStatus.idle);
    });

    test('says why a broken one did not open', () async {
      final (:first, :second) = await save();
      final manifest = File('${rig.folder.path}/sessions/$first/session.json');
      final json =
          jsonDecode(manifest.readAsStringSync()) as Map<String, Object?>;
      manifest.writeAsStringSync(jsonEncode({...json, 'version': 9999}));

      expect(await rig.run(OpenSession(first)), _ok);
      final info = await opened();
      expect(info.status, SessionsStatus.failed);
      expect((info.error, info.failed), ('unsupportedVersion', first));
      expect(info.current, second);
    });

    test('ends no take and no music unasked', () async {
      final (:first, second: _) = await save();
      expect(await rig.performance.arm(), EngineResult.ok);
      expect(
        await rig.run(OpenSession(first)),
        _refused(CommandReason.wouldInterrupt),
      );
      expect(rig.performance.armedDirectory, isNotNull);
      expect(shown().status, SessionsStatus.idle);

      expect(await rig.run(OpenSession(first, interrupt: true)), _ok);
      expect((await opened()).current, first);
      expect(rig.performance.armedDirectory, isNull);
      expect(await rig.performance.listCaptures(), hasLength(1));
      expect(rig.log.lines, isEmpty);
    });

    test('asks before it ends a first loop or a loop that plays', () async {
      final (:first, :second) = await save();
      await rig.startTake(2);
      expect(
        await rig.run(OpenSession(first)),
        _refused(CommandReason.wouldInterrupt),
      );
      expect(rig.looper.state.tracks[2].state, TrackState.recording);

      expect(await rig.run(OpenSession(first, interrupt: true)), _ok);
      expect((await opened()).current, first);
      // The loop went into the session that it was recorded in.
      expect(shown().items.firstWhere((item) => item.id == second).tracks, 1);

      await rig.run(const Play());
      await rig.until(() => rig.transport.playing, what: 'music');
      expect(
        await rig.run(OpenSession(second)),
        _refused(CommandReason.wouldInterrupt),
      );
    });

    group('while a set is played', () {
      SetlistsCubit setlists() => rig.runtime.setlists;

      /// Saves the two sessions and plays the set of [songs] from its first.
      Future<({String first, String second})> play(
        List<String> Function(({String first, String second}) saved) songs,
      ) async {
        final saved = await save();
        final set = songs(saved);
        await setlists().create('Friday gig');
        final id = setlists().state.setlists.single.id;
        await setlists().addSongs(id, set);
        setlists().start(id);
        await rig.until(
          () => setlists().state.now == set.first,
          what: 'first song',
        );
        await opened();
        return saved;
      }

      test('opens a song as the set does, and keeps its session as it was '
          'saved', () async {
        final (:first, :second) = await play((it) => [it.second, it.first]);

        expect(await rig.run(OpenSession(first)), _ok);
        expect(shown().status, SessionsStatus.working);
        final info = await opened();
        expect((info.status, info.current), (SessionsStatus.idle, first));
        expect(info.currentName, 'First');
        expect(setlists().state.now, first);
        expect(rig.track(0).state, TrackState.empty);

        await rig.record(1);
        await rig.record(2);
        expect(
          await rig.run(OpenSession(second)),
          _refused(CommandReason.wouldInterrupt),
        );
        expect(setlists().state.now, first);
        expect(rig.transport.playing, isTrue);

        expect(await rig.run(OpenSession(second, interrupt: true)), _ok);
        final after = await opened();
        expect(after.current, second);
        expect(setlists().state.now, second);
        expect(after.items.firstWhere((item) => item.id == first).tracks, 1);
        expect(
          [
            for (final item in after.items)
              if (item.id != first && item.id != second) item.tracks,
          ],
          [2],
          reason: 'the new loops are a session of their own',
        );
      });

      test('opens a session that is no song of it with its loops', () async {
        final (:first, second: _) = await play((it) => [it.second]);

        expect(await rig.run(OpenSession(first)), _ok);
        expect((await opened()).current, first);
        expect(rig.track(0).state, isNot(TrackState.empty));
      });
    });
  });
}
