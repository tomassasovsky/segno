import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:brightness_client/brightness_client.dart';
import 'package:brightness_repository/brightness_repository.dart';
import 'package:companion_repository/companion_repository.dart';
import 'package:console_facts_client/console_facts_client.dart';
import 'package:console_facts_repository/console_facts_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:screen_link_client/screen_link_client.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/appliance/appliance_host.dart';
import 'package:segno/appliance/cubit/display_brightness_cubit.dart';
import 'package:segno/appliance/cubit/idle_dim_cubit.dart';
import 'package:segno/appliance/cubit/visible_area_cubit.dart';
import 'package:segno/audio_setup/audio_setup.dart';
import 'package:segno/console_leds/cubit/console_leds_cubit.dart';
import 'package:segno/control/control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fx_presets_cubit.dart';
import 'package:segno/looper/cubit/high_contrast_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/record_options_cubit.dart';
import 'package:segno/looper/cubit/record_timing_cubit.dart';
import 'package:segno/looper/cubit/refresh_rate_cubit.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/looper/cubit/tracks_cubit.dart';
import 'package:segno/looper/model/record_options.dart';
import 'package:segno/looper/model/record_options_view_state.dart';
import 'package:segno/looper/model/record_timing.dart';
import 'package:segno/looper/model/tempo_state.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/session/session.dart';
import 'package:segno/settings/appearance/cubit/appearance_cubit.dart';
import 'package:segno/system/cubit/console_facts_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/update/cubit/update_cubit.dart';
import 'package:segno/update/usb/cubit/usb_update_cubit.dart';
import 'package:segno/visualizer/cubit/readout_views_cubit.dart';
import 'package:segno/visualizer/visualizer.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:storage_repository/storage_repository.dart';
import 'package:touch_calibration_client/touch_calibration_client.dart';
import 'package:touch_calibration_repository/touch_calibration_repository.dart';
import 'package:wifi_client/wifi_client.dart';
import 'package:wifi_repository/wifi_repository.dart';

import '../../helpers/helpers.dart';
import '../../helpers/text_fit.dart';
import 'destination_extra_providers.dart';

/// A mock for the destination harness.
class MockAudioSetupCubit extends MockCubit<AudioSetupState>
    implements AudioSetupCubit;

/// A mock for the destination harness.
class MockInputsCubit extends MockCubit<InputsState> implements InputsCubit;

/// A mock for the destination harness.
class MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

/// A mock for the destination harness.
class MockRecordOptionsCubit extends MockCubit<RecordOptionsViewState>
    implements RecordOptionsCubit;

/// A mock for the destination harness.
class MockRecordTimingCubit extends MockCubit<RecordTimingState>
    implements RecordTimingCubit;

/// A mock for the destination harness.
class MockSessionCubit extends MockCubit<SessionState> implements SessionCubit;

/// A mock for the destination harness.
class MockTempoCubit extends MockCubit<TempoState> implements TempoCubit;

/// A mock for the destination harness.
class MockUpdateCubit extends MockCubit<UpdateState> implements UpdateCubit;

/// A mock for the destination harness.
class MockUsbUpdateCubit extends MockCubit<UsbUpdateState>
    implements UsbUpdateCubit;

/// A mock for the destination harness.
class MockStorageRepository extends Mock implements StorageRepository;

/// A mock for the destination harness.
class MockWaveformWindowCubit extends MockCubit<WaveformWindowState>
    implements WaveformWindowCubit;

/// A mock for the destination harness.
class MockHighContrastCubit extends MockCubit<bool>
    implements HighContrastCubit;

class MockAppearanceCubit extends MockCubit<AppearanceSettings>
    implements AppearanceCubit;

/// A mock for the destination harness: Appearance reads the pedal colours
/// from the pedal setup.
class MockControlCubit extends MockCubit<ControlState> implements ControlCubit;

