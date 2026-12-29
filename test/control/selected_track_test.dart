import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/control/binding/control_action_labels.dart';
import 'package:segno_engine/segno_engine.dart' show BounceGroup;

import '../helpers/fake_audio_engine.dart';

/// When Custom's Undo and Redo may name the selected track: only while the
/// step changes that track alone (SEG-64, SEG-167).
void main() {
  late FakeAudioEngine engine;
  late LooperRepository repository;

  setUp(() {
    engine = FakeAudioEngine();
    repository = LooperRepository(
      engine: engine,
      ticker: const Stream<void>.empty(),
    );
  });

  tearDown(() => repository.dispose());

  /// A Bounce onto track 3 that cleared [sources].
  void bounced(Set<int> sources, {required bool redo}) {
    for (final track in {2, ...sources}) {
      engine.bounceGroups[(track, redo: redo)] = BounceGroup(
        destination: 2,
        sources: sources,
        whole: true,
      );
    }
  }

  SelectedTrack selected(int track) => selectedTrackOf(repository.state, track);

  test('a Bounce that cleared its sources is no Undo of one track', () {
    bounced({0, 1}, redo: false);
    for (final track in [0, 1, 2]) {
      expect(selected(track).undoAlone, isFalse, reason: 'track $track');
      expect(selected(track).redoAlone, isTrue, reason: 'track $track');
    }
    expect(selected(3).undoAlone, isTrue);
  });

  test('an undone Bounce that cleared its sources is no Redo of one track', () {
    bounced({0, 1}, redo: true);
    for (final track in [0, 1, 2]) {
      expect(selected(track).redoAlone, isFalse, reason: 'track $track');
      expect(selected(track).undoAlone, isTrue, reason: 'track $track');
    }
    expect(selected(3).redoAlone, isTrue);
  });

  test('a Bounce that kept its sources changes its own track alone', () {
    bounced({}, redo: false);
    bounced({}, redo: true);
    expect(selected(2).undoAlone, isTrue);
    expect(selected(2).redoAlone, isTrue);
  });
}
