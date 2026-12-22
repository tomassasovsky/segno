import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_art/instrument_art.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart' show MonitorMode;
import 'package:material_ui/material_ui.dart';
import 'package:segno/instruments/view/instrument_labels.dart';
import 'package:segno/l10n/gen/app_localizations_en.dart';
import 'package:segno/looper/view/audio_routing/audio_routing_page.dart';
import 'package:segno_engine/segno_engine.dart' as le;

import '../helpers/instruments_harness.dart';
import '../helpers/instruments_rig.dart';

void main() {
  late InstrumentsRig rig;

  setUp(() async {
    rig = InstrumentsRig();
    await rig.start();
  });

  tearDown(() => rig.dispose());

  /// A widget test that unmounts the page before the rig goes.
  void testPage(String description, Future<void> Function(WidgetTester) body) =>
      testWidgets(description, (tester) async {
        try {
          await body(tester);
        } finally {
          await unmount(tester);
        }
      });

  String text(WidgetTester tester, String key) => (tester.widget(
    find.descendant(of: find.byKey(Key(key)), matching: find.byType(RichText)),
  ) as RichText).text.toPlainText();

  test('every sound has a name and a picture', () {
    final l10n = AppLocalizationsEn();
    for (final sound in rig.instruments.sounds) {
      expect(soundName(l10n, sound.id), isNot('Sound'), reason: sound.id);
      expect(
        File('packages/$instrumentArtPackage/${instrumentArtAsset(sound.id)}')
            .existsSync(),
        isTrue,
        reason: sound.id,
      );
      for (final p in rig.instruments.parametersOf(sound.id)) {
        expect(
          parameterName(l10n, sound.family, p.key),
          isNot('Parameter'),
          reason: '${sound.id} ${p.key}',
        );
      }
    }
  });

  testPage('with no instrument, says what Add instrument is for', (
    tester,
  ) async {
    await pumpInstruments(tester, rig);
    expect(find.byKey(const Key('instruments_empty')), findsOneWidget);
    expect(find.text('Instruments'), findsOneWidget);
    expect(find.byKey(const Key('instruments_add')), findsOneWidget);
  });

  testPage('shows the selected instrument, its parameters and feedback', (
    tester,
  ) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    await pumpInstruments(tester, rig);
    expect(text(tester, 'instruments_card_name'), 'Electric keys');
    expect(find.text('Brightness'), findsOneWidget);
    expect(find.text('52%'), findsOneWidget);
    expect(find.text('1.52 s'), findsOneWidget);
    expect(text(tester, 'instruments_activity'), 'Ready');
    expect(find.text('Channel 1'), findsOneWidget);
    expect(find.text('13 mappings'), findsOneWidget);
    expect(find.text('75%'), findsOneWidget);
    expect(find.byKey(const Key('instruments_retry')), findsNothing);

    // The kit plays from pads.
    await act(tester, () => tester.tap(find.text('Acoustic kit')));
    expect(find.byKey(const Key('instruments_pad_36')), findsOneWidget);
  });

  testPage('Effects names the live chain, or None', (tester) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    final monitors = rigMonitors(rig)..projectFromRepository();
    await pumpInstruments(tester, rig, monitors: monitors);
    final none = find.descendant(
      of: find.byKey(const Key('instruments_effects')),
      matching: find.text('None'),
    );
    expect(none, findsOneWidget);

    for (final instrument in rig.instruments.state.workingCopy.instruments) {
      monitors.addEffect(instrument.source);
    }
    await tester.pumpAndSettle();
    expect(none, findsNothing);
    expect(
      find.descendant(
        of: find.byKey(const Key('instruments_effects')),
        matching: find.text('Drive'),
      ),
      findsOneWidget,
    );
  });

  testPage('the appliance shows no computer keys row', (tester) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    await pumpInstruments(tester, rig, appliance: true);
    expect(find.byKey(const Key('instruments_played_by_midi')), findsOneWidget);
    expect(find.byKey(const Key('instruments_played_by_keys')), findsNothing);
    expect(find.text('Computer keys'), findsNothing);
  });

  testPage('the touch keyboard plays and pages the view', (tester) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    await pumpInstruments(tester, rig);
    expect(find.byKey(const Key('instruments_key_60')), findsOneWidget);
    expect(find.byKey(const Key('instruments_key_84')), findsOneWidget);
    late TestGesture gesture;
    await act(tester, () async {
      gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const Key('instruments_key_64'))),
      );
    });
    expect(rig.engine.snapshot().instruments.voices.first, 1);
    await act(tester, () => gesture.up());
    expect(rig.engine.snapshot().instruments.voices.first, 0);
    await act(
      tester,
      () => tester.tap(find.byKey(const Key('instruments_octave_up'))),
    );
    expect(find.byKey(const Key('instruments_key_60')), findsNothing);
    expect(find.byKey(const Key('instruments_key_96')), findsOneWidget);
  });

  testPage('says why an instrument may be silent, in order', (tester) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    final keys = rig.settings.confirmed.instruments.first;
    final monitors = rigMonitors(rig);
    await tester.runAsync(() => monitors.setMode(keys.source, MonitorMode.off));
    await pumpInstruments(tester, rig, monitors: monitors);
    // Idle with a reason: the reason instead of Ready.
    expect(text(tester, 'instruments_activity'), 'Live monitoring off');

    await act(tester, () => monitors.setMode(keys.source, MonitorMode.auto));
    expect(text(tester, 'instruments_activity'), 'Live monitoring waiting');

    // An unplugged device and a refused note, together.
    rig.unplugAll();
    rig.engine.noteResult = le.EngineResult.notRunning;
    await act(tester, () async {
      await tester.tap(find.byKey(const Key('instruments_key_60')));
      await rig.tick();
    });
    expect(
      text(tester, 'instruments_activity'),
      'Audio could not start · try playing again · Live monitoring waiting '
      '· USB controller disconnected',
    );
    rig.engine.noteResult = null;
    await act(
      tester,
      () => tester.tap(find.byKey(const Key('instruments_retry'))),
    );
    expect(find.byKey(const Key('instruments_retry')), findsNothing);
  });

  testPage('Add instrument picks, listens and adds', (tester) async {
    await pumpInstruments(tester, rig);
    await act(
      tester,
      () => tester.tap(find.byKey(const Key('instruments_add'))),
    );
    expect(find.byKey(const Key('instruments_sound_dialog')), findsOneWidget);
    expect(find.text('For a new instrument'), findsOneWidget);
    expect(find.byKey(const Key('instruments_listening')), findsOneWidget);
    await act(
      tester,
      () => tester.tap(find.byKey(const Key('instruments_family_bass'))),
    );
    await act(
      tester,
      () => tester.tap(find.byKey(const Key('instruments_sound_sub'))),
    );
    expect(find.text('Add Sub bass'), findsOneWidget);
    // The keys play what is listened to.
    late TestGesture gesture;
    await act(tester, () async {
      gesture = await tester.startGesture(
        tester.getCenter(find.byKey(const Key('instruments_key_60')).last),
      );
    });
    expect(rig.engine.snapshot().instruments.voices.first, 1);
    await act(tester, () => gesture.up());
    await act(
      tester,
      () => tester.tap(find.byKey(const Key('instruments_dialog_confirm'))),
    );
    expect(find.byKey(const Key('instruments_sound_dialog')), findsNothing);
    expect(rig.stored.instruments.single.soundId, 'sub');
    expect(text(tester, 'instruments_card_name'), 'Sub bass');
  });

  testPage('Cancel leaves no instrument behind', (tester) async {
    await pumpInstruments(tester, rig);
    await act(
      tester,
      () => tester.tap(find.byKey(const Key('instruments_add'))),
    );
    await act(
      tester,
      () => tester.tap(find.byKey(const Key('instruments_dialog_cancel'))),
    );
    expect(rig.stored.instruments, isEmpty);
    expect(find.byKey(const Key('instruments_empty')), findsOneWidget);
  });

  testPage('an unavailable sound asks for another and has no Retry', (
    tester,
  ) async {
    rig.instruments.apply(
      const InstrumentsWorkingCopy(
        instruments: [
          Instrument(
            id: 'old',
            slot: 0,
            name: 'Old bells',
            sound: PatchSound(id: 'theremin', params: [0, 0, 0]),
          ),
        ],
      ),
    );
    await pumpInstruments(tester, rig);
    expect(find.text('Choose another sound'), findsOneWidget);
    expect(
      text(tester, 'instruments_activity'),
      startsWith('Sound not available in this version · choose another sound'),
    );
    expect(find.byKey(const Key('instruments_retry')), findsNothing);
    await act(
      tester,
      () => tester.tap(find.byKey(const Key('instruments_sound'))),
    );
    expect(find.text('Sound not available in this version'), findsOneWidget);
    expect(find.text('Install sound pack'), findsNothing);
    expect(find.text('Use sound'), findsOneWidget);
  });

  testPage('remove asks first, then removes', (tester) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    await pumpInstruments(tester, rig);
    await act(
      tester,
      () => tester.tap(find.byKey(const Key('instruments_remove'))),
    );
    expect(find.text('Remove Electric keys?'), findsOneWidget);
    await act(tester, () => tester.tap(find.text('Remove instrument').last));
    expect(rig.stored.instruments.single.name, 'Acoustic kit');
    expect(text(tester, 'instruments_card_name'), 'Acoustic kit');
  });

  testPage('Back during an encoder edit restores the saved value', (
    tester,
  ) async {
    await tester.runAsync(() => seedPenInstruments(rig));
    await pumpInstruments(tester, rig);
    final saved = rig.stored.instruments.first.params;
    final inside = find
        .descendant(
          of: find.byKey(const Key('instruments_param_0')),
          matching: find.byType(Opacity),
        )
        .first;
    Focus.of(tester.element(inside)).requestFocus();
    await tester.pump();
    await act(tester, () async {
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    });
    expect(rig.instruments.state.drafts, isNotEmpty);
    await act(tester, () => tester.sendKeyEvent(LogicalKeyboardKey.escape));
    expect(rig.instruments.state.drafts, isEmpty);
    expect(rig.stored.instruments.first.params, saved);
    expect(find.text('52%'), findsOneWidget);
  });

  for (final (name, down) in const [
    // A desktop window minimised or hidden: the appliance and macOS.
    ('hidden', [AppLifecycleState.inactive, AppLifecycleState.hidden]),
    // The phones' background.
    (
      'paused',
      [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ],
    ),
  ]) {
    testPage('the app $name stops the touch notes', (tester) async {
      await tester.runAsync(() => seedPenInstruments(rig));
      await pumpInstruments(tester, rig);
      late TestGesture gesture;
      await act(tester, () async {
        gesture = await tester.startGesture(
          tester.getCenter(find.byKey(const Key('instruments_key_64'))),
        );
      });
      expect(rig.engine.snapshot().instruments.voices.first, 1);
      await act(tester, () async {
        down.forEach(tester.binding.handleAppLifecycleStateChanged);
      });
      expect(rig.engine.snapshot().instruments.voices.first, 0);
      // A hidden app draws no frames; back in front, nothing is held.
      [
        ...down.reversed.skip(1),
        AppLifecycleState.resumed,
      ].forEach(tester.binding.handleAppLifecycleStateChanged);
      await tester.pumpAndSettle();
      expect(text(tester, 'instruments_activity'), 'Ready');
      await act(tester, () => gesture.up());
    });
  }

  testPage('Back returns from Instruments to the routing tasks', (
    tester,
  ) async {
    await pumpInstruments(tester, rig);
    expect(find.byType(AudioRoutingPage), findsOneWidget);
    expect(find.byKey(const Key('instruments_add')), findsOneWidget);
  });
}