/// A mock for the destination harness.
class MockRefreshRateCubit extends MockCubit<int> implements RefreshRateCubit;

/// Counts the radio reads, so a test can tell the page read the radio when it
/// opened and not before.
class CountingWifiClient extends UnsupportedWifiClient {
  int statusReads = 0;

  /// What [status] answers instead of the unsupported radio, when set.
  WifiStatus? reply;

  /// Holds [status] open until completed, when set.
  Completer<WifiStatus>? pending;

  @override
  Future<WifiStatus> status() {
    statusReads++;
    final pending = this.pending;
    if (pending != null) return pending.future;
    final reply = this.reply;
    return reply == null ? super.status() : Future.syncValue(reply);
  }
}

/// The console's two outputs, pinned as the appliance pins them, with a
/// presence a test can change.
class FakeDisplayOutputs implements DisplayOutputs {
  /// Each connector's presence; `null` is unknown.
  final status = <String, bool?>{'HDMI-A-1': true, 'HDMI-A-2': true};

  @override
  Future<Map<String, String>> screenConnectors() async => const {
    'main': 'HDMI-A-1',
    'readout': 'HDMI-A-2',
  };

  @override
  Future<bool?> isConnected(String connector) async => status[connector];
}

/// The providers the five destination pages read, mounted above a root
/// navigator the way the app mounts them, so a test can open a page through
/// the navigator functions and find it.
class DestinationHarness {
  /// Creates a harness with fresh settings (over [store], when a test needs
  /// writes to fail), a stubbed audio cubit and a counting Wi-Fi client.
  new({KeyValueStore? store, this.setupOpensAs = SetupOpensAs.fullScreen})
    : settings = SettingsRepository(store: store ?? FakeKeyValueStore()) {
    when(audio.beginDeviceScan).thenReturn(null);
    when(audio.endDeviceScan).thenReturn(null);
  }

  /// The settings store behind the real cubits.
  final SettingsRepository settings;

  /// How Appearance says Setup opens.
  final SetupOpensAs setupOpensAs;

  /// The audio setup the Device page reads.
  final MockAudioSetupCubit audio = MockAudioSetupCubit();

  /// The notice centre the pages say their messages to.
  final NoticesCubit notices = NoticesCubit();

  /// The radio the Network page reads.
  final CountingWifiClient wifi = CountingWifiClient();

  /// The brightness owner, real so a test can read what was saved.
  late DisplayBrightnessCubit brightness;

  /// The visible areas' owner, real so a test can read what was saved.
  late VisibleAreaCubit areas;

  /// The idle dim owner, real so a test can read what was saved.
  late IdleDimCubit idle;

  /// The console LEDs' owner (#1564), real, on the same pedal repository as
  /// the pedal cubit.
  late ConsoleLedsCubit leds;

  /// The outputs the Displays page reads presence from.
  final FakeDisplayOutputs outputs = FakeDisplayOutputs();

  /// The saved sounds My sounds shows.
  late FxPresetsCubit presets;

  /// The touch calibration the Displays page offers. Unsupported unless a
  /// test sets one before [pump].
  TouchCalibrationClient touch = const UnsupportedTouchCalibrationClient();

  /// The guard table touch calibration holds its guard in.
  final GuardRegistry guards = GuardRegistry();

  /// The USB update the Updates page shows: none runs.
  final MockUsbUpdateCubit usbUpdate = MockUsbUpdateCubit();

  /// The drives the Updates page reads: none.
  final MockStorageRepository storage = MockStorageRepository();

  /// The Track display link calibration draws its targets through.
  MainScreenLink link = NoopMainScreenLink();

  /// The waveform window preference the Displays page shows.
  late MockWaveformWindowCubit waveform;

  /// The readout views Setup › Displays › Readout views sets.
  late ReadoutViewsCubit readoutViews;

  /// The high-contrast preference the Displays page shows.
  late MockHighContrastCubit contrast;

  /// The Setup › Appearance choices Displays links to.
  late MockAppearanceCubit appearance;

