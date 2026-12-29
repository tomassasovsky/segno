import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_bounce.dart';
import 'package:segno/looper/model/interaction_mode.dart';

import '../helpers/pedal_lights.dart';

const _bar = 96000;

LooperState _rig({List<Track>? tracks, bool tempo = true}) => LooperState(
  status: const EngineStatus(sampleRate: 48000),
  transport: tempo
      ? const TransportState(tempoBpm: 120, tempoSource: TempoSource.manual)
      : const TransportState(),
  tracks:
      tracks ??
      const [
        Track(state: TrackState.playing, lengthFrames: _bar * 3),
        Track(channel: 1, state: TrackState.overdubbing, lengthFrames: _bar),
        Track(channel: 2),
        Track(channel: 4, state: TrackState.stopped, lengthFrames: _bar),
      ],
);

SelectedRenderPlan _plan(double bars) => SelectedRenderPlan(
  frames: (bars * _bar).round(),
  seconds: bars * 2,
  commonCycle: true,
  beats: bars * 4,
  bars: bars,
);

FootBounceSelection _chosen({
  FootBounceStep step = FootBounceStep.sources,
  int? destination,
  int? bars,
  EngineResult verdict = EngineResult.ok,
  double? planBars = 3,
  double? longestBars,
}) =>
    FootBounceSelection(
      step: step,
      render: SelectedRender(sources: const {0, 4}, lengthBars: bars),
      destination: destination,
    ).reading(
      verdict: verdict,
      plan: planBars == null ? null : _plan(planBars),
      longestBars: longestBars,
      undone: false,
      undo: null,
      redo: null,
    );

void main() {
  group('lengths', () {
    (int?, int?) steps(FootBounceSelection selection, {bool tempo = true}) {
      final projection = projectFootBounce(
        selection,
        _rig(tempo: tempo),
        bank: 0,
      );
      return (projection.shorter, projection.longer);
    }

    test('step a bar from the one in force', () {
      expect(steps(_chosen()), (2, 4));
      expect(steps(_chosen(bars: 8, planBars: 8)), (7, 9));
      expect(steps(_chosen(bars: 1, planBars: 1)), (null, 2));
    });

    test('step to a whole bar from a part of one', () {
      expect(steps(_chosen(planBars: 2.5)), (2, 3));
    });

    test('start at the longest source when none is in force', () {
      final selection = _chosen(
        verdict: EngineResult.noCommonCycle,
        planBars: null,
        longestBars: 2.5,
      );
      expect(steps(selection), (3, 3));
      expect(steps(selection, tempo: false), (null, null));
    });

    test('stop where the engine holds a chosen length', () {
      expect(steps(_chosen(bars: 257, planBars: 256)), (255, null));
    });

    test('only get shorter past the limit', () {
      expect(
        steps(_chosen(bars: 9, verdict: EngineResult.capacity, planBars: null)),
        (8, null),
      );
    });
  });

  test('a recording or empty track cannot be a source', () {
    final projection = projectFootBounce(_chosen(), _rig(), bank: 0);
    expect(projection.enabled(PedalButton.track1), isTrue);
    expect(projection.enabled(PedalButton.track2), isFalse);
    expect(projection.enabled(PedalButton.track3), isFalse);
  });

  test('an empty track can be the destination, a recording one cannot', () {
    FootBounceProjection to(int? channel) => projectFootBounce(
      _chosen(step: FootBounceStep.destination, destination: channel),
      _rig(),
      bank: 0,
    );
    expect(to(null).enabled(PedalButton.track3), isTrue);
    expect(to(null).enabled(PedalButton.track2), isFalse);
    expect(to(null).enabled(PedalButton.recPlay), isFalse);
    expect(to(2).enabled(PedalButton.recPlay), isTrue);
    expect(to(2).replaces, isFalse);
    expect(to(0).replaces, isTrue);
    // It began to record after it was chosen.
    expect(to(1).enabled(PedalButton.recPlay), isFalse);
  });

  test('a running Bounce shows its destination bank', () {
    final projection = projectFootBounce(
      _chosen(step: FootBounceStep.bouncing, destination: 2),
      _rig(),
      bank: 1,
    );
    expect(projection.bank, 0);
    expect(projection.lit(PedalButton.track3), isTrue);
    expect(projection.lit(PedalButton.bank), isFalse);
  });

  test('the pedal lights are the sources, then the destination, and Next and '
      'Back', () {
    List<bool> lit(FootBounceSelection selection, int bank) {
      final frame = projectFrame(
        _rig(),
        ControlState(
          mode: InteractionMode.bounce,
          footBounce: selection,
          activeBank: bank,
        ),
      );
      return [for (final button in PedalButton.values) frame.isOn(button)];
    }

    List<bool> only(Set<PedalButton> buttons) => [
      for (final button in PedalButton.values) buttons.contains(button),
    ];

    const mode = PedalButton.mode;
    const clear = PedalButton.clear;
    const next = PedalButton.recPlay;
    const back = PedalButton.stop;
    expect(lit(_chosen(), 0), only({mode, clear, next, PedalButton.track1}));
    expect(
      lit(_chosen(), 1),
      only({mode, clear, next, PedalButton.bank, PedalButton.track1}),
    );
    final choosing = _chosen(step: FootBounceStep.destination, destination: 2);
    expect(
      lit(choosing, 0),
      only({mode, clear, next, back, PedalButton.track3}),
    );
    expect(
      lit(choosing.copyWith(keepSources: false), 0),
      only({mode, next, back, PedalButton.track3}),
    );
  });
}
