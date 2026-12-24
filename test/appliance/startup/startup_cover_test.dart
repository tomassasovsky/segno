import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/appliance/startup/startup_cover.dart';
import 'package:segno/audio_setup/cubit/audio_setup_cubit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/theme/app_theme.dart';

class _MockPedal extends MockCubit<PedalState> implements PedalCubit;

class _MockAudio extends MockCubit<AudioSetupState> implements AudioSetupCubit;

void main() {
  late StreamController<PedalState> pedalStates;
  late _MockPedal pedal;
  late _MockAudio audio;

  setUp(() {
    pedalStates = StreamController<PedalState>();
    pedal = _MockPedal();
    audio = _MockAudio();
    whenListen(pedal, pedalStates.stream, initialState: const PedalState());
    whenListen(
      audio,
      const Stream<AudioSetupState>.empty(),
      initialState: const AudioSetupState(
        engineStatus: EngineStatus(deviceName: 'Scarlett 18i20'),
      ),
    );
  });

  tearDown(() => pedalStates.close());

  Future<void> pump(WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<PedalCubit>.value(value: pedal),
          BlocProvider<AudioSetupCubit>.value(value: audio),
        ],
        child: MaterialApp(
          theme: AppTheme.neon,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: const StartupCover(child: Text('stage')),
        ),
      ),
    );
  }

  final cover = find.byKey(const Key('startup_cover'));

  testWidgets('names the interface done and waits on the pedals, then fades '
      'out once the pedal board says hello', (tester) async {
    await pump(tester);
    expect(cover, findsOneWidget);
    expect(find.text('segno'), findsOneWidget);
    expect(find.text('Scarlett 18i20'), findsOneWidget);
    expect(find.byKey(const Key('system_step_done')), findsOneWidget);
    expect(find.byKey(const Key('system_step_now')), findsOneWidget);
    // No session reopens at boot, so no step says one is opening.
    expect(find.textContaining('Opening'), findsNothing);

    pedalStates.add(const PedalState(status: PedalLinkStatus.connected));
    await tester.pump();
    await tester.pump();
    expect(find.byKey(const Key('system_step_done')), findsNWidgets(2));
    expect(cover, findsOneWidget);

    await tester.pump(StartupCover.settle);
    await tester.pumpAndSettle();
    expect(cover, findsNothing);
  });

  testWidgets('goes on without pedals after the timeout', (tester) async {
    await pump(tester);
    await tester.pump(const Duration(seconds: 3));
    expect(cover, findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(cover, findsNothing);
  });
}