  /// The pedal setup Appearance's Pedal colours read.
  late MockControlCubit control;

  /// The refresh rate the Displays page shows.
  late MockRefreshRateCubit refresh;

  /// Mounts [home] under a root navigator that carries every provider the
  /// five destination pages read, the way the app provides them above its
  /// navigator. [companion] are the phones and tablets, which a build may be
  /// without. [largeText] turns on Setup › Appearance › Text size › Large;
  /// [isConsole] mounts them as the console does.
  Future<void> pump(
    WidgetTester tester, {
    Widget home = const SizedBox.shrink(),
    AudioSetupState audioState = const AudioSetupState(),
    UpdateState updateState = const UpdateState(),
    LooperState looperState = const LooperState(),
    SessionState sessionState = const SessionState(),
    ConsoleFactsClient? factsClient,
    PedalLink? pedalLink,
    WaveformWindowState waveformState = const WaveformWindowState(),
    CompanionRepository? companion,
    bool largeText = false,
    bool isConsole = false,
    Locale? locale,
    bool effectsFailed = false,
  }) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    whenListen(
      audio,
      const Stream<AudioSetupState>.empty(),
      initialState: audioState,
    );
    final inputs = MockInputsCubit();
    whenListen(
      inputs,
      const Stream<InputsState>.empty(),
      initialState: const InputsState(),
    );
    final looper = MockLooperBloc();
    whenListen(
      looper,
      const Stream<LooperState>.empty(),
      initialState: looperState,
    );
    final session = MockSessionCubit();
    whenListen(
      session,
      const Stream<SessionState>.empty(),
      initialState: sessionState,
    );
    when(session.refreshSessions).thenAnswer((_) async {});
    final options = MockRecordOptionsCubit();
    whenListen(
      options,
      const Stream<RecordOptionsViewState>.empty(),
      initialState: const RecordOptionsViewState(options: RecordOptions()),
    );
    final timing = MockRecordTimingCubit();
    whenListen(
      timing,
      const Stream<RecordTimingState>.empty(),
      initialState: const RecordTimingState(defaultTiming: RecordTiming.bar),
    );
    presets = FxPresetsCubit(settings: settings);
    addTearDown(() => unawaited(presets.close()));
    final tempo = MockTempoCubit();
    whenListen(
      tempo,
      const Stream<TempoState>.empty(),
      initialState: const TempoState(),
    );
    final update = MockUpdateCubit();
    whenListen(
      update,
      const Stream<UpdateState>.empty(),
      initialState: updateState,
    );
    waveform = MockWaveformWindowCubit();
    whenListen(
      waveform,
      const Stream<WaveformWindowState>.empty(),
      initialState: waveformState,
    );
    contrast = MockHighContrastCubit();
    whenListen(contrast, const Stream<bool>.empty(), initialState: false);
    appearance = MockAppearanceCubit();
    whenListen(
      appearance,
      const Stream<AppearanceSettings>.empty(),
      // The pages are checked against their full-screen boards; the sheet
      // has its own tests.
      initialState: AppearanceSettings(setupOpensAs: setupOpensAs),
    );
    control = MockControlCubit();
    whenListen(
      control,
      const Stream<ControlState>.empty(),
      initialState: const ControlState(),
    );
    refresh = MockRefreshRateCubit();
    whenListen(refresh, const Stream<int>.empty(), initialState: 60);
    brightness = DisplayBrightnessCubit(
      settings: settings,
      brightness: const BrightnessRepository(),
      outputs: const DisplayOutputsRepository(),
    );
    areas = VisibleAreaCubit(settings: settings);
    await areas.load();
    idle = IdleDimCubit(settings: settings);
    final tracks = TracksCubit(settings: settings);
    final pedalRepository = PedalRepository(pedalLink ?? NoopPedalLink());
    final pedal = PedalCubit(pedal: pedalRepository);
    leds = ConsoleLedsCubit(settings: settings, pedal: pedalRepository);
    readoutViews = ReadoutViewsCubit(settings: settings);
    final facts = ConsoleFactsCubit(
      facts: ConsoleFactsRepository(
        client: factsClient ?? FakeConsoleFactsClient(latency: Duration.zero),
      ),
      settings: settings,
    );
    // unawaited: awaiting a cubit close inside a testWidgets body deadlocks on
    // the binding's stream cancellation (flutter/flutter#139870).
    addTearDown(() => unawaited(brightness.close()));
    addTearDown(() => unawaited(areas.close()));
    addTearDown(() => unawaited(idle.close()));
    addTearDown(() => unawaited(tracks.close()));
    addTearDown(() => unawaited(leds.close()));
    addTearDown(() => unawaited(readoutViews.close()));
    addTearDown(() => unawaited(pedal.close()));
    addTearDown(() => unawaited(facts.close()));

