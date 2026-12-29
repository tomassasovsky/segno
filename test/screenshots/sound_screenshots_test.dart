@Tags(['screenshots'])
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue_repository/fx_catalogue_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/app/fx_catalogue_bundle.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/binding/fx_footswitches.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/view/fx/fx_chain_watch.dart';
import 'package:segno/looper/view/sound/board/board_ends.dart';
import 'package:segno/looper/view/sound/sound_page.dart';

import '../helpers/helpers.dart';
import '../helpers/sound_harness.dart';

/// Sound: every kind of board, then what opens over one (SEG-248).
void main() {
  var catalogue = FxCatalogue.empty;

  setUpAll(() async {
    if (!rendersScreenshots) return;
    await loadScreenshotFonts();
    await loadFxStompArt();
    catalogue = await FxCatalogueRepository(
      source: AssetBundleFxCatalogueSource(rootBundle),
    ).catalogue();
  });

  const es = Locale('es');

  void scene(
    String name, {
    SoundPage page = const SoundPage(),
    LooperState Function()? rig,
    Locale? locale,
    bool largeText = false,
    bool named = true,
    String trackName = 'GUITAR',
    bool highContrast = false,
    bool refuses = false,
    Map<int, InputMonitor>? monitors,
    Map<int, InputMonitor> Function()? monitorsOf,
    Map<FxBindingTarget, FxFootswitch> footswitches = const {},
    Set<PedalCtrlJack> ctrl = const {PedalCtrlJack.ctrl1},
    Future<void> Function(WidgetTester tester)? then,
  }) => testWidgets(name, (tester) async {
    final harness = SoundHarness();
    for (final MapEntry(:key, :value) in footswitches.entries) {
      final now = harness.control.state;
      final next = FxFootswitches(
        now.globalBindings,
        now.pedalSetup.external,
      ).moved(key, value);
      harness.control.put(
        now.copyWith(
          globalBindings: next.bindings,
          pedalSetup: now.pedalSetup.copyWith(external: next.external),
        ),
      );
    }
    // Made in the test, once the catalogue is there.
    if (monitorsOf?.call() ?? monitors case final monitors?) {
      when(harness.repository.allMonitors).thenReturn(monitors);
    }
    if (refuses) {
      when(
        () => harness.repository.setMonitorThrough(
          channel: any(named: 'channel'),
          mode: any(named: 'mode'),
        ),
      ).thenReturn(EngineResult.capacity);
    }
    await harness.pump(
      tester,
      ctrl: ctrl,
      rig: (rig ?? soundBoardRig)(),
      page: page,
      locale: locale,
      largeText: largeText,
      named: named,
      trackName: trackName,
      highContrast: highContrast,
      catalogue: catalogue,
    );
    if (then != null) {
      await then(tester);
      await tester.pumpAndSettle();
    }
    // The pictures decode off the test's clock.
    await tester.runAsync(() async {
      for (final image in tester.widgetList<Image>(find.byType(Image))) {
        await precacheImage(
          image.image,
          tester.element(find.byType(SoundPage)),
        );
      }
    });
    await tester.pumpAndSettle();
    await expectLater(
      find.byType(MaterialApp),
      matchesGoldenFile('goldens/$name.png'),
    );
  }, skip: !rendersScreenshots);

  Future<void> tapOn(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

  for (final (suffix, locale, large) in [
    ('', null, false),
    ('_es', es, false),
    ('_es_large', es, true),
  ]) {
    void page(
      String name, {
      FxDestination on = const FxDestination.recordedTrack(0),
      LooperState Function() rig = soundPedalRig,
      Map<int, InputMonitor>? monitors,
      Map<int, InputMonitor> Function()? monitorsOf,
      bool named = true,
      Future<void> Function(WidgetTester tester)? then,
    }) => scene(
      '$name$suffix',
      page: SoundPage(initial: on),
      rig: rig,
      monitors: monitors,
      monitorsOf: monitorsOf,
      named: named,
      locale: locale,
      largeText: large,
      then: then,
    );

    page('sound_track');
    page('sound_track_many', on: const FxDestination.recordedTrack(1));
    page('sound_track_pair', on: const FxDestination.recordedTrack(2));
    page('sound_track_box', on: const FxDestination.recordedTrack(3));
    page(
      'sound_track_box_shared',
      on: const FxDestination.recordedTrack(3),
      then: (tester) =>
          tester.tap(find.byKey(const ValueKey(('board_case', true)))),
    );
    void crowded(
      String name, {
      int track = 0,
      int first = 9,
      Future<void> Function(WidgetTester tester)? then,
    }) => scene(
      '$name$suffix',
      page: SoundPage(initial: FxDestination.recordedTrack(track)),
      rig: () => soundCrowdedRig(first: first),
      locale: locale,
      largeText: large,
      then: then,
    );

    crowded('sound_deck');
    crowded('sound_deck_20', first: 20);
    crowded('sound_deck_64', first: 64);
    crowded('sound_deck_two_inputs', track: 1);
    crowded('sound_deck_long_input', track: 2);
    crowded(
      'sound_deck_short_input',
      track: 2,
      then: (tester) => tapOn(tester, 'board_input_1'),
    );
    crowded(
      'sound_deck_shared',
      track: 3,
      then: (tester) =>
          tester.tap(find.byKey(const ValueKey(('board_case', true)))),
    );
    page('sound_track_empty', on: const FxDestination.recordedTrack(4));
    page('sound_input', on: const FxDestination.liveInput(0));
    // Two outputs with no names of their own, clear of the cable.
    page(
      'sound_input_two_outputs',
      on: const FxDestination.liveInput(0),
      monitors: {
        0: InputMonitor(
          input: 0,
          outputMask: 0xF,
          mode: MonitorMode.on,
          effects: [soundPedal('m1', 'Overdrive')],
        ),
      },
      named: false,
    );
    // A preset that changes its level ends in a Volume pedal (SEG-285).
    Map<int, InputMonitor> cleanRhythm() => {
      0: InputMonitor(
        input: 0,
        mode: MonitorMode.on,
        effects: [
          for (final (i, fx) in fxFactoryRack(
            catalogue
                .family('Guitar Rack')!
                .presets
                .firstWhere((p) => p.name == 'Clean Rhythm'),
            placement: FxPlacement.pre,
            into: const FxRack(id: 'r', name: 'Clean Rhythm', art: 'guitar'),
            onlyEnabled: true,
          ).indexed)
            fx.copyWith(slotId: 'v$i'),
        ],
      ),
    };
    page(
      'sound_preset_volume',
      on: const FxDestination.liveInput(0),
      monitorsOf: cleanRhythm,
    );
    page(
      'sound_preset_volume_closeup',
      on: const FxDestination.liveInput(0),
      monitorsOf: cleanRhythm,
      then: (tester) => tester.tapAt(
        tester.getRect(soundPedalArt('v3')).topCenter + const Offset(0, 60),
      ),
    );
    page('sound_output', on: const FxDestination.output(0));

    // Solo, Trails and a pedal's footswitch (SEG-246).
    const loop = FxAddress(stage: FxStage.loop, lane: 0);
    const reverb = FxSlotTarget(
      address: FxAddress(stage: FxStage.track),
      slotId: 't0 Reverb',
    );
    const drive = FxSlotTarget(address: loop, slotId: 't0-0 1 Overdrive');
    void left(
      String name, {
      Map<FxBindingTarget, FxFootswitch> footswitches = const {},
      LooperState Function() rig = soundPedalRig,
      int track = 0,
      Set<PedalCtrlJack> ctrl = const {PedalCtrlJack.ctrl1},
      Future<void> Function(WidgetTester tester)? then,
    }) => scene(
      '$name$suffix',
      page: SoundPage(initial: FxDestination.recordedTrack(track)),
      rig: rig,
      footswitches: footswitches,
      ctrl: ctrl,
      locale: locale,
      largeText: large,
      then: then,
    );
    Future<void> openFootswitch(WidgetTester tester) async {
      await tester.tapAt(
        tester.getRect(soundPedalArt('t0-0 1 Overdrive')).topCenter +
            const Offset(0, 60),
      );
      await tester.pumpAndSettle();
      await tapOn(tester, 'board_footswitch');
    }

    LooperState soloed() {
      final rig = soundPedalRig();
      return LooperState(
        tracks: [
          soundTrackWith(rig.tracks.first, solo: true),
          ...rig.tracks.skip(1),
        ],
        status: rig.status,
        outputBusCount: rig.outputBusCount,
      );
    }

    final third = ConsoleFootswitch.all[2];
    left('sound_solo', rig: soloed);
    left('sound_trails', then: (tester) => tapOn(tester, 'board_trails'));
    left(
      'sound_footswitch_none',
      footswitches: {reverb: third},
      then: openFootswitch,
    );
    left(
      'sound_footswitch',
      footswitches: {reverb: third, drive: ConsoleFootswitch.all[0]},
      then: openFootswitch,
    );
    left(
      'sound_footswitch_jacks',
      ctrl: PedalCtrlJack.values.toSet(),
      footswitches: {
        reverb: const JackFootswitch(PedalCtrlJack.ctrl2, 0),
        drive: ConsoleFootswitch.all.last,
      },
      then: openFootswitch,
    );
    left(
      'sound_footswitch_closeup',
      footswitches: {reverb: third, drive: ConsoleFootswitch.all[0]},
      then: (tester) async {
        await openFootswitch(tester);
        await tapOn(tester, 'board_footswitch');
      },
    );
    left(
      'sound_footswitch_board',
      footswitches: {reverb: third, drive: ConsoleFootswitch.all[0]},
    );
    for (final (name, rig, track) in [
      ('pair', soundPedalRig, 2),
      ('box', soundPedalRig, 3),
      ('deck', soundCrowdedRig, 0),
      ('deck_two', soundCrowdedRig, 1),
    ]) {
      final on = [
        for (final lane in [0, 1])
          FxAddress(stage: FxStage.loop, index: track, lane: lane),
        FxAddress(stage: FxStage.track, index: track),
      ];
      left(
        'sound_footswitch_$name',
        track: track,
        rig: rig,
        footswitches: {
          for (final (i, target) in [
            for (final address in on)
              for (final fx in fxChainAt(rig(), address))
                FxSlotTarget(address: address, slotId: fx.slotId!),
          ].take(9).indexed)
            target: ConsoleFootswitch.all[i],
        },
      );
    }
    // The footswitch of a whole track or input (SEG-246).
    left(
      'sound_footswitch_track',
      then: (tester) => tapOn(tester, 'board_whole_footswitch'),
    );
    left(
      'sound_footswitch_track_two',
      footswitches: {
        const FxChainTarget(FxAddress(stage: FxStage.track)):
            ConsoleFootswitch.all[4],
      },
      then: (tester) => tapOn(tester, 'board_whole_footswitch'),
    );
    for (final (name, on) in [
      ('none', <FxBindingTarget, FxFootswitch>{}),
      (
        'five',
        {
          const FxChainTarget(FxAddress(stage: FxStage.input)):
              ConsoleFootswitch.all[4],
        },
      ),
    ]) {
      scene(
        'sound_footswitch_input_$name$suffix',
        page: const SoundPage(initial: FxDestination.liveInput(0)),
        rig: soundPedalRig,
        footswitches: on,
        locale: locale,
        largeText: large,
        then: (tester) => tapOn(tester, 'board_whole_footswitch'),
      );
    }
    page('sound_all', on: const FxDestination.allTracks());
    page('sound_levels', then: (tester) => tapOn(tester, 'board_levels'));

    // Monitor through track (SEG-125): its line on every kind of board, then
    // what its menu says in every state. No board draws it.
    for (final (at, track, rig) in throughBoards) {
      scene(
        'sound_through_at_$at$suffix',
        page: SoundPage(initial: FxDestination.recordedTrack(track)),
        rig: rig,
        trackName: at == 'long_name' ? 'ACOUSTIC GUITAR AND VOCALS' : 'GUITAR',
        locale: locale,
        largeText: large,
      );
    }
    for (final (state, rig, monitors) in throughStates) {
      scene(
        'sound_through_$state$suffix',
        page: const SoundPage(initial: FxDestination.recordedTrack(0)),
        rig: rig,
        monitors: monitors,
        locale: locale,
        largeText: large,
        then: (tester) => tapOn(tester, 'board_through'),
      );
    }
    scene(
      'sound_through_deck_menu$suffix',
      page: const SoundPage(initial: FxDestination.recordedTrack(0)),
      rig: throughDeck,
      locale: locale,
      largeText: large,
      then: (tester) => tapOn(tester, 'board_through'),
    );
    scene(
      'sound_through_refused$suffix',
      page: const SoundPage(initial: FxDestination.recordedTrack(0)),
      rig: soundPedalRig,
      refuses: true,
      locale: locale,
      largeText: large,
      then: (tester) async {
        await tapOn(tester, 'board_through');
        await tester.tap(find.byKey(const ValueKey(MonitorThrough.armed)));
      },
    );
    page(
      'sound_closeup',
      then: (tester) => tester.tapAt(
        tester.getRect(soundPedalArt('t0-0 1 Overdrive')).topCenter +
            const Offset(0, 60),
      ),
    );
    page(
      'sound_shelf',
      then: (tester) =>
          tester.tap(find.byKey(const ValueKey(('board_add', 0)))),
    );
    page(
      'sound_shelf_control',
      then: (tester) async {
        await tester.tap(find.byKey(const ValueKey(('board_add', 0))));
        await tester.pumpAndSettle();
        // Twice: the list learns its length as it goes.
        for (var i = 0; i < 2; i++) {
          await tester.drag(find.byType(ListView).last, const Offset(-9000, 0));
          await tester.pumpAndSettle();
        }
      },
    );
    page('sound_ready', then: (tester) => tapOn(tester, 'board_sound'));
    page(
      'sound_outputs',
      on: const FxDestination.liveInput(0),
      then: (tester) => tapOn(tester, 'board_outputs'),
    );
    // The ? after a setting's title (SEG-290).
    Future<void> explain(
      WidgetTester tester,
      String menu,
      String Function(AppLocalizations l10n) title,
    ) async {
      await tapOn(tester, menu);
      final l10n = lookupAppLocalizations(locale ?? const Locale('en'));
      await tapOn(tester, 'explain_${title(l10n)}');
    }

    page(
      'sound_outputs_explain',
      on: const FxDestination.liveInput(0),
      then: (tester) =>
          explain(tester, 'board_outputs', (l10n) => l10n.soundHearLive),
    );
    page(
      'sound_through_explain',
      then: (tester) =>
          explain(tester, 'board_through', (l10n) => l10n.monitorThrough),
    );
    page(
      'sound_missing_input',
      on: const FxDestination.recordedTrack(4),
      rig: () => soundPedalRig(inputChannels: 1),
      then: (tester) => tester.tap(find.byType(BoardSource)),
    );
    page(
      'sound_missing_recorded',
      on: const FxDestination.recordedTrack(2),
      rig: () => soundPedalRig(inputChannels: 1),
    );
    page(
      'sound_missing_output',
      on: const FxDestination.recordedTrack(1),
      rig: () => soundBoardRig(outputChannels: 2),
      then: (tester) => tapOn(tester, 'board_outputs'),
    );
  }

  scene(
    'sound_through_high_contrast',
    page: const SoundPage(initial: FxDestination.recordedTrack(0)),
    rig: () => soundThroughRig(armedTrack: 0),
    highContrast: true,
    then: (tester) => tapOn(tester, 'board_through'),
  );
}

/// Track 1 with three rows of pedals of its own, heard on its input.
LooperState throughDeck() => soundThroughRig(
  on: soundCrowdedRig(first: 20),
  armedTrack: 0,
  change: (track) => soundTrackWith(
    track,
    effects: track.lanes.first.effects,
    lanes: const [Lane(inputChannel: 0, lengthFrames: 48000)],
  ),
);

/// Monitor through track at rest: the kind of board, its track and the rig.
final List<(String, int, LooperState Function())> throughBoards = [
  ('off', 0, soundPedalRig),
  ('armed', 0, () => soundThroughRig(armedTrack: 0)),
  (
    'recording',
    0,
    () => soundThroughRig(mode: MonitorThrough.recording, armedTrack: 0),
  ),
  (
    'nothing',
    0,
    () => soundThroughRig(
      armedTrack: 0,
      change: (track) => soundTrackWith(track, muted: true),
    ),
  ),
  ('no_room', 0, () => soundThroughRig(armedTrack: 0, held: true)),
  ('long_name', 0, () => soundThroughRig(armedTrack: 0)),
  ('deck', 0, throughDeck),
  (
    'two_inputs',
    1,
    () => soundThroughRig(on: soundCrowdedRig(), track: 1, armedTrack: 1),
  ),
  (
    'case',
    3,
    () => soundThroughRig(on: soundCrowdedRig(), track: 3, armedTrack: 3),
  ),
  ('empty', 4, soundPedalRig),
];

/// Every state of Monitor through track on track 1: the rig, and its live
/// inputs when they are not the plain ones.
final List<(String, LooperState Function(), Map<int, InputMonitor>?)>
throughStates = [
  ('off', soundPedalRig, null),
  ('armed', () => soundThroughRig(armedTrack: 0), null),
  ('armed_unselected', soundThroughRig, null),
  (
    'recording',
    () => soundThroughRig(mode: MonitorThrough.recording, armedTrack: 0),
    null,
  ),
  (
    'recording_now',
    () => soundThroughRig(
      mode: MonitorThrough.recording,
      change: (track) => soundTrackWith(track, state: TrackState.overdubbing),
    ),
    null,
  ),
  (
    'stopped',
    () => soundThroughRig(
      armedTrack: 0,
      change: (track) => soundTrackWith(
        track,
        state: TrackState.stopped,
        muted: true,
        byStop: true,
      ),
    ),
    null,
  ),
  ('other_track', () => soundThroughRig(armedTrack: 1, also: 1), null),
  (
    'other_records',
    () => soundThroughRig(
      armedTrack: 0,
      other: (track) => soundTrackWith(track, state: TrackState.overdubbing),
    ),
    null,
  ),
  ('held', () => soundThroughRig(armedTrack: 0, held: true), null),
  (
    'no_effects',
    () => soundThroughRig(
      armedTrack: 0,
      change: (track) => soundTrackWith(track, effects: const []),
    ),
    null,
  ),
  (
    'effects_off',
    () => soundThroughRig(
      armedTrack: 0,
      change: (track) => soundTrackWith(track, chainOn: false),
    ),
    null,
  ),
  (
    'muted',
    () => soundThroughRig(
      armedTrack: 0,
      change: (track) => soundTrackWith(track, muted: true),
    ),
    null,
  ),
  (
    'soloed',
    () => soundThroughRig(
      armedTrack: 0,
      other: (track) => soundTrackWith(track, solo: true),
    ),
    null,
  ),
  (
    'faded',
    () => soundThroughRig(
      armedTrack: 0,
      change: (track) =>
          soundTrackWith(track, fade: const FadeImage(amount: 0, target: 0)),
    ),
    null,
  ),
  (
    'no_output',
    () => soundThroughRig(
      armedTrack: 0,
      change: (track) => soundTrackWith(track, outputMask: 0),
    ),
    null,
  ),
  (
    'never',
    () => soundThroughRig(armedTrack: 0),
    const {0: InputMonitor(input: 0)},
  ),
  (
    'never_many',
    () => soundThroughRig(
      armedTrack: 0,
      change: (track) =>
          soundTrackWith(track, inputs: const [0, 1, 2, 3, 4, 5]),
    ),
    {for (var i = 0; i < 6; i++) i: InputMonitor(input: i)},
  ),
  (
    'needs_always',
    () => soundThroughRig(armedTrack: 0),
    const {0: InputMonitor(input: 0, mode: MonitorMode.auto)},
  ),
  (
    'input_muted',
    () => soundThroughRig(armedTrack: 0),
    const {0: InputMonitor(input: 0, mode: MonitorMode.on, muted: true)},
  ),
  (
    'some_never_and_delay',
    () => soundThroughRig(
      armedTrack: 0,
      delayFrames: 1216,
      change: (track) => soundTrackWith(track, inputs: const [0, 1]),
    ),
    const {
      0: InputMonitor(input: 0, mode: MonitorMode.on),
      1: InputMonitor(input: 1),
    },
  ),
];
