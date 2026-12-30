@Tags(['screenshots'])
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart' hide Track;
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_fx.dart';
import 'package:segno/control/model/foot_mixer.dart';
import 'package:segno/l10n/gen/app_localizations.dart';
import 'package:segno/looper/model/interaction_mode.dart';
import 'package:segno/visualizer/application/readout_pedal_facts.dart';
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

  final l10n = lookupAppLocalizations(const Locale('en'));
  // FX's Inputs (SEG-298): the first input's effects on, the second's off.
  const chainOn = (on: true, sounds: true);
  const chainOff = (on: false, sounds: false);
  final fxInputs = projectFootFx(
    const ControlState(
      mode: InteractionMode.fx,
      footFx: FootMixerSelection(domain: FootMixerDomain.inputs),
      fxSwitches: {
        PedalButton.track1: (
          lit: true,
          stale: false,
          press: chainOn,
          hold: null,
        ),
        PedalButton.track2: (
          lit: false,
          stale: false,
          press: chainOff,
          hold: null,
        ),
      },
    ),
    const LooperState(status: EngineStatus(inputChannels: 6)),
    chainAt: (at) =>
        at.index < 2 ? [BuiltInEffect(type: TrackEffectType.drive)] : null,
  );
  ReadoutPedals? pedalsOf(String mode, {AppLocalizations? words}) =>
      readoutPedalsOf(
        words ?? l10n,
        inputName: (input) => 'Input ${input + 1}',
        mode: InteractionMode.values.byName(mode),
        bank: 0,
        pedalSetup: PedalSetup.fresh,
        trackNames: const ['GUITAR', 'BOOM', 'RC20', 'VOX', '', '', '', ''],
        selected: (channel: 0, undoAlone: true, redoAlone: true),
        fx: fxInputs,
      );

  const all = ReadoutViews(
    shown: [
      ReadoutView.selectedTrack,
      ReadoutView.tracks,
      ReadoutView.time,
      ReadoutView.pedals,
      ReadoutView.levels,
    ],
  );

  const levels = ReadoutLevels(
    inputs: [
      ReadoutMeter(name: 'Guitar', fill: 72, peak: 80),
      ReadoutMeter(name: 'Vocal mic', fill: 96, peak: 99, clip: true),
      ReadoutMeter(name: 'Synth', fill: 58, peak: 66),
    ],
    outputs: [
      ReadoutMeter(name: 'Main', fill: 70, peak: 78),
      ReadoutMeter(name: 'Monitor', fill: 64, peak: 71),
    ],
    clipped: 'in:1',
    clippedAgo: 2,
  );

  const following = ReadoutViews(follow: true);

  /// The first track, waiting to start or stop (SEG-201).
  ReadoutTrack waitingTrack(TrackWait wait) => ReadoutTrack(
    channel: tracks.first.channel,
    name: tracks.first.name,
    primary: tracks.first.primary,
    bars: tracks.first.bars,
    state: wait == TrackWait.start ? 'stopped' : 'playing',
    wait: wait.name,
  );

  PerformanceReadout readout({
    ReadoutViews views = views,
    bool song = false,
    int songNext = -1,
    int songBeatsLeft = 0,
    int countIn = 0,
    String mode = 'record',
    ReadoutTuner? tuner,
    ReadoutLevels? levels,
    TrackWait? wait,
    int waitBeatsLeft = 0,
    AppLocalizations? words,
  }) => PerformanceReadout(
    selected: wait == null ? tracks.first : waitingTrack(wait),
    waitBeatsLeft: waitBeatsLeft,
    tracks: [
      if (wait == null) tracks.first else waitingTrack(wait),
      ...tracks.skip(1),
    ],
    beat: 1,
    loopBar: 3,
    loopBars: 4,
    loopBeats: 16,
    countInBeatsLeft: countIn,
    song: song,
    songNow: song ? 0 : -1,
    songNext: songNext,
    songBarsLeft: song ? 2 : 0,
    songBeatsLeft: songBeatsLeft,
    mode: mode,
    views: views,
    tuner: tuner,
    pedals: pedalsOf(mode, words: words),
    levels: levels,
  );

  /// A loop of 7 beats in 4/4, whose last bar is short.
  PerformanceReadout beatsReadout({required int bar}) => PerformanceReadout(
    tracks: const [
      ReadoutTrack(
        channel: 0,
        name: 'Intro',
        state: 'playing',
        beats: 7,
        progress: 0.62,
      ),
      ReadoutTrack(
        channel: 1,
        name: 'Verse',
        state: 'overdubbing',
        beats: 7,
        progress: 0.62,
      ),
      ReadoutTrack(channel: 2, name: 'Chorus', state: 'stopped', beats: 7),
      ReadoutTrack(channel: 3, name: 'Track 4', state: 'empty'),
    ],
    beat: 2,
    loopBar: bar,
    loopBeats: 7,
    views: views,
  );

  late ValueNotifier<WaveformFrame> frame;
  late ValueNotifier<PerformanceReadout> pushed;
  late ValueNotifier<ReadoutView> on;
  late ValueNotifier<bool> changed;

  /// The readout, turned to the view a finger settles on, as the readout
  /// screen does.
  Widget app() => ListenableBuilder(
    listenable: Listenable.merge([on, changed]),
    builder: (context, _) => WaveformWindowApp(
      frame: frame,
      readout: pushed,
      view: on.value,
      onView: (next) => on.value = next,
      footModeChanged: changed.value,
    ),
  );

  Future<void> pump(
    WidgetTester tester,
    PerformanceReadout value, {
    ReadoutView view = ReadoutView.selectedTrack,
    bool animate = false,
    bool footModeChanged = false,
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
    on = ValueNotifier(view);
    changed = ValueNotifier(footModeChanged);
    addTearDown(changed.dispose);
    addTearDown(frame.dispose);
    addTearDown(pushed.dispose);
    addTearDown(on.dispose);
    await tester.pumpWidget(app());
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
    'time_beats_first_bar': (beatsReadout(bar: 1), ReadoutView.time),
    'time_beats_last_bar': (beatsReadout(bar: 2), ReadoutView.time),
    'tracks_beats': (beatsReadout(bar: 2), ReadoutView.tracks),
    'song': (
      readout(song: true, songNext: 1, songBeatsLeft: 9),
      ReadoutView.song,
    ),
    'countdown_section': (
      readout(song: true, songNext: 1, songBeatsLeft: 3),
      ReadoutView.song,
    ),
    'track_waits_to_start': (
      readout(wait: TrackWait.start, waitBeatsLeft: 9),
      ReadoutView.tracks,
    ),
    'track_waits_to_stop': (
      readout(wait: TrackWait.end, waitBeatsLeft: 9),
      ReadoutView.selectedTrack,
    ),
    'countdown_track_start': (
      readout(wait: TrackWait.start, waitBeatsLeft: 3),
      ReadoutView.selectedTrack,
    ),
    'countdown_track_stop': (
      readout(wait: TrackWait.end, waitBeatsLeft: 3),
      ReadoutView.selectedTrack,
    ),
    'countdown_count_in': (readout(countIn: 3), ReadoutView.time),
    'tuner': (
      readout(
        mode: 'tuner',
        views: following,
        tuner: const ReadoutTuner(note: 'A', octave: 2, cents: -12),
      ),
      ReadoutView.selectedTrack,
    ),
    'tuner_in_tune': (
      readout(
        mode: 'tuner',
        views: following,
        tuner: const ReadoutTuner(note: 'E', octave: 2, cents: 1),
      ),
      ReadoutView.selectedTrack,
    ),
    'tuner_silent': (
      readout(mode: 'tuner', views: following),
      ReadoutView.selectedTrack,
    ),
    'pedals_fade': (readout(views: all, mode: 'fade'), ReadoutView.pedals),
    'pedals_mixer': (readout(views: all, mode: 'mixer'), ReadoutView.pedals),
    'pedals_tempo': (readout(views: all, mode: 'tempo'), ReadoutView.pedals),
    'pedals_fx_inputs': (readout(views: all, mode: 'fx'), ReadoutView.pedals),
    'pedals_tracks': (readout(views: all), ReadoutView.pedals),
    'pedals_mute': (readout(views: all, mode: 'mute'), ReadoutView.pedals),
    'pedals_mute_es': (
      readout(
        views: all,
        mode: 'mute',
        words: lookupAppLocalizations(const Locale('es')),
      ),
      ReadoutView.pedals,
    ),
    'pedals_custom': (readout(views: all, mode: 'custom'), ReadoutView.pedals),
    'levels': (readout(views: all, levels: levels), ReadoutView.levels),
  };

  for (final mode in ['mixer', 'fade', 'speed', 'tempo']) {
    testWidgets('foot_mode_$mode', (tester) async {
      await pump(
        tester,
        readout(views: all, mode: mode),
        view: ReadoutView.time,
        footModeChanged: true,
      );
      await shoot(tester, 'foot_mode_$mode');
    }, skip: !rendersScreenshots);
  }

  for (final MapEntry(key: name, value: (value, view)) in stills.entries) {
    testWidgets(name, (tester) async {
      await pump(tester, value, view: view);
      await shoot(tester, name);
    }, skip: !rendersScreenshots);
  }

  // The dots follow a finger, not only a view the readout was built on
  // (SEG-340).
  testWidgets('swiped_to_time', (tester) async {
    await pump(tester, readout());
    for (var i = 0; i < 2; i++) {
      await tester.fling(
        find.byKey(const Key('readout_views')),
        const Offset(-200, 0),
        1500,
      );
      await tester.pumpAndSettle();
    }
    await shoot(tester, 'swiped_to_time');
  }, skip: !rendersScreenshots);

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
    for (final view in ['tracks', 'time', 'pedals']) {
      await tester.tap(find.byKey(Key('readout_views_switch_$view')));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byKey(const Key('readout_views_start_time')));
    await tester.tap(find.byKey(const Key('readout_views_follow')));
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

    testWidgets('a finger drags the views, and they settle', (tester) async {
      await pump(tester, readout(), animate: true);
      late TestGesture finger;
      // Down at the right, across half the 640-wide panel in about 150 ms,
      // then let go: the views settle on Tracks. Then a short drag that
      // springs back, and a change no finger made, back to Selected track.
      Future<void> down() async =>
          finger = await tester.startGesture(const Offset(520, 190));
      Future<void> move() => finger.moveBy(const Offset(-36, 0));
      Future<void> nudge() => finger.moveBy(const Offset(-14, 0));
      Future<void> up() => finger.up();
      await record(tester, find.byType(WaveformWindowApp), 'readout-swipe', [
        (down, 1),
        for (var i = 0; i < 9; i++) (move, 1),
        (up, 30),
        (down, 1),
        for (var i = 0; i < 6; i++) (nudge, 1),
        (
          () async {
            await tester.pump(const Duration(milliseconds: 200));
            await up();
          },
          30,
        ),
        (() async => on.value = ReadoutView.selectedTrack, 30),
      ]);
    }, skip: !rendersScreenshots);

    testWidgets('a count-in fades over the view and away', (tester) async {
      await pump(tester, readout(), view: ReadoutView.time, animate: true);
      await record(tester, find.byType(WaveformWindowApp), 'readout-takeover', [
        (() async => pushed.value = readout(countIn: 3), 30),
        (() async => pushed.value = readout(), 18),
      ]);
    }, skip: !rendersScreenshots);

    testWidgets('a foot mode change shows its pedals, then goes', (
      tester,
    ) async {
      await pump(
        tester,
        readout(views: all),
        view: ReadoutView.time,
        animate: true,
      );
      await record(
        tester,
        find.byType(WaveformWindowApp),
        'readout-foot-mode',
        [
          (
            () async {
              pushed.value = readout(views: all, mode: 'mixer');
              changed.value = true;
            },
            30,
          ),
          (() async => changed.value = false, 18),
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
      await record(tester, find.byType(MaterialApp), 'readout-setup-switch', [
        (flip, 18),
        (flip, 18),
      ]);
    }, skip: !rendersScreenshots);
  });
}