    when(() => storage.current).thenReturn(const []);
    whenListen(
      usbUpdate,
      const Stream<UsbUpdateState>.empty(),
      initialState: const UsbUpdateState(),
    );
    await tester.pumpWidget(
      MultiRepositoryProvider(
        providers: [
          RepositoryProvider.value(value: WifiRepository(client: wifi)),
          RepositoryProvider.value(
            value: DisplayOutputsRepository(client: outputs),
          ),
          RepositoryProvider.value(
            value: TouchCalibrationRepository(client: touch),
          ),
          RepositoryProvider<GuardRegistry>.value(value: guards),
          RepositoryProvider<StorageRepository>.value(value: storage),
          RepositoryProvider.value(value: ReadoutRepository(link: link)),
          RepositoryProvider.value(value: ApplianceHost(isConsole: isConsole)),
          if (companion != null) RepositoryProvider.value(value: companion),
        ],
        child: MultiBlocProvider(
          providers: [
            BlocProvider<AudioSetupCubit>.value(value: audio),
            BlocProvider<InputsCubit>.value(value: inputs),
            BlocProvider<LooperBloc>.value(value: looper),
            BlocProvider<SessionCubit>.value(value: session),
            BlocProvider<RecordOptionsCubit>.value(value: options),
            BlocProvider<TempoCubit>.value(value: tempo),
            BlocProvider<RecordTimingCubit>.value(value: timing),
            BlocProvider.value(value: presets),
            BlocProvider<UpdateCubit>.value(value: update),
            BlocProvider<UsbUpdateCubit>.value(value: usbUpdate),
            BlocProvider<WaveformWindowCubit>.value(value: waveform),
            BlocProvider<HighContrastCubit>.value(value: contrast),
            BlocProvider<AppearanceCubit>.value(value: appearance),
            BlocProvider<ControlCubit>.value(value: control),
            BlocProvider<RefreshRateCubit>.value(value: refresh),
            BlocProvider.value(value: brightness),
            BlocProvider.value(value: areas),
            BlocProvider.value(value: idle),
            BlocProvider.value(value: tracks),
            BlocProvider.value(value: pedal),
            BlocProvider.value(value: leds),
            BlocProvider.value(value: readoutViews),
            BlocProvider.value(value: facts),
            BlocProvider(
              create: (_) => testFxCatalogueCubit(failed: effectsFailed),
              lazy: false,
            ),
            ...extraProviders(),
          ],
          // The app's notice centre, so a page's messages can be read here
          // as they are on the console.
          child: BlocProvider<NoticesCubit>.value(
            value: notices,
            child: textSized(
              large: largeText,
              MaterialApp(
                navigatorKey: segnoNavigatorKey,
                debugShowCheckedModeBanner: false,
                locale: locale,
                theme: AppTheme.neon,
                localizationsDelegates: appLocalizationsDelegates,
                supportedLocales: AppLocalizations.supportedLocales,
                home: Scaffold(body: home),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }
}
