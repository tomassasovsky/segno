import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:midi_device_repository/midi_device_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/audio_setup/cubit/midi_setup_cubit.dart';
import 'package:segno/audio_setup/view/device_page.dart';
import 'package:segno/control/view/midi_controls/midi_controls_page.dart';
import 'package:segno/looper/application/track_transport_settings.dart';
import 'package:segno/looper/cubit/playback_options_cubit.dart';
import 'package:segno/looper/cubit/track_transport_cubit.dart';
import 'package:segno/looper/model/playback_options.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_page.dart';
import 'package:segno/settings/appearance/view/appearance_page.dart';
import 'package:segno/settings/view/displays_settings_page.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/settings/view/storage_settings_page.dart';
import 'package:segno/settings/view/updates_settings_page.dart';
import 'package:segno/update/cubit/update_cubit.dart';

import '../../helpers/mock_midi_sync.dart';
import '../../helpers/text_fit.dart';
import 'destination_harness.dart';

/// Every option's tick and words, for the pages below. The tick is in the
/// tree whether or not its option is chosen, so one look covers every
/// choice.
List<String> tickProblems(WidgetTester tester) {
  final problems = <String>[];
  final options = find.byWidgetPredicate(
    (widget) => widget is SetupOption || widget is AppearanceOption,
    skipOffstage: false,
  );
  expect(options, findsWidgets);
  for (final option in options.evaluate()) {
    final widget = option.widget;
    // A card that only opens something has no tick.
    if (widget is SetupOption && widget.selected == null) continue;
    final within = find.byElementPredicate((e) => e == option);
    final tick = tester.getRect(
      find.descendant(
        of: within,
        matching: find.byWidgetPredicate(
          (widget) => widget is SetupTickBadge || widget is AppearanceCheck,
        ),
      ),
    );
    final texts = find.descendant(of: within, matching: find.byType(RichText));
    for (final element in texts.evaluate()) {
      final paragraph = element.renderObject! as RenderParagraph;
      final words = paragraph.text.toPlainText();
      final rect = MatrixUtils.transformRect(
        paragraph.getTransformTo(null),
        Offset.zero & paragraph.size,
      );
      if (rect.overlaps(tick)) problems.add('"$words" $rect under $tick');
    }
  }
  return problems;
}

class _MockPlayback extends MockCubit<PlaybackOptions>
    implements PlaybackOptionsCubit;

class _MockTransport extends MockCubit<TrackTransport>
    implements TrackTransportCubit;

class _MockMidi extends MockCubit<MidiSetupState> implements MidiSetupCubit;

class _MockLooperRepository extends Mock implements LooperRepository;

/// [page] with what the Loop and MIDI pages read beyond the harness: the
/// playback options, two controllers with long names, and a rig that never
/// changes.
Widget _withRig(Widget page) {
  final playback = _MockPlayback();
  whenListen(
    playback,
    const Stream<PlaybackOptions>.empty(),
    initialState: const PlaybackOptions(),
  );
  final transport = _MockTransport();
  whenListen(
    transport,
    const Stream<TrackTransport>.empty(),
    initialState: const TrackTransport(),
  );
  final midi = _MockMidi();
  whenListen(
    midi,
    const Stream<MidiSetupState>.empty(),
    initialState: const MidiSetupState(
      connection: MidiConnection(
        devices: [
          MidiDevice(id: 'keys', name: 'Launchkey Mini MK3 MIDI 1'),
          MidiDevice(id: 'pads', name: 'nanoKONTROL2'),
        ],
        selectedId: 'keys',
        selectedName: 'Launchkey Mini MK3 MIDI 1',
      ),
    ),
  );
  final repository = _MockLooperRepository();
  when(() => repository.sessionRevision).thenReturn(0);
  when(() => repository.lengthSettingsFailures)
      .thenAnswer((_) => const Stream.empty());
  when(() => repository.rigReplaced).thenAnswer((_) => const Stream.empty());
  return RepositoryProvider<LooperRepository>.value(
    value: repository,
    child: MultiBlocProvider(
      providers: [
        BlocProvider<PlaybackOptionsCubit>.value(value: playback),
        BlocProvider<TrackTransportCubit>.value(value: transport),
        BlocProvider<MidiSetupCubit>.value(value: midi),
        BlocProvider.value(value: mockMidiSync()),
      ],
      child: page,
    ),
  );
}

void main() {
  setUpAll(loadBundledFonts);

  final rig = LooperState(
    tracks: [for (var i = 0; i < 8; i++) Track(channel: i)],
    // Connected, with a loopback, so the delay block draws both its buttons.
    status: const EngineStatus(
      isConnected: true,
      devicePresent: true,
      deviceName: 'Scarlett 4i4',
      sampleRate: 48000,
      bufferFrames: 128,
      inputChannels: 6,
      outputChannels: 4,
      excludedInputMask: 1 << 4,
      latencyState: LatencyState.done,
      measuredLatencyMs: 6.1,
    ),
  );
  const pages = <String, Widget>{
    'Displays': DisplaysSettingsPage(),
    'Audio interface': DevicePage(),
    'Loop': LoopSettingsPage(),
    'Loop, one track': LoopSettingsPage(),
    'MIDI': MidiControlsPage(),
    'Storage': StorageSettingsPage(),
    'Updates': UpdatesSettingsPage(),
    'Appearance': AppearancePage(),
  };

  for (final MapEntry(key: name, value: page) in pages.entries) {
    for (final (language, large) in const [
      ('en', false),
      ('es', false),
      ('en', true),
      ('es', true),
    ]) {
      testWidgets("$name in $language${large ? ', Text size Large' : ''}: no "
          'tick covers its words', (tester) async {
        tester.platformDispatcher.localesTestValue = [Locale(language)];
        addTearDown(tester.platformDispatcher.clearLocalesTestValue);
        await DestinationHarness().pump(
          tester,
          home: _withRig(page),
          looperState: rig,
          updateState: const UpdateState(supported: true),
          largeText: large,
        );
        // Not settled: the MIDI page's loading bar never stops here.
        await tester.pump(const Duration(milliseconds: 400));
        if (name == 'Loop, one track') {
          final track = find.byKey(const Key('loop_scope_track_1'));
          await tester.ensureVisible(track);
          await tester.tap(track);
          await tester.pumpAndSettle();
        }
        expect(tickProblems(tester), isEmpty);
      });
    }
  }
}
