@Tags(['screenshots'])
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/visualizer/waveform_window.dart';

import '../helpers/screenshot_fonts.dart';
import '../settings/view/destination_harness.dart';

/// The 7" readout's views and take-overs (SEG-237, boards `Readouts`,
/// `Readout views`) at the panel's native 1024x600, pixel ratio 1.6, as
/// homescreen.toml runs it, and Setup › Displays › Readout views
/// (`Setup: readout views`) at 1920x1080. Rendered with
///
///   flutter test --tags screenshots --update-goldens \
///     test/screenshots/readout_views_screenshots_test.dart
///
/// The `frames` group writes one PNG per 60 Hz frame of each animation, for
/// the review videos.
void main() {
  setUpAll(() async {
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
  });

  /// A plucked pattern, four hits a bar over four bars.
  final samples = Float32List.fromList([
    for (var i = 0; i < 512; i++)
      0.25 + 0.6 * math.exp(-((i % 32) / 9)) * (0.8 + 0.2 * math.sin(i * 0.7)),
  ]);

  const views = ReadoutViews(
    shown: [
      ReadoutView.selectedTrack,
      ReadoutView.tracks,
      ReadoutView.time,
      ReadoutView.song,
    ],
  );

  const tracks = [
    ReadoutTrack(
      channel: 0,
      name: 'Intro',
      state: 'playing',
      primary: true,
      bars: 4,
      progress: 0.62,
    ),
    ReadoutTrack(
      channel: 1,
      name: 'Verse',
      state: 'overdubbing',
      bars: 8,
      progress: 0.3,
    ),
    ReadoutTrack(channel: 2, name: 'Chorus', state: 'stopped', bars: 4),
    ReadoutTrack(channel: 3, name: 'Track 4', state: 'empty'),
  ];

  PerformanceReadout readout({
    ReadoutViews views = views,
    bool song = false,
    int songNext = -1,
    int songBeatsLeft = 0,
    int countIn = 0,
    String mode = 'record',
    ReadoutTuner? tuner,
  }) => PerformanceReadout(
    selected: tracks.first,
    tracks: tracks,
    beat: 1,
    loopBar: 3,
    loopBars: 4,
    countInBeatsLeft: countIn,
    song: song,
    songNow: song ? 0 : -1,
    songNext: songNext,
    songBarsLeft: song ? 2 : 0,
    songBeatsLeft: songBeatsLeft,
    mode: mode,
    views: views,
    tuner: tuner,
  );

  late ValueNotifier<WaveformFrame> frame;
  late ValueNotifier<PerformanceReadout> pushed;

  Widget app(ReadoutView view, int step) => WaveformWindowApp(
    frame: frame,
    readout: pushed,
    view: view,
    step: step,
    onSwipe: (_) {},
  );

  Future<void> pump(
    WidgetTester tester,
    PerformanceReadout value, {
    ReadoutView view = ReadoutView.selectedTrack,
    bool animate = false,
  }) async {
    tester.view
      ..physicalSize = const Size(1024, 600)
      ..devicePixelRatio = 1.6;
    addTearDown(tester.view.reset);
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        FakeAccessibilityFeatures(disableAnimations: !animate);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    frame = ValueNotifier<WaveformFrame>((
      samples: samples,
      progress: 0.62,
      selectedTrack: 'Intro',
    ));
    pushed = ValueNotifier(value);
    addTearDown(frame.dispose);
    addTearDown(pushed.dispose);
    await tester.pumpWidget(app(view, 0));
    addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
    await tester.pumpAndSettle();
  }

  Future<void> shoot(WidgetTester tester, String name) async {
    expect(tester.takeException(), isNull);
    await expectLater(
      find.byType(WaveformWindowApp),
      matchesGoldenFile('goldens/readout_views_$name.png'),
    );
  }

  final stills = <String, (PerformanceReadout, ReadoutView)>{
    'selected_track': (readout(), ReadoutView.selectedTrack),
    'selected_track_alone': (
      readout(views: const ReadoutViews()),
      ReadoutView.selectedTrack,
    ),
    'tracks': (readout(), ReadoutView.tracks),
    'time': (readout(), ReadoutView.time),
    'song': (
      readout(song: true, songNext: 1, songBeatsLeft: 9),
      ReadoutView.song,
    ),
    'countdown_section': (
      readout(song: true, songNext: 1, songBeatsLeft: 3),
      ReadoutView.song,
    ),
    'countdown_count_in': (readout(countIn: 3), ReadoutView.time),
    'tuner': (
      readout(
        mode: 'tuner',
        tuner: const ReadoutTuner(note: 'A', octave: 2, cents: -12),
      ),
      ReadoutView.selectedTrack,
    ),
    'tuner_in_tune': (
      readout(
        mode: 'tuner',
        tuner: const ReadoutTuner(note: 'E', octave: 2, cents: 1),
      ),
      ReadoutView.selectedTrack,
    ),
    'tuner_silent': (readout(mode: 'tuner'), ReadoutView.selectedTrack),
  };

  for (final MapEntry(key: name, value: (value, view)) in stills.entries) {
    testWidgets(name, (tester) async {
      await pump(tester, value, view: view);
      await shoot(tester, name);
    }, skip: !rendersScreenshots);
  }

  testWidgets('setup', (tester) async {
    resetSegnoNavigatorForTest();
    final harness = DestinationHarness();
    await harness.pump(tester);
    unawaited(openDisplaySettings());
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/readout_views_displays.png'),
    );
    await tester.tap(find.byKey(const Key('displays_readout_views')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/readout_views_setup_default.png'),
    );
    for (final view in ['tracks', 'time']) {
      await tester.tap(find.byKey(Key('readout_views_switch_$view')));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byKey(const Key('readout_views_start_time')));
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/readout_views_setup.png'),
    );
  }, skip: !rendersScreenshots);

  group('frames', () {
    const frameTime = Duration(microseconds: 16667);

    /// Writes [stills] frames, then for each step runs it and writes its
    /// frames, one PNG per 60 Hz frame.
    Future<void> record(
      WidgetTester tester,
      Finder target,
      String name,
      List<(Future<void> Function(), int)> steps, {
      int stills = 6,
    }) async {
      var n = 0;
      Future<void> frames(int count) async {
        for (var i = 0; i < count; i++) {
          n++;
          await expectLater(
            target,
            matchesGoldenFile(
              'goldens/frames/$name/frame_${n.toString().padLeft(4, '0')}.png',
            ),
          );
          await tester.pump(frameTime);
        }
      }

      await frames(stills);
      for (final (act, count) in steps) {
        await act();
        await frames(count);
      }
    }

    testWidgets('a swipe slides to the next view', (tester) async {
      await pump(tester, readout(), animate: true);
      await record(
        tester,
        find.byType(WaveformWindowApp),
        'readout-swipe',
        [
          (() => tester.pumpWidget(app(ReadoutView.tracks, 1)), 18),
          (() => tester.pumpWidget(app(ReadoutView.time, 1)), 18),
          (() => tester.pumpWidget(app(ReadoutView.tracks, -1)), 18),
        ],
      );
    }, skip: !rendersScreenshots);

    testWidgets('a count-in fades over the view and away', (tester) async {
      await pump(tester, readout(), view: ReadoutView.time, animate: true);
      await record(
        tester,
        find.byType(WaveformWindowApp),
        'readout-takeover',
        [
          (() async => pushed.value = readout(countIn: 3), 30),
          (() async => pushed.value = readout(), 18),
        ],
      );
    }, skip: !rendersScreenshots);

    testWidgets('a Setup switch slides its knob', (tester) async {
      resetSegnoNavigatorForTest();
      final harness = DestinationHarness();
      await harness.pump(tester);
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures();
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      unawaited(openDisplaySettings());
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('displays_readout_views')));
      await tester.pumpAndSettle();
      Future<void> flip() =>
          tester.tap(find.byKey(const Key('readout_views_switch_time')));
      await record(
        tester,
        find.byType(MaterialApp),
        'readout-setup-switch',
        [(flip, 18), (flip, 18)],
      );
    }, skip: !rendersScreenshots);
  });
}
