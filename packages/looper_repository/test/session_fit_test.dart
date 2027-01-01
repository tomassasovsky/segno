import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:looper_repository/src/session_fit.dart';

const _layer = HistoryEntry(HistoryKind.layer);

int _bytes(RecordedAudio audio, {bool heard = false}) =>
    audio.frames * (heard ? 8 : 4);

/// A track of [lanes] lanes whose images are 10 frames long and hold their
/// ordinal.
SessionRigTrack _track(
  int channel,
  List<HistoryEntry> entries, {
  required int undo,
  int lanes = 1,
  Set<int> heard = const {},
}) {
  final history = TrackHistory(entries, undoCount: undo);
  return SessionRigTrack(
    channel: channel,
    fadeAmount: .5,
    reversed: true,
    spanFrames: 7,
    anchorLap: 2,
    transposeSemitones: 3,
    lanes: [
      for (var lane = 0; lane < lanes; lane++)
        SessionRigLane(
          lane: lane,
          layers: [
            for (var i = 0; i < history.imageCount; i++)
              RecordedSamples(Float32List(10)..[0] = i.toDouble()),
          ],
          heard: [
            if (heard.isNotEmpty)
              for (var i = 0; i < history.imageCount; i++)
                if (heard.contains(i))
                  RecordedSamples(
                    Float32List(20)..[0] = i.toDouble(),
                    channels: 2,
                  )
                else
                  null,
          ],
          volume: .8,
          muted: true,
          outputMask: 2,
          inputChannel: 1,
          pan: .1,
          balance: .2,
          recordedInput: 1,
          history: history,
        ),
    ],
  );
}

Future<List<double>> _ordinals(Iterable<RecordedAudio?> images) async => [
  for (final image in images)
    if (image == null) -1 else (await image.blocks().first)[0],
];

List<(int, int)> _steps(List<SessionRigTrack> tracks) => [
  for (final track in tracks)
    (track.lanes.first.undoCount, track.lanes.first.redoCount),
];

void main() {
  List<SessionRigTrack> fit(List<SessionRigTrack> tracks, int room) =>
      fitSteps(tracks, room: room, bytesOf: _bytes);

  test('the loops count on every lane with their heard audio, and the steps '
      'do not', () {
    final tracks = [
      _track(0, [_layer, _layer], undo: 1, lanes: 2, heard: {1}),
      _track(1, [], undo: 0),
    ];
    expect(loopBytes(tracks, _bytes), 2 * (40 + 80) + 40);
  });

  test('a session that fits keeps every step', () {
    final tracks = [
      _track(0, [_layer, _layer], undo: 1),
    ];
    expect(_steps(fit(tracks, 120)), [(1, 1)]);
  });

  test('the oldest Undo steps go first, from the track that has the most, '
      'then the farthest Redo steps', () async {
    final tracks = [
      _track(0, List.filled(4, _layer), undo: 3),
      _track(1, List.filled(3, _layer), undo: 1),
    ];
    // nine images of 40 bytes
    expect(_steps(fit(tracks, 359)), [(2, 1), (1, 2)]);
    expect(_steps(fit(tracks, 320)), [(2, 1), (1, 2)]);
    expect(_steps(fit(tracks, 280)), [(1, 1), (1, 2)]);
    expect(_steps(fit(tracks, 200)), [(0, 1), (0, 2)]);
    expect(_steps(fit(tracks, 160)), [(0, 1), (0, 1)]);
    expect(_steps(fit(tracks, 80)), [(0, 0), (0, 0)]);
    expect(_steps(fit(tracks, 0)), [(0, 0), (0, 0)]);

    final kept = fit(tracks, 160);
    expect(await _ordinals(kept[0].lanes.first.layers), [3, 4]);
    expect(await _ordinals(kept[1].lanes.first.layers), [1, 2]);
    expect(await _ordinals([kept[0].lanes.first.live]), [3]);
  });

  test(
    'every lane keeps its audio, its heard audio and its settings',
    () async {
      final track = fit([
        _track(4, [_layer, _layer, _layer], undo: 2, lanes: 2, heard: {1, 2}),
      ], 2 * (40 * 3 + 80 * 2)).single;
      expect(
        (
          track.channel,
          track.fadeAmount,
          track.reversed,
          track.spanFrames,
          track.anchorLap,
          track.transposeSemitones,
        ),
        (4, .5, true, 7, 2, 3),
      );
      expect(track.lanes, hasLength(2));
      for (final (i, lane) in track.lanes.indexed) {
        expect(await _ordinals(lane.layers), [1, 2, 3]);
        expect(await _ordinals(lane.heard), [1, 2, -1]);
        expect(
          (lane.lane, lane.volume, lane.muted, lane.outputMask),
          (i, .8, true, 2),
        );
        expect(
          (lane.inputChannel, lane.pan, lane.balance, lane.recordedInput),
          (1, .1, .2, 1),
        );
      }
    },
  );

  test('a Peel no longer counts one that went', () {
    const peel = HistoryEntry(HistoryKind.peel);
    final track = fit([
      _track(0, const [
        peel,
        HistoryEntry(HistoryKind.peel, skipped: 1),
        HistoryEntry(HistoryKind.peel, skipped: 2),
      ], undo: 3),
    ], 120).single;
    expect(track.lanes.first.history.entries, const [
      peel,
      HistoryEntry(HistoryKind.peel, skipped: 1),
    ]);
  });

  test('a Redo that peels the overdub that went goes with it', () {
    final track = fit([
      _track(0, const [_layer, HistoryEntry(HistoryKind.peel)], undo: 1),
    ], 40).single;
    expect(track.lanes.first.history, TrackHistory.none);
    expect(track.lanes.first.layers, hasLength(1));
  });
}
