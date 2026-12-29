import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/view/live_take.dart';
import 'package:segno/looper/view/take_bar_segments.dart';
import 'package:segno/looper/view/track_capture_count.dart';
import 'package:segno/looper/view/track_ring_body.dart';
import 'package:segno/theme/theme.dart';

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockLooperRepository extends Mock implements LooperRepository;

/// 120 BPM at 1 kHz: a 2000-frame bar.
const _grid = TransportState(tempoBpm: 120, tempoSource: TempoSource.manual);

void main() {
  late LooperBloc bloc;
  late LooperRepository repository;
  late StreamController<Playhead> playheads;

  setUp(() {
    bloc = _MockLooperBloc();
    repository = _MockLooperRepository();
    playheads = StreamController<Playhead>.broadcast();
    when(() => repository.playheads).thenAnswer((_) => playheads.stream);
  });

  tearDown(() => unawaited(playheads.close()));

  Playhead take(int frames, {int target = 0, double estimate = 0}) => Playhead(
    captures: [TakeCapture(frames: frames, targetFrames: target)],
    tempoEstimateBpm: estimate,
    tempoEstimateTrack: 0,
  );

  Future<void> pump(
    WidgetTester tester,
    Playhead playhead, {
    TransportState transport = _grid,
    bool still = false,
  }) async {
    final state = LooperState(
      status: const EngineStatus(sampleRate: 1000),
      transport: transport,
    );
    whenListen(bloc, const Stream<LooperState>.empty(), initialState: state);
    when(() => repository.playhead).thenReturn(playhead);
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.neon,
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: MediaQuery(
          data: MediaQueryData(disableAnimations: still),
          child: RepositoryProvider<LooperRepository>.value(
            value: repository,
            child: BlocProvider<LooperBloc>.value(
              value: bloc,
              child: const Column(
                children: [
                  TakeBarSegments(channel: 0, colour: Colors.red),
                  TrackCaptureCount(
                    channel: 0,
                    figureStyle: TextStyle(fontSize: 22),
                    unitStyle: TextStyle(fontSize: 22),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> move(WidgetTester tester, Playhead playhead) async {
    playheads.add(playhead);
    await tester.pump();
    await tester.pump();
  }

  List<({double left, double right, List<(double, double)> fills})> blocks(
    WidgetTester tester,
  ) {
    final paint = find.descendant(
      of: find.byType(TakeBarSegments),
      matching: find.byType(CustomPaint),
    );
    return (tester.widget<CustomPaint>(paint).painter! as TakeBlocksPainter)
        .blocksIn(tester.getSize(paint).width);
  }

  List<double> fills(WidgetTester tester) => [
    for (final block in blocks(tester))
      double.parse(
        block.fills
            .fold<double>(0, (sum, part) => sum + part.$2 - part.$1)
            .toStringAsFixed(3),
      ),
  ];

  (String, String) figure(WidgetTester tester) {
    final count = tester.widget<CountFigure>(find.byType(CountFigure));
    return (count.figure, count.unit);
  }

  for (final (frames, shown, expected) in [
    (500, '1', [0.25]),
    (7000, '4', [1.0, 1.0, 1.0, 0.5]),
    (9000, '5', [1.0, 1.0, 1.0, 1.0, 0.5]),
  ]) {
    testWidgets('an open take in bar $shown draws $shown blocks, the last '
        'filling', (tester) async {
      await pump(tester, take(frames));
      expect(fills(tester), expected);
      expect(figure(tester).$1, shown);
    });
  }

  testWidgets('an open take in bar 17 keeps 16 blocks sharing the bars', (
    tester,
  ) async {
    await pump(tester, take(33000));
    // 16.5 of 17 bars, in 16 blocks.
    expect(fills(tester), [
      for (var i = 0; i < 15; i++) 1.0,
      closeTo(16.5 * 16 / 17 - 15, 0.001),
    ]);
    expect(figure(tester).$1, '17');
  });

  testWidgets('a take with a target draws its bars from the start and fills '
      'to its end', (tester) async {
    await pump(tester, take(3200, target: 8000));
    expect(fills(tester), [1, 0.6, 0, 0]);
    expect(figure(tester), ('2 / 4', 'bars'));

    // The seam captures a few frames past the target.
    await move(tester, take(8010, target: 8000));
    expect(fills(tester), [1, 1, 1, 1]);
  });

  testWidgets('a target that ends inside a bar fills its last block to its '
      'end', (tester) async {
    await pump(tester, take(4500, target: 5000));
    expect(fills(tester), [1, 1, 0.5]);
    expect(figure(tester).$1, '3 / 3');

    await tester.pumpWidget(const SizedBox());
    await pump(tester, take(400, target: 800));
    expect(fills(tester), [0.5]);
    expect(figure(tester).$1, '1 / 1');
  });

  testWidgets('with no tempo, one full block and the time, then a block for '
      'each estimated bar', (tester) async {
    await pump(tester, take(7000), transport: const TransportState());
    expect(fills(tester), [1]);
    expect(figure(tester), ('0:07', ''));

    await move(tester, take(7500, estimate: 120));
    await tester.pump(TakeBarSegments.join);
    expect(fills(tester), [1, 1, 1]);
    expect(figure(tester), ('≈ 3', 'bars so far'));
  });

  testWidgets('when a bar joins, the others narrow to make room', (
    tester,
  ) async {
    await pump(tester, take(3990));
    final before = blocks(tester).first.right;

    await move(tester, take(4010));
    await tester.pump(TakeBarSegments.join ~/ 4);
    final during = blocks(tester);
    expect(during, hasLength(3));
    expect(
      during.last.right,
      tester.getSize(find.byType(TakeBarSegments)).width,
    );
    await tester.pump(TakeBarSegments.join);
    final after = blocks(tester);
    expect(during.first.right, lessThan(before));
    expect(during.first.right, greaterThan(after.first.right));
    expect(
      after.last.right - after.last.left,
      closeTo(after.first.right, 0.001),
    );
  });

  group('over a running loop of 4 bars', () {
    Playhead over(int frames, {required int place, int target = 0}) => Playhead(
      captures: [
        TakeCapture(
          frames: frames,
          targetFrames: target,
          loopFrames: 8000,
          placeFrames: place,
        ),
      ],
    );

    testWidgets("an open take draws the loop's bars from the start, and the "
        "next loop's once it reaches them", (tester) async {
      await pump(tester, over(3000, place: 3000));
      expect(fills(tester), [1, 0.5, 0, 0]);
      expect(figure(tester).$1, '2');

      await move(tester, over(9000, place: 9000));
      await tester.pump(TakeBarSegments.join);
      expect(fills(tester), [1, 1, 1, 1, 0.5, 0, 0, 0]);
      expect(figure(tester).$1, '5');
    });

    testWidgets('a take pressed inside the loop fills from there', (
      tester,
    ) async {
      await pump(tester, over(2000, place: 5000));
      expect(fills(tester), [0, 0.5, 0.5, 0]);
      expect(blocks(tester)[1].fills, [(0.5, 1.0)]);
    });

    testWidgets('one with a target goes on from the first bar', (tester) async {
      await pump(tester, over(6000, place: 11000, target: 8000));
      expect(fills(tester), [1, 0.5, 0.5, 1]);
      expect(blocks(tester)[1].fills, [(0.0, 0.5)]);
    });

    test('the ring stands at its place in the loop, with a target too', () {
      double ring(Playhead playhead) => takeRingProgress(
        TakeReading(
          capture: playhead.capture(0),
          framesPerBar: 2000,
          sampleRate: 1000,
          estimateFramesPerBar: null,
        ),
      );
      expect(ring(over(2000, place: 5000)), 0.625);
      expect(ring(over(2000, place: 6000, target: 8000)), 0.75);
      expect(ring(over(6000, place: 11000, target: 8000)), 0.375);
    });
  });

  testWidgets('with reduced motion a bar joins at once', (tester) async {
    await pump(tester, take(3990), still: true);
    await move(tester, take(4010));
    final all = blocks(tester);
    expect(all, hasLength(3));
    expect(all.last.right - all.last.left, closeTo(all.first.right, 0.001));
  });
}
