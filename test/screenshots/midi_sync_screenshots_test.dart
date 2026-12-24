@Tags(['screenshots'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/control/view/midi_sync/midi_sync_page.dart';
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

  testWidgets('in Spanish', (tester) async {
    await MidiSyncHarness().pump(
      tester,
      saved: _sending.copyWith(thru: true),
      locale: const Locale('es'),
    );
    await shot(tester, 'es');
  }, skip: !rendersScreenshots);
}
