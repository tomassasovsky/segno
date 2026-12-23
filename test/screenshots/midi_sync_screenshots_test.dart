@Tags(['screenshots'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/control/view/midi_sync/midi_sync_page.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:settings_repository/settings_repository.dart';

import '../control/midi_sync_harness.dart';
import '../helpers/helpers.dart';

const _sending = MidiSyncSettings(
  outputs: {
    dinId: MidiSyncOutput(
      name: 'MIDI Out',
      clock: true,
      playStop: true,
      offsetMs: -7,
    ),
    'drums': MidiSyncOutput(name: 'Drum machine', clock: true),
    'away': MidiSyncOutput(name: 'Groovebox', clock: true, playStop: true),
  },
);

/// Images of Setup > MIDI > Clock & sync for review. CI renders them into the
/// `screenshots` artifact; nothing compares pixels.
void main() {
  setUpAll(() async {
    if (rendersScreenshots) await loadScreenshotFonts();
  });

  Future<void> shot(WidgetTester tester, String name) => expectLater(
    find.byType(MidiSyncPage),
    matchesGoldenFile('goldens/midi_sync_$name.png'),
  );

  testWidgets('nothing sent yet', (tester) async {
    await MidiSyncHarness().pump(tester);
    await shot(tester, 'off');
  }, skip: !rendersScreenshots);

  testWidgets('sending, with an offset and an output away', (tester) async {
    await MidiSyncHarness().pump(tester, saved: _sending);
    await shot(tester, 'sending');
  }, skip: !rendersScreenshots);

  testWidgets('MIDI Thru on', (tester) async {
    await MidiSyncHarness().pump(tester, saved: _sending.copyWith(thru: true));
    await shot(tester, 'thru');
  }, skip: !rendersScreenshots);

  testWidgets('outputs that would not open', (tester) async {
    await MidiSyncHarness().pump(tester, saved: _sending, openResult: -1);
    await shot(tester, 'blocked');
  }, skip: !rendersScreenshots);

  testWidgets('no MIDI output, no tempo, a silent mode', (tester) async {
    await MidiSyncHarness().pump(
      tester,
      outputs: const [],
      transport: const TransportState(looperMode: LooperMode.song),
    );
    await shot(tester, 'no_outputs');
  }, skip: !rendersScreenshots);

  // Another device sets the tempo: each thing its clock can do.
  for (final (name, state, outOfRange, held, away, stop, recording, locale)
      in const [
        ('waiting', le.ClockState.waiting, false, false, false, false, 0, 'en'),
        ('away', le.ClockState.waiting, false, false, true, false, 0, 'en'),
        ('range', le.ClockState.waiting, true, false, false, false, 0, 'en'),
        ('synced', le.ClockState.synced, false, false, false, false, 0, 'en'),
        ('recording', le.ClockState.synced, false, false, false, true, 1, 'en'),
        ('held', le.ClockState.synced, false, true, false, false, 1, 'en'),
        ('lost_play', le.ClockState.lost, false, false, false, false, 0, 'en'),
        ('lost_stop', le.ClockState.lost, false, false, true, true, 0, 'en'),
        ('synced', le.ClockState.synced, false, false, false, false, 0, 'es'),
        ('held', le.ClockState.synced, false, true, false, false, 1, 'es'),
        ('lost_stop', le.ClockState.lost, false, false, true, true, 0, 'es'),
      ]) {
    testWidgets('a drum machine sets the tempo: $name $locale', (tester) async {
      final harness = MidiSyncHarness();
      await harness.pump(
        tester,
        saved: _sending.copyWith(stopLoopsOnLoss: stop).withSource((
          id: 'drums',
          name: 'Drum machine',
        )),
        inputs: away ? const [dinInput] : const [drumsInput, dinInput],
        outputs: away ? const [dinPort] : const [dinPort, drumsPort],
        transport: TransportState(
          tempoBpm: held ? 120 : 124,
          tempoSource: TempoSource.external,
          clock: ClockStatus(state: ClockState.values.byName(state.name)),
        ),
        tracks: [if (recording == 1) const Track(state: TrackState.recording)],
        locale: Locale(locale),
      );
      await harness.clock(
        tester,
        state,
        bpm: 131.5,
        outOfRange: outOfRange,
        tempoHeld: held,
      );
      await shot(tester, 'follow_$name${locale == 'es' ? '_es' : ''}');
    }, skip: !rendersScreenshots);
  }

  testWidgets('a source that is away and no other device', (tester) async {
    await MidiSyncHarness().pump(
      tester,
      saved: followsDrums,
      inputs: const [],
      outputs: const [],
    );
    await shot(tester, 'follow_alone');
  }, skip: !rendersScreenshots);

  testWidgets('in Spanish', (tester) async {
    await MidiSyncHarness().pump(
      tester,
      saved: _sending.copyWith(thru: true),
      locale: const Locale('es'),
    );
    await shot(tester, 'es');
  }, skip: !rendersScreenshots);
}
