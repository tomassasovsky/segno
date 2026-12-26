import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno_engine/segno_engine.dart' show TrackState;
import 'package:session_repository/session_repository.dart';

import 'helpers/fake_session_engine.dart';

void main() {
  group('fingerprint', () {
    late FakeSessionEngine engine;
    late SessionRepository repository;

    setUp(() {
      engine = FakeSessionEngine()
        ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
      repository = SessionRepository(
        engine: engine,
        guards: GuardRegistry(),
        syncDirectory: (_) {},
      );
    });

    String fingerprint({
      SessionSettings settings = const SessionSettings(),
      SessionChains chains = const SessionChains(),
    }) => repository.fingerprint(settings: settings, chains: chains);

    test('is the same for an unchanged rig and exports no audio', () {
      final before = fingerprint();
      expect(fingerprint(), before);
      expect(engine.exportedLayers, 0);
    });

    test('is the same for a track that only stops or plays again', () {
      final before = fingerprint();
      engine.setTrackState(0, TrackState.stopped);
      expect(fingerprint(), before);
      engine.setTrackState(0, TrackState.playing);
      expect(fingerprint(), before);
    });

    test('changes while a track records or overdubs', () {
      final before = fingerprint();
      for (final state in [TrackState.recording, TrackState.overdubbing]) {
        engine.setTrackState(0, state);
        expect(fingerprint(), isNot(before), reason: state.name);
      }
    });

    test('changes when a track is written', () {
      final before = fingerprint();
      engine.seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
      expect(fingerprint(), isNot(before));
    });

    test('changes when another track holds audio', () {
      final before = fingerprint();
      engine.seedTrack(3, Float32List.fromList([2, 2, 2, 2]));
      expect(fingerprint(), isNot(before));
    });

    test('changes with the mix in the engine', () {
      final before = fingerprint();
      engine.setLaneMute(muted: true);
      expect(fingerprint(), isNot(before));
    });

    test('changes with a setting or an effect chain', () {
      final before = fingerprint();
      expect(
        fingerprint(
          settings: const SessionSettings(defaultFadeDurationMs: 1000),
        ),
        isNot(before),
      );
      expect(
        fingerprint(
          settings: const SessionSettings(
            trackMonitorThrough: {0: MonitorThrough.armed},
          ),
        ),
        isNot(before),
      );
      expect(
        fingerprint(
          chains: const SessionChains(
            trackChains: [SessionTrackChain(channel: 0, encoded: '[]')],
          ),
        ),
        isNot(before),
      );
    });
  });

  group('editsFingerprint', () {
    late FakeSessionEngine engine;
    late SessionRepository repository;

    setUp(() {
      engine = FakeSessionEngine()
        ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
      repository = SessionRepository(
        engine: engine,
        guards: GuardRegistry(),
        syncDirectory: (_) {},
      );
    });

    String edits({
      SessionInputSetup inputSetup = const SessionInputSetup(),
      Set<(int, int)> stopMuted = const {},
    }) => repository.editsFingerprint(
      settings: SessionSettings(inputSetup: inputSetup),
      stopMuted: stopMuted,
    );

    test("reads a lane muted by Stop as not muted, and the player's mute as "
        'an edit', () {
      final before = edits();
      engine.setLaneMute(muted: true);
      expect(edits(stopMuted: {(0, 0)}), before);
      expect(edits(), isNot(before));
    });

    test('leaves out the input trims and pairs, and keeps the pans', () {
      final before = edits();
      expect(
        edits(inputSetup: const SessionInputSetup(trimDb: {0: 6})),
        before,
      );
      expect(
        edits(inputSetup: const SessionInputSetup(pairs: {0: 0.5})),
        before,
      );
      expect(
        edits(inputSetup: const SessionInputSetup(pan: {0: 0.5})),
        isNot(before),
      );
    });
  });

  group('liveSession', () {
    test('is the manifest a save would write, without tracks, audio or '
        'name', () {
      final engine = FakeSessionEngine()
        ..seedTrack(0, Float32List.fromList([1, 1, 1, 1]));
      final repository = SessionRepository(
        engine: engine,
        guards: GuardRegistry(),
        syncDirectory: (_) {},
      );

      final live = repository.liveSession(
        settings: const SessionSettings(
          defaultFadeDurationMs: 1000,
          countInBars: 2,
        ),
        chains: const SessionChains(
          trackChains: [SessionTrackChain(channel: 0, encoded: '[]')],
        ),
      );

      expect(live.tracks, isEmpty);
      expect(live.baseLengthFrames, 0);
      expect(live.name, isNull);
      expect(live.defaultFadeDurationMs, 1000);
      expect(live.countInBars, 2);
      expect(live.trackChains.single.channel, 0);
      expect(engine.exportedLayers, 0);
    });
  });
}
