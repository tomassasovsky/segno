import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/appliance/appliance_host.dart';
import 'package:segno/audio_setup/cubit/monitor_cubit.dart';
import 'package:segno/control/control.dart';
import 'package:segno/instruments/view/computer_keys_host.dart';
import 'package:segno/instruments/view/instruments_page.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/standard_palettes.dart';
import '../../helpers/test_fx_catalogue.dart';
import '../../helpers/text_fit.dart';
import 'instruments_rig.dart';

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

/// The pen's two instruments (`gGTXF`): Electric keys played from a USB
/// controller on channel 1 and the computer keys, and an Acoustic kit,
/// both heard live at 75 %.
Future<void> seedPenInstruments(InstrumentsRig rig) async {
  await rig.settings.add(soundId: 'keys', name: 'Electric keys');
  await rig.settings.add(soundId: 'drums', name: 'Acoustic kit');
  final keys = rig.settings.confirmed.instruments.first.id;
  rig
    ..plug('USB controller')
    ..connectDevice('USB controller', 'USB controller');
  await rig.settings.setMidiInput(
    keys,
    const MidiNoteInput(enabled: true, deviceId: 'USB controller', channel: 1),
  );
  await rig.settings.setComputerKeys(keys, const ComputerKeys(enabled: true));
  await rig.tick();
}

/// The live monitors the page reads, over the rig's looper.
MonitorCubit rigMonitors(InstrumentsRig rig) => MonitorCubit(
  repository: rig.looper,
  settings: SettingsRepository(store: rig.store),
  mixSettings: rig.mix,
  fxPersistence: rig.fx,
)..projectFromRepository();

/// Pumps Audio routing opened on Instruments over [rig] at console size,
/// the appliance's build when [appliance], with the Live presets of
/// [ableton] when given, and the pedal assignments of [control].
/// [largeText] turns on Setup › Appearance › Text size › Large;
/// [effectsFailed] leaves the factory effects unread.
Future<void> pumpInstruments(
  WidgetTester tester,
  InstrumentsRig rig, {
  bool appliance = false,
  MonitorCubit? monitors,
  AbletonLibraryRepository? ableton,
  bool computerKeys = false,
  ControlCubit? control,
  Locale? locale,
  bool largeText = false,
  bool effectsFailed = false,
}) async {
  tester.view
    ..physicalSize = const Size(1920, 1080)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  final monitorCubit = monitors ?? rigMonitors(rig);
  if (monitors == null) monitorCubit.projectFromRepository();
  final bloc = _MockLooperBloc();
  whenListen(
    bloc,
    const Stream<LooperState>.empty(),
    initialState: rig.looper.state,
  );
  final notices = NoticesCubit();
  addTearDown(() => unawaited(monitorCubit.close()));
  addTearDown(() => unawaited(notices.close()));
  // The providers sit above the app, as the app's own do, so a route the
  // page pushes (the device editor) reads them too.
  await tester.pumpWidget(
    MultiRepositoryProvider(
      providers: [
        RepositoryProvider<LooperRepository>.value(value: rig.looper),
        RepositoryProvider.value(value: rig.settings),
        RepositoryProvider.value(value: rig.midi),
        RepositoryProvider.value(value: ApplianceHost(isConsole: appliance)),
        if (ableton != null) RepositoryProvider.value(value: ableton),
      ],
      child: MultiBlocProvider(
        providers: [
          BlocProvider<LooperBloc>.value(value: bloc),
          BlocProvider.value(value: monitorCubit),
          BlocProvider.value(value: notices),
          BlocProvider(
            create: (_) => testFxCatalogueCubit(failed: effectsFailed),
            lazy: false,
          ),
          if (control != null) BlocProvider.value(value: control),
        ],
        child: textSized(
          large: largeText,
          MaterialApp(
            // The computer-key host only when a test asks for it, so key
            // presses reach the page's own handlers otherwise.
            builder: computerKeys
                ? (_, child) => ComputerKeysHost(child: child!)
                : null,
            debugShowCheckedModeBanner: false,
            locale: locale,
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData(
              fontFamily: SurfaceTheme.displayFont,
              fontFamilyFallback: SurfaceTheme.fontFallback,
              extensions: [
                ...standardPalettes,
                SurfaceTheme.dark,
                routingGraphThemeFromSurface(SurfaceTheme.dark),
                SpacingTheme.standard,
                NoticeTheme.standard,
              ],
            ),
            home: const InstrumentsPage(),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// Runs [action] where the rig's own futures and timers run, then settles
/// the frames.
Future<void> act(WidgetTester tester, Future<void> Function() action) async {
  await tester.runAsync(() async {
    await action();
    await Future<void>.delayed(const Duration(milliseconds: 20));
  });
  await tester.pumpAndSettle();
}

/// Unmounts the page where its cubit's closing work can finish.
Future<void> unmount(WidgetTester tester) => tester.runAsync(() async {
  await tester.pumpWidget(const SizedBox.shrink());
  await Future<void>.delayed(const Duration(milliseconds: 20));
});

/// An instrument whose sound this version does not have, as a session saved
/// by a later version holds.
void seedUnavailable(InstrumentsRig rig) => rig.instruments.apply(
  const InstrumentsWorkingCopy(
    instruments: [
      Instrument(
        id: 'old',
        slot: 0,
        name: 'Electric keys',
        sound: PatchSound(id: 'tines', params: [52, 40, 45]),
      ),
    ],
  ),
);
