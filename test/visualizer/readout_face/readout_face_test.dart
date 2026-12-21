import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/theme/readout_palette.dart';
import 'package:segno/visualizer/readout_face/readout_face.dart';

import '../../helpers/helpers.dart';

const _all = ReadoutViews(
  shown: [
    ReadoutView.selectedTrack,
    ReadoutView.tracks,
    ReadoutView.time,
    ReadoutView.song,
  ],
);

const _tracks = [
  ReadoutTrack(
    channel: 0,
    name: 'Intro',
    state: 'playing',
    bars: 2,
    primary: true,
    progress: 0.5,
  ),
  ReadoutTrack(channel: 1, name: 'Verse', state: 'stopped', bars: 4),
  ReadoutTrack(channel: 2, name: 'Chorus', state: 'stopped', bars: 4),
  ReadoutTrack(channel: 3, name: 'Track 4', state: 'empty'),
  ReadoutTrack(channel: 4, name: 'Track 5', state: 'empty'),
];

void main() {
  late ValueNotifier<WaveformFrame> frame;

  setUp(() {
    frame = ValueNotifier<WaveformFrame>((
      samples: Float32List.fromList([0, 0.5, 1, 0.5]),
      progress: 0.25,
      selectedTrack: 'Intro',
    ));
  });
  tearDown(() => frame.dispose());

  Future<void> pump(
    WidgetTester tester,
    PerformanceReadout readout, {
    ReadoutView view = ReadoutView.selectedTrack,
  }) async {
    tester.view
      ..physicalSize = const Size(1024, 600)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpApp(
      ReadoutFace(readout: readout, frame: frame, view: view),
    );
    await tester.pumpAndSettle();
  }

  group(ReadoutFace, () {
    testWidgets('the selected track shows its name, state and bars', (
      tester,
    ) async {
      await pump(
        tester,
        PerformanceReadout(selected: _tracks.first, tracks: _tracks),
      );
      expect(find.text('Intro'), findsOneWidget);
      expect(find.text('Playing'), findsOneWidget);
      expect(find.byKey(const Key('console_readout_crown')), findsOneWidget);
      expect(find.byKey(const Key('console_readout_waveform')), findsOneWidget);
      expect(find.byKey(const Key('readout_view_dots')), findsNothing);
    });

    testWidgets('dots show when more than one view is on', (tester) async {
      await pump(
        tester,
        PerformanceReadout(selected: _tracks.first, views: _all),
      );
      expect(find.byKey(const Key('readout_view_dots')), findsOneWidget);
    });

    testWidgets('Tracks shows the four tracks of the bank on', (
      tester,
    ) async {
      await pump(
        tester,
        const PerformanceReadout(tracks: _tracks, views: _all),
        view: ReadoutView.tracks,
      );
      for (final channel in [0, 1, 2, 3]) {
        expect(
          find.byKey(Key('readout_track_tile_$channel')),
          findsOneWidget,
        );
      }
      expect(find.byKey(const Key('readout_track_tile_4')), findsNothing);
    });

    testWidgets('Time shows bar and beat, or a dash with no grid', (
      tester,
    ) async {
      await pump(
        tester,
        const PerformanceReadout(
          beat: 2,
          loopBar: 3,
          loopBars: 4,
          views: _all,
        ),
        view: ReadoutView.time,
      );
      // The beat crosses 0-based; the figure counts from 1.
      expect(find.text('3.3'), findsOneWidget);

      await pump(
        tester,
        const PerformanceReadout(views: _all),
        view: ReadoutView.time,
      );
      expect(find.text('—'), findsOneWidget);
    });

    testWidgets('Song marks the section that sounds and the one queued', (
      tester,
    ) async {
      await pump(
        tester,
        const PerformanceReadout(
          tracks: _tracks,
          views: _all,
          song: true,
          songNow: 0,
          songNext: 1,
          songBarsLeft: 2,
        ),
        view: ReadoutView.song,
      );
      expect(find.byKey(const Key('readout_song_section_0')), findsOneWidget);
      expect(find.byKey(const Key('readout_song_section_1')), findsOneWidget);
      expect(find.text('2 bars left'), findsOneWidget);
      expect(find.text('NEXT'), findsOneWidget);
    });

    testWidgets('a count-in takes over whichever view is on', (tester) async {
      await pump(
        tester,
        const PerformanceReadout(countInBeatsLeft: 3, views: _all),
        view: ReadoutView.time,
      );
      expect(find.byKey(const Key('readout_countdown')), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
      expect(find.byKey(const Key('readout_time_figure')), findsNothing);
    });

    testWidgets('Tuner mode shows the note it hears', (tester) async {
      await pump(
        tester,
        const PerformanceReadout(
          mode: 'tuner',
          tuner: ReadoutTuner(note: 'A', octave: 4, cents: 0),
        ),
      );
      expect(find.byKey(const Key('readout_tuner')), findsOneWidget);
      expect(find.textContaining('A'), findsWidgets);
    });

    testWidgets('a swipe reports its direction; a slow drag none', (
      tester,
    ) async {
      final swipes = <int>[];
      tester.view
        ..physicalSize = const Size(1024, 600)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpApp(
        ReadoutFace(
          readout: const PerformanceReadout(views: _all),
          frame: frame,
          view: ReadoutView.selectedTrack,
          onSwipe: swipes.add,
        ),
      );
      final center = tester.getCenter(find.byType(ReadoutFace));
      await tester.flingFrom(center, const Offset(-300, 0), 1500);
      await tester.flingFrom(center, const Offset(300, 0), 1500);
      await tester.flingFrom(center, const Offset(-300, 0), 100);
      await tester.pumpAndSettle();
      expect(swipes, [1, -1]);
    });

    testWidgets('draws on the readout ground', (tester) async {
      await pump(tester, const PerformanceReadout());
      expect(
        tester
            .widgetList<ColoredBox>(find.byType(ColoredBox))
            .map((box) => box.color),
        contains(ReadoutPalette.ground),
      );
    });
  });
}
