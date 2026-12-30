import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/looper/looper.dart';
import 'package:segno/looper/view/track_column.dart' show TrackBarSegments;
import 'package:segno/looper/view/track_meters.dart';
import 'package:segno/theme/theme.dart';

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockLooperRepository extends Mock implements LooperRepository;

void main() {
  late LooperBloc bloc;
  late LooperRepository repository;
  late StreamController<MeterLevels> levels;
  late StreamController<Playhead> playheads;

  setUp(() {
    bloc = _MockLooperBloc();
    repository = _MockLooperRepository();
    levels = StreamController<MeterLevels>.broadcast();
    playheads = StreamController<Playhead>.broadcast();
    when(() => repository.meterLevels).thenAnswer((_) => levels.stream);
    when(() => repository.meters).thenReturn(const MeterLevels());
    when(() => repository.playheads).thenAnswer((_) => playheads.stream);
    when(() => repository.playhead).thenReturn(const Playhead());
  });

  tearDown(() {
    unawaited(levels.close());
    unawaited(playheads.close());
  });

  void seed(LooperState state) {
    when(() => bloc.state).thenReturn(state);
    whenListen(bloc, const Stream<LooperState>.empty(), initialState: state);
  }

  /// [drawn] false stands for a route under another one: built, not drawn.
  Future<void> pumpLeaf(
    WidgetTester tester,
    Widget leaf, {
    bool drawn = true,
  }) => tester.pumpWidget(
    MaterialApp(
      theme: AppTheme.neon,
      home: RepositoryProvider<LooperRepository>.value(
        value: repository,
        child: BlocProvider<LooperBloc>.value(
          value: bloc,
          child: Scaffold(
            body: TickerMode(
              enabled: drawn,
              child: SizedBox(width: 100, height: 300, child: leaf),
            ),
          ),
        ),
      ),
    ),
  );

  group('TrackPeakMeter', () {
    // The level is read from the repository's live levels by channel, not
    // from the looper state (#1301) — that is what lets a meter tick skip the
    // ~250-line tile above it, and what makes every surface built from these
    // tiles a LIVE view rather than a function of the Track it was handed.
    Widget meter(int channel) => TrackPeakMeter(
      channel: channel,
      color: Colors.green,
      hasContent: true,
      frozen: false,
    );

    double drawn(WidgetTester tester) =>
        tester.widget<PeakMeterBar>(find.byType(PeakMeterBar)).peak;

    testWidgets('draws the rig level for its channel', (tester) async {
      when(() => repository.meters).thenReturn(
        const MeterLevels(
          tracks: [TrackLevels(peak: 0.75), TrackLevels.silent],
        ),
      );
      seed(const LooperState());
      await pumpLeaf(tester, meter(0));

      expect(drawn(tester), closeTo(0.75, 0.01));
    });

    testWidgets('follows the live level', (tester) async {
      seed(const LooperState());
      await pumpLeaf(tester, meter(0));
      expect(drawn(tester), 0);

      levels.add(const MeterLevels(tracks: [TrackLevels(peak: 0.5)]));
      await tester.pump();
      await tester.pump();

      expect(drawn(tester), closeTo(0.5, 0.01));
    });

    testWidgets('a level below the meter floor does not rebuild the bar', (
      tester,
    ) async {
      seed(const LooperState());
      await pumpLeaf(tester, meter(0));
      final before = tester.widget<PeakMeterBar>(find.byType(PeakMeterBar));

      // -70 and -80 dBFS: a noise floor moving under the meter's -60 floor.
      levels
        ..add(const MeterLevels(tracks: [TrackLevels(peak: 0.000316)]))
        ..add(const MeterLevels(tracks: [TrackLevels(peak: 0.0001)]));
      await tester.pump();
      await tester.pump();

      expect(
        identical(
          tester.widget<PeakMeterBar>(find.byType(PeakMeterBar)),
          before,
        ),
        isTrue,
      );
    });

    testWidgets('a channel the rig has dropped meters as silence', (
      tester,
    ) async {
      when(() => repository.meters)
          .thenReturn(const MeterLevels(tracks: [TrackLevels(peak: 0.75)]));
      seed(const LooperState());
      await pumpLeaf(tester, meter(6));

      expect(drawn(tester), 0);
    });

    group('following the input (#1936)', () {
      Widget inputMeter({bool hasContent = false, bool frozen = false}) =>
          TrackPeakMeter(
            channel: 0,
            color: Colors.red,
            hasContent: hasContent,
            frozen: frozen,
            source: MeterSource.input,
          );

      PeakMeterBar bar(WidgetTester tester) =>
          tester.widget<PeakMeterBar>(find.byType(PeakMeterBar));

      testWidgets('draws the input level, not the playback', (tester) async {
        when(() => repository.meters).thenReturn(
          const MeterLevels(tracks: [TrackLevels(peak: 0.25, input: 0.75)]),
        );
        seed(const LooperState());
        await pumpLeaf(tester, inputMeter());

        expect(bar(tester).peak, closeTo(0.75, 0.01));
      });

      testWidgets('shows on a track with nothing recorded', (tester) async {
        seed(const LooperState());
        await pumpLeaf(tester, inputMeter());

        levels.add(const MeterLevels(tracks: [TrackLevels(input: 0.5)]));
        await tester.pump();
        await tester.pump();

        expect(bar(tester).hasContent, isTrue);
        expect(bar(tester).peak, closeTo(0.5, 0.01));
      });

      testWidgets('is live on a stopped track', (tester) async {
        seed(const LooperState());
        await pumpLeaf(tester, inputMeter(hasContent: true, frozen: true));

        expect(bar(tester).frozen, isFalse);
      });

      testWidgets('switching the source starts a new bar', (tester) async {
        when(() => repository.meters).thenReturn(
          const MeterLevels(tracks: [TrackLevels(peak: 0.25, input: 0.75)]),
        );
        seed(const LooperState());
        await pumpLeaf(tester, inputMeter());
        final first = tester.state(find.byType(PeakMeterBar));

        await pumpLeaf(tester, meter(0));

        expect(tester.state(find.byType(PeakMeterBar)), isNot(first));
        expect(bar(tester).peak, closeTo(0.25, 0.01));
      });
    });

    group('following both (#1955)', () {
      Widget bothMeter() => const TrackPeakMeter(
        channel: 0,
        color: Colors.red,
        hasContent: true,
        frozen: false,
        source: MeterSource.both,
      );

      PeakMeterBar bar(WidgetTester tester) =>
          tester.widget<PeakMeterBar>(find.byType(PeakMeterBar));

      testWidgets('draws the louder of the playback and the input', (
        tester,
      ) async {
        when(() => repository.meters).thenReturn(
          const MeterLevels(tracks: [TrackLevels(peak: 0.25, input: 0.75)]),
        );
        seed(const LooperState());
        await pumpLeaf(tester, bothMeter());
        expect(bar(tester).peak, closeTo(0.75, 0.01));

        levels.add(
          const MeterLevels(tracks: [TrackLevels(peak: 0.6, input: 0.1)]),
        );
        await tester.pump();
        await tester.pump();
        expect(bar(tester).peak, closeTo(0.6, 0.01));
      });
    });
  });

  group('PeakMeterBar clip cap', () {
    Widget bar({required double peak, bool frozen = false}) => PeakMeterBar(
      peak: peak,
      color: Colors.green,
      hasContent: true,
      frozen: frozen,
      clipColor: Colors.red,
    );

    testWidgets('appears on a full-scale peak and holds across quieter '
        'ticks', (tester) async {
      seed(const LooperState());
      await pumpLeaf(tester, bar(peak: 0.5));
      expect(find.byKey(const Key('meter_clip_cap')), findsNothing);

      await pumpLeaf(tester, bar(peak: 1));
      expect(find.byKey(const Key('meter_clip_cap')), findsOneWidget);

      // The next, quieter tick still shows the cap: a single hot block must
      // survive long enough to be seen.
      await pumpLeaf(tester, bar(peak: 0.3));
      expect(find.byKey(const Key('meter_clip_cap')), findsOneWidget);
    });

    testWidgets('never shows on a stopped track', (tester) async {
      seed(const LooperState());
      await pumpLeaf(tester, bar(peak: 1));
      expect(find.byKey(const Key('meter_clip_cap')), findsOneWidget);
      await pumpLeaf(tester, bar(peak: 0, frozen: true));
      expect(find.byKey(const Key('meter_clip_cap')), findsNothing);
    });

    testWidgets('retires after the hold with no further ticks', (tester) async {
      // One hot block, then silence: nothing rebuilds the bar again, so the
      // cap must retire on its own clock rather than on the next rebuild.
      seed(const LooperState());
      await pumpLeaf(tester, bar(peak: 1));
      expect(find.byKey(const Key('meter_clip_cap')), findsOneWidget);

      await tester.pump(PeakMeterBar.clipHold ~/ 2);
      expect(find.byKey(const Key('meter_clip_cap')), findsOneWidget);

      await tester.pump(PeakMeterBar.clipHold);
      expect(find.byKey(const Key('meter_clip_cap')), findsNothing);
    });

    testWidgets('a fresh clip restarts the hold', (tester) async {
      seed(const LooperState());
      await pumpLeaf(tester, bar(peak: 1));
      await tester.pump(PeakMeterBar.clipHold ~/ 2);
      await pumpLeaf(tester, bar(peak: 1));
      await tester.pump(PeakMeterBar.clipHold ~/ 2);
      // Half a hold after the FIRST clip's retirement would have fallen.
      expect(find.byKey(const Key('meter_clip_cap')), findsOneWidget);
      await tester.pump(PeakMeterBar.clipHold);
      expect(find.byKey(const Key('meter_clip_cap')), findsNothing);
    });

    testWidgets('is absent without a clip colour', (tester) async {
      seed(const LooperState());
      await pumpLeaf(
        tester,
        const PeakMeterBar(
          peak: 1,
          color: Colors.green,
          hasContent: true,
          frozen: false,
        ),
      );
      expect(find.byKey(const Key('meter_clip_cap')), findsNothing);
    });
  });

  group('PeakMeterBar fill', () {
    Widget bar({Color? bottom}) => PeakMeterBar(
      peak: 0.5,
      color: const Color(0xFF42E700),
      bottomColor: bottom,
      hasContent: true,
      frozen: false,
    );

    testWidgets('is a gradient from the colour to the foot colour', (
      tester,
    ) async {
      seed(const LooperState());
      await pumpLeaf(tester, bar(bottom: const Color(0xFF217500)));
      final fill = tester.widget<Container>(
        find.byKey(const Key('meter_gradient_fill')),
      );
      final gradient =
          (fill.decoration! as BoxDecoration).gradient! as LinearGradient;
      expect(gradient.colors, const [Color(0xFF42E700), Color(0xFF217500)]);
      expect(gradient.begin, Alignment.topCenter);
      expect(gradient.end, Alignment.bottomCenter);
      // The gradient spans the fill, which keeps the leaf's full width.
      expect(
        tester.getSize(find.byKey(const Key('meter_gradient_fill'))).width,
        100,
      );
    });

    testWidgets('is solid without a foot colour', (tester) async {
      seed(const LooperState());
      await pumpLeaf(tester, bar());
      expect(find.byKey(const Key('meter_gradient_fill')), findsNothing);
      final fill =
          tester
                  .widget<FractionallySizedBox>(
                    find.byType(FractionallySizedBox),
                  )
                  .child!
              as Container;
      expect(fill.color, const Color(0xFF42E700));
    });
  });

  group('TrackBarSegments', () {
    // The playhead is read from the repository's live playheads by channel,
    // not from the looper state (#1563).
    const bar = TrackBarSegments(
      channel: 0,
      state: LooperMeterState.playing,
      colour: Colors.green,
      bars: 1,
    );

    double? drawn(WidgetTester tester) => tester
        .widget<FractionallySizedBox>(find.byType(FractionallySizedBox).first)
        .widthFactor;

    testWidgets("fills to the track's own playhead", (tester) async {
      when(() => repository.playhead)
          .thenReturn(const Playhead(tracks: [0.25]));
      seed(const LooperState());
      await pumpLeaf(tester, bar);

      expect(drawn(tester), 0.25);
    });

    testWidgets('one segment per bar: done bars full, the current one '
        'filling', (tester) async {
      when(() => repository.playhead)
          .thenReturn(const Playhead(tracks: [0.625]));
      seed(const LooperState());
      await pumpLeaf(
        tester,
        // In a column, as on a track column, so it takes its own height.
        const Column(
          children: [
            TrackBarSegments(
              channel: 0,
              state: LooperMeterState.playing,
              colour: Colors.green,
              bars: 4,
            ),
          ],
        ),
      );
      final fills = tester
          .widgetList<FractionallySizedBox>(find.byType(FractionallySizedBox))
          .map((box) => box.widthFactor)
          .toList();
      expect(fills, [1, 1, 0.5, 0]);
      expect(
        tester.getSize(find.byType(TrackBarSegments)).height,
        TrackBarSegments.height,
      );
    });

    testWidgets('a stopped track draws every segment full and grey', (
      tester,
    ) async {
      seed(const LooperState());
      await pumpLeaf(
        tester,
        const TrackBarSegments(
          channel: 0,
          state: LooperMeterState.stopped,
          colour: Colors.green,
          bars: 2,
        ),
      );
      final fills = tester
          .widgetList<FractionallySizedBox>(find.byType(FractionallySizedBox))
          .map((box) => box.widthFactor);
      expect(fills, [1, 1]);
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is ColoredBox &&
              widget.color == StagePalette.standard.segmentStopped,
        ),
        findsNWidgets(2),
      );
    });

    testWidgets('a long loop draws at most 16 segments', (tester) async {
      seed(const LooperState());
      await pumpLeaf(
        tester,
        const TrackBarSegments(
          channel: 0,
          state: LooperMeterState.playing,
          colour: Colors.green,
          bars: 64,
        ),
      );
      expect(
        find.byType(FractionallySizedBox),
        findsNWidgets(TrackBarSegments.maxSegments),
      );
    });

    testWidgets('follows the live playhead', (tester) async {
      seed(const LooperState());
      await pumpLeaf(tester, bar);
      expect(drawn(tester), 0);

      playheads.add(const Playhead(tracks: [0.5]));
      await tester.pump();
      await tester.pump();

      expect(drawn(tester), 0.5);
    });

    testWidgets('stops following while its route is not drawn, and shows the '
        'latest playhead when it is again', (tester) async {
      seed(const LooperState());
      await pumpLeaf(tester, bar, drawn: false);
      expect(playheads.hasListener, isFalse);

      when(() => repository.playhead)
          .thenReturn(const Playhead(tracks: [0.75]));
      await pumpLeaf(tester, bar);
      await tester.pump();

      expect(playheads.hasListener, isTrue);
      expect(drawn(tester), 0.75);
    });

    testWidgets('an empty or dropped channel reads 0', (tester) async {
      when(() => repository.playhead).thenReturn(const Playhead(tracks: [0.5]));
      seed(const LooperState(tracks: [Track()]));
      await pumpLeaf(
        tester,
        const TrackBarSegments(
          channel: 3,
          state: LooperMeterState.playing,
          colour: Colors.green,
          bars: 1,
        ),
      );

      expect(drawn(tester), 0);
    });
  });
}
