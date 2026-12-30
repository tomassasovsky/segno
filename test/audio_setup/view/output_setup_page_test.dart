import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/audio_setup/cubit/outputs_cubit.dart';
import 'package:segno/audio_setup/view/output_setup_page.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/helpers.dart';
import '../../helpers/standard_palettes.dart';

class _MockLooperBloc extends MockBloc<LooperEvent, LooperState>
    implements LooperBloc;

class _MockLooperRepository extends Mock implements LooperRepository;

const _status = EngineStatus(
  isConnected: true,
  devicePresent: true,
  deviceName: 'Fake Device',
  inputChannels: 4,
  outputChannels: 4,
);

/// A four-out rig: outputs 1-2 and outputs 3-4.
LooperState _rig({
  Map<int, OutputBus> buses = const {},
  EngineStatus status = _status,
  int busCount = 2,
}) => LooperState(
  status: status,
  outputBusCount: busCount,
  outputSetup: OutputSetup(buses: buses),
);

void main() {
  late _MockLooperBloc bloc;
  late _MockLooperRepository repository;
  late StreamController<LooperState> states;

  setUpAll(() {
    registerFallbackValue(const LooperOutputMuteChanged(0, muted: false));
  });

  setUp(() {
    bloc = _MockLooperBloc();
    repository = _MockLooperRepository();
    states = StreamController<LooperState>.broadcast();
    addTearDown(states.close);
    when(() => repository.looperState).thenAnswer((_) => states.stream);
    when(() => repository.state).thenReturn(_rig());
    when(() => repository.mixGeneration).thenReturn(0);
  });

  Future<void> pump(WidgetTester tester, LooperState state) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    when(() => bloc.state).thenReturn(state);
    whenListen(bloc, states.stream, initialState: state);
    final outputs = OutputsCubit(
      repository: repository,
      settings: SettingsRepository(store: FakeKeyValueStore()),
    );
    addTearDown(() => unawaited(outputs.close()));
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<LooperBloc>.value(value: bloc),
          BlocProvider.value(value: outputs),
        ],
        child: MaterialApp(
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          theme: ThemeData(
            extensions: const [...standardPalettes, SurfaceTheme.dark],
          ),
          home: const OutputSetupPage(),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> push(WidgetTester tester, LooperState state) async {
    when(() => bloc.state).thenReturn(state);
    states.add(state);
    await tester.pump();
    await tester.pump();
  }

  Finder key(String name) => find.byKey(Key(name));

  Future<AppLocalizations> english() =>
      AppLocalizations.delegate.load(const Locale('en'));

  testWidgets('has one block per output, two to a row', (tester) async {
    await pump(tester, _rig());
    final l10n = await english();
    expect(find.text(l10n.routingTabOutputSetup), findsOneWidget);
    expect(key('output_block_0'), findsOneWidget);
    expect(key('output_block_1'), findsOneWidget);
    expect(key('output_block_2'), findsNothing);
    final first = tester.getRect(key('output_block_0'));
    final second = tester.getRect(key('output_block_1'));
    expect(first.left, 24);
    expect(second.right, 1896);
    expect(second.left - first.right, 12);
    expect(first.top, 126);
    expect(first.height, second.height);
  });

  testWidgets('a tap on the name renames the output', (tester) async {
    await pump(tester, _rig());
    await tester.tap(key('output_rename_1'));
    await tester.pumpAndSettle();
    // The sheet starts from the name it has.
    for (var i = 0; i < 20; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.keyW, character: 'W');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(key('console_rename_sheet'), findsNothing);
    expect(find.text('W'), findsWidgets);
  });

  testWidgets('each block edits its own output', (tester) async {
    await pump(tester, _rig());
    await tester.tap(key('output_format_1_mono'));
    await tester.tap(key('output_mute_1'));
    await tester.pump();
    verify(() => bloc.add(const LooperOutputMonoChanged(1, mono: true)))
        .called(1);
    verify(() => bloc.add(const LooperOutputMuteChanged(1, muted: true)))
        .called(1);
    await tester.tap(key('output_format_0_stereo'));
    await tester.pump();
    verifyNever(() => bloc.add(any(that: isA<LooperOutputMonoChanged>())));
  });

  testWidgets('Stereo and Mono say what they do; Mono has no balance', (
    tester,
  ) async {
    await pump(tester, _rig(buses: const {1: OutputBus(mono: true)}));
    final l10n = await english();
    expect(find.text(l10n.setupOutputsStereoNote), findsOneWidget);
    expect(find.text(l10n.routingOutputMonoNote), findsOneWidget);
    expect(key('output_balance_slider_0'), findsOneWidget);
    expect(key('output_balance_slider_1'), findsNothing);
  });

  testWidgets('the mute shows its state and switches back', (tester) async {
    await pump(
      tester,
      _rig(buses: const {kMasterOutputBus: OutputBus(muted: true)}),
    );
    expect(
      tester.widget<SetupSwitch>(key('output_mute_$kMasterOutputBus')).on,
      isTrue,
    );
    await tester.tap(key('output_mute_$kMasterOutputBus'));
    await tester.pump();
    verify(
      () => bloc.add(
        const LooperOutputMuteChanged(kMasterOutputBus, muted: false),
      ),
    ).called(1);
  });

  testWidgets('the level reads in decibels', (tester) async {
    await pump(tester, _rig(buses: const {1: OutputBus(level: 0.8)}));
    final l10n = await english();
    expect(find.text(l10n.routingTrimDb('0')), findsOneWidget);
    expect(find.text(l10n.routingTrimDb('-2')), findsOneWidget);
    expect(
      outputLevelLabel(l10n, 0),
      l10n.routingTrimDb(l10n.routingOutputSilent),
    );
  });

  testWidgets('the level and balance sliders commit once each', (tester) async {
    await pump(tester, _rig());
    final level = key('output_level_slider_0');
    await tester.tapAt(
      tester.getTopLeft(level) + Offset(tester.getSize(level).width / 2, 20),
    );
    await tester.pump(const Duration(milliseconds: 400));
    final levels = verify(
      () => bloc.add(captureAny(that: isA<LooperOutputLevelChanged>())),
    ).captured.cast<LooperOutputLevelChanged>();
    expect(levels, hasLength(1));
    expect(levels.single.bus, 0);
    // The track is narrower than the slider by its readout.
    expect(levels.single.level, inExclusiveRange(0.4, 0.7));

    final balance = key('output_balance_slider_0');
    await tester.tapAt(tester.getTopLeft(balance) + const Offset(100, 20));
    await tester.pump(const Duration(milliseconds: 400));
    final balances = verify(
      () => bloc.add(captureAny(that: isA<LooperOutputBalanceChanged>())),
    ).captured.cast<LooperOutputBalanceChanged>();
    expect(balances, hasLength(1));
    expect(balances.single.balance, lessThan(0));
    expect(balances.single.balance, greaterThanOrEqualTo(-1));
  });

  testWidgets('double taps restore full level and the centre', (tester) async {
    await pump(
      tester,
      _rig(buses: const {kMasterOutputBus: OutputBus(level: .5, balance: .4)}),
    );
    for (final name in ['output_level_slider_0', 'output_balance_slider_0']) {
      final point = tester.getTopLeft(key(name)) + const Offset(300, 20);
      await tester.tapAt(point);
      await tester.pump(const Duration(milliseconds: 40));
      await tester.tapAt(point);
      await tester.pump();
    }
    verify(() => bloc.add(const LooperOutputLevelChanged(0, level: 1)))
        .called(1);
    verify(() => bloc.add(const LooperOutputBalanceChanged(0, balance: 0)))
        .called(1);
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('a balance the encoder was turning is dropped when Mono takes '
      'the slider away', (tester) async {
    await pump(tester, _rig());
    SetupSlider slider() => tester.widget(key('output_balance_slider_0'));
    final track = tester.element(
      find.descendant(
        of: key('output_balance_slider_0'),
        matching: find.byType(SetupSliderTrack),
      ),
    );
    Focus.of(track).requestFocus();
    await tester.pump();
    Actions.maybeInvoke(track, const ActivateIntent());
    Actions.maybeInvoke(track, const EncoderTurnIntent(4));
    await tester.pump();
    expect(slider().value, greaterThan(0.5));

    await push(
      tester,
      _rig(buses: const {kMasterOutputBus: OutputBus(mono: true)}),
    );
    expect(key('output_balance_slider_0'), findsNothing);
    await push(tester, _rig());
    expect(slider().value, 0.5);
    verifyNever(() => bloc.add(any(that: isA<LooperOutputBalanceChanged>())));
  });

  testWidgets('a foreign edit cancels an in-progress level draft', (
    tester,
  ) async {
    await pump(tester, _rig());
    final slider = key('output_level_slider_0');
    final gesture = await tester.startGesture(
      tester.getTopLeft(slider) + const Offset(600, 20),
    );
    await gesture.moveTo(tester.getTopLeft(slider) + const Offset(200, 20));
    await tester.pump();
    await push(
      tester,
      _rig(buses: const {kMasterOutputBus: OutputBus(level: .7)}),
    );
    await gesture.up();
    await tester.pump();
    verifyNever(() => bloc.add(any(that: isA<LooperOutputLevelChanged>())));
    await tester.pump(const Duration(milliseconds: 400));
  });

  testWidgets('a narrower device drops the output it no longer has', (
    tester,
  ) async {
    await pump(tester, _rig());
    await push(
      tester,
      _rig(
        status: const EngineStatus(
          isConnected: true,
          devicePresent: true,
          deviceName: 'Fake Device',
          inputChannels: 2,
          outputChannels: 2,
        ),
        busCount: 1,
      ),
    );
    expect(key('output_block_1'), findsNothing);
    await tester.tap(key('output_mute_0'));
    await tester.pump();
    verify(
      () => bloc.add(
        const LooperOutputMuteChanged(kMasterOutputBus, muted: true),
      ),
    ).called(1);
  });

  testWidgets('with no interface open it says so', (tester) async {
    await pump(tester, const LooperState());
    final l10n = await english();
    expect(find.text(l10n.routingNoDestinationsYet), findsOneWidget);
    expect(key('output_block_0'), findsNothing);
  });
}
