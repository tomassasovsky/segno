import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/stage_edit_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/view/edit_panel/edit_mix_tabs.dart';
import 'package:segno/looper/view/sound/sound_page.dart';

import '../../../helpers/sound_harness.dart';
import '../../../helpers/text_fit.dart';

void main() {
  late SoundHarness sound;

  setUpAll(loadBundledFonts);

  // Made inside the test, whose clock its cubits' futures run on.
  void testSound(String name, Future<void> Function(WidgetTester) body) =>
      testWidgets(name, (tester) {
        sound = SoundHarness();
        return body(tester);
      });

  Finder key(String name) => find.byKey(Key(name));
  Finder choice(String section, Object id) => find.descendant(
    of: key(section),
    matching: find.byKey(ValueKey(('edit_choice', id))),
  );
  Finder inCard(String card, String words) =>
      find.descendant(of: key(card), matching: find.text(words));
  const mixTab = ValueKey(('edit_panel_tab', StageEditTab.mix));

  testSound('shows every input, all eight tracks, the outputs, the backing '
      'and the click at once', (tester) async {
    await sound.pump(tester, rig: soundBoardRig());
    for (final name in [
      for (final input in [0, 1, 2]) 'sound_input_$input',
      'sound_input_setup',
      for (var track = 0; track < 8; track++) 'sound_track_$track',
      'sound_all_tracks',
      'sound_output_0',
      'sound_output_1',
      'sound_backing',
      'sound_click',
    ]) {
      expect(key(name).hitTestable(), findsOneWidget, reason: name);
    }
    expect(inCard('sound_track_1', 'from Synth'), findsOneWidget);
    expect(inCard('sound_track_7', 'TRACK 8'), findsOneWidget);
  });

  testSound('a badge says whether the chain is on; no effects, no badge', (
    tester,
  ) async {
    await sound.pump(tester, rig: soundBoardRig());
    expect(inCard('sound_track_1', 'FX'), findsOneWidget);
    expect(inCard('sound_track_3', 'FX off'), findsOneWidget);
    expect(inCard('sound_track_2', 'FX'), findsNothing);
    expect(inCard('sound_track_2', 'FX off'), findsNothing);
  });

  testSound('starts on the selected track, and the panel moves to what is '
      'tapped and stays open', (tester) async {
    await sound.pump(tester, rig: soundBoardRig());
    expect(find.byKey(const ValueKey('fx_block_d1')), findsOneWidget);
    expect(key('edit_panel_close'), findsNothing);

    await tester.tap(key('sound_track_0'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('fx_block_g1')), findsOneWidget);
    await tester.pump(const Duration(minutes: 1));
    expect(find.byKey(const ValueKey('fx_block_g1')), findsOneWidget);
  });

  testSound('an input records into the tracks tapped, is heard when '
      'chosen and plays through the outputs tapped', (tester) async {
    await sound.pump(
      tester,
      rig: soundBoardRig(),
      page: const SoundPage(
        initial: FxDestination.liveInput(0),
        tab: StageEditTab.mix,
      ),
    );
    await tester.tap(choice('edit_records_into', 1));
    await tester.tap(choice('edit_records_into', 0));
    verify(
      () => sound.bloc.add(
        const LooperRecordingInputChanged(1, 0, selected: true),
      ),
    ).called(1);
    verify(
      () => sound.bloc.add(
        const LooperRecordingInputChanged(0, 0, selected: false),
      ),
    ).called(1);
    expect(choice('edit_hear_live', MonitorMode.auto), findsOneWidget);
    expect(choice('edit_plays_through', 1), findsOneWidget);
  });

  testSound('only the track that records is locked', (tester) async {
    await sound.pump(
      tester,
      rig: soundBoardRig(seventh: TrackState.recording),
      page: const SoundPage(
        initial: FxDestination.liveInput(1),
        tab: StageEditTab.mix,
      ),
    );
    await tester.tap(choice('edit_records_into', 6), warnIfMissed: false);
    await tester.tap(choice('edit_records_into', 7));
    verifyNever(
      () => sound.bloc.add(
        const LooperRecordingInputChanged(6, 1, selected: true),
      ),
    );
    verify(
      () => sound.bloc.add(
        const LooperRecordingInputChanged(7, 1, selected: true),
      ),
    ).called(1);
  });

  testSound('a track chooses its inputs and outputs, and Mute switches on '
      'a tap', (tester) async {
    await sound.pump(tester, rig: soundBoardRig());
    await tester.tap(find.byKey(mixTab));
    await tester.pumpAndSettle();
    await tester.tap(choice('edit_records_from', 0));
    verify(
      () => sound.bloc.add(
        const LooperRecordingInputChanged(1, 0, selected: true),
      ),
    ).called(1);
    await tester.tap(choice('edit_plays_through', 1));
    verify(() => sound.bloc.add(const LooperTrackOutputChanged(1, 0x3)))
        .called(1);
    await tester.tap(find.byKey(const ValueKey(('edit_tile', 3))));
    verify(() => sound.bloc.add(const LooperMuteToggled(1))).called(1);
  });

  testSound('an output takes any player in or out, and switches to mono', (
    tester,
  ) async {
    when(() => sound.tempo.setClickOutput(any())).thenAnswer((_) async {});
    await sound.pump(
      tester,
      rig: soundBoardRig(),
      page: const SoundPage(initial: FxDestination.output(0)),
    );
    await tester.tap(find.byKey(mixTab));
    await tester.pumpAndSettle();
    await tester.tap(choice('edit_plays_here', const ('track', 0)));
    verify(() => sound.bloc.add(const LooperTrackOutputChanged(0, 0)))
        .called(1);
    await tester.tap(choice('edit_plays_here', SoundPlayer.backing));
    verify(() => sound.backing.setOutput(0)).called(1);
    await tester.tap(choice('edit_plays_here', SoundPlayer.click));
    verify(() => sound.tempo.setClickOutput(0xF)).called(1);
    await tester.tap(find.byKey(const ValueKey(('edit_tile', 2))));
    verify(() => sound.bloc.add(const LooperOutputMuteChanged(0, muted: true)))
        .called(1);
    await tester.tap(find.byKey(const ValueKey(('edit_tile', 3))));
    verify(() => sound.bloc.add(const LooperOutputMonoChanged(0, mono: true)))
        .called(1);
  });

  testSound('the encoder turns the panel, not the page', (tester) async {
    await sound.pump(
      tester,
      rig: soundBoardRig(),
      page: const SoundPage(tab: StageEditTab.mix),
    );
    Actions.invoke(
      FocusManager.instance.primaryFocus!.context!,
      const StageEncoderTurnIntent(2),
    );
    verify(() => sound.bloc.add(const LooperVolumeStepped(1, 2))).called(1);
  });

  testSound('Escape closes the add sheet before the page', (tester) async {
    await sound.pump(tester, rig: soundBoardRig());
    await tester.tap(key('fx_chain_add'));
    await tester.pumpAndSettle();
    expect(key('fx_add_cancel'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(key('fx_add_cancel'), findsNothing);
    expect(find.byType(SoundPage), findsOneWidget);
  });

  testSound('falls back to a track when the output shown goes away', (
    tester,
  ) async {
    await sound.pump(
      tester,
      rig: soundBoardRig(),
      page: const SoundPage(
        initial: FxDestination.output(1),
        tab: StageEditTab.mix,
      ),
    );
    expect(key('edit_panel_output'), findsOneWidget);
    final next = soundBoardRig(outputChannels: 2);
    when(() => sound.bloc.state).thenReturn(next);
    sound.changes.add(next);
    await tester.pumpAndSettle();
    expect(key('edit_panel_output'), findsNothing);
    expect(key('edit_panel_mix'), findsOneWidget);
  });

  for (final locale in const [Locale('en'), Locale('es')]) {
    for (final large in [false, true]) {
      testSound('no words are cut (${locale.languageCode}'
          '${large ? ', Large' : ''})', (tester) async {
        await sound.pump(
          tester,
          rig: soundBoardRig(),
          locale: locale,
          largeText: large,
        );
        expect(clippedTexts(tester), isEmpty);
        await tester.tap(find.byKey(mixTab));
        await tester.pumpAndSettle();
        expect(clippedTexts(tester), isEmpty);
        for (final card in [
          'sound_input_0',
          'sound_output_0',
          'sound_backing',
          'sound_click',
        ]) {
          await tester.tap(key(card));
          await tester.pumpAndSettle();
          expect(clippedTexts(tester), isEmpty, reason: card);
        }
      });
    }
  }
}
