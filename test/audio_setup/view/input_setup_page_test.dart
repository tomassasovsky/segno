import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/audio_setup/cubit/inputs_cubit.dart';
import 'package:segno/audio_setup/view/input_meter.dart';
import 'package:segno/audio_setup/view/input_setup_page.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/notices/notices.dart';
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
  deviceName: 'Scarlett 4i4 USB',
  inputChannels: 4,
  outputChannels: 4,
);

const _rig = LooperState(
  tracks: [Track(), Track(channel: 1)],
  status: _status,
  outputBusCount: 2,
);

/// A Scarlett 4i4 3rd Gen: Inst/Line, Pad and Air on 1-2, one 48 V switch
/// for both, nothing on the rear line inputs 3-4.
InterfaceInputs _fourI4({bool phantom = false}) => InterfaceInputs(
  status: InterfaceInputsStatus.controls,
  inputs: const [
    InterfaceInput(
      level: InputLevel.inst,
      pad: false,
      air: InputAir.off,
      phantomSwitch: 0,
    ),
    InterfaceInput(
      level: InputLevel.line,
      pad: true,
      air: InputAir.presence,
      phantomSwitch: 0,
    ),
  ],
  phantomSwitches: [PhantomSwitch(firstInput: 0, lastInput: 1, on: phantom)],
);

/// [_rig] with a track recording [input].
LooperState _recording(int input, {int inputs = 4}) => LooperState(
  tracks: [
    Track(
      state: TrackState.recording,
      lanes: [Lane(inputChannel: input)],
    ),
    const Track(channel: 1),
  ],
  status: EngineStatus(
    isConnected: true,
    devicePresent: true,
    deviceName: _status.deviceName,
    inputChannels: inputs,
    outputChannels: 4,
  ),
  outputBusCount: 2,
);

LooperState _withSetup(InputSetup setup) => LooperState(
  tracks: _rig.tracks,
  status: _status,
  outputBusCount: 2,
  inputSetup: setup,
);

void main() {
  late _MockLooperBloc bloc;
  late _MockLooperRepository repository;
  late SettingsRepository settings;
  late StreamController<LooperState> states;
  late InterfaceInputs onInterface;
  late NoticesCubit notices;

  setUpAll(() {
    registerFallbackValue(InputLevel.line);
    registerFallbackValue(InputAir.off);
    registerFallbackValue(const LooperInputPanChanged(0, pan: 0));
  });

  setUp(() {
    bloc = _MockLooperBloc();
    repository = _MockLooperRepository();
    settings = SettingsRepository(store: FakeKeyValueStore());
    states = StreamController<LooperState>.broadcast();
    addTearDown(states.close);
    onInterface = _fourI4();
    when(() => repository.looperState).thenAnswer((_) => states.stream);
    when(() => repository.state).thenReturn(_rig);
    when(() => repository.mixGeneration).thenReturn(0);
    when(() => repository.meters).thenReturn(const MeterLevels());
    when(() => repository.meterLevels)
        .thenAnswer((_) => const Stream<MeterLevels>.empty());
    when(() => repository.readInterfaceInputs())
        .thenAnswer((_) async => onInterface);
    when(() => repository.setInterfaceInputLevel(any(), any()))
        .thenAnswer((_) async => EngineResult.ok);
    when(() => repository.setInterfaceInputPad(any(), on: any(named: 'on')))
        .thenAnswer((_) async => EngineResult.ok);
    when(() => repository.setInterfaceInputAir(any(), any()))
        .thenAnswer((_) async => EngineResult.ok);
    when(() => repository.setInterfacePhantomPower(any(), on: any(named: 'on')))
        .thenAnswer((_) async => EngineResult.ok);
    when(() => repository.turnOffInterfaceSetupMode())
        .thenAnswer((_) async => EngineResult.ok);
  });

  Future<void> pump(WidgetTester tester, {LooperState state = _rig}) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    when(() => bloc.state).thenReturn(state);
    whenListen(bloc, states.stream, initialState: state);
    final inputs = InputsCubit(repository: repository, settings: settings);
    addTearDown(() => unawaited(inputs.close()));
    notices = NoticesCubit();
    addTearDown(() => unawaited(notices.close()));
    await tester.pumpWidget(
      RepositoryProvider<LooperRepository>.value(
        value: repository,
        child: MultiBlocProvider(
          providers: [
            BlocProvider<LooperBloc>.value(value: bloc),
            BlocProvider.value(value: inputs),
            BlocProvider.value(value: notices),
          ],
          child: MaterialApp(
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            theme: ThemeData(
              extensions: const [
                ...standardPalettes,
                SurfaceTheme.dark,
                SpacingTheme.standard,
                NoticeTheme.standard,
              ],
            ),
            home: const InputSetupPage(),
          ),
        ),
      ),
    );
    // The page's first read of the interface, then the frame it draws.
    await tester.pump();
    await tester.pump();
  }

  Future<void> push(WidgetTester tester, LooperState state) async {
    when(() => bloc.state).thenReturn(state);
    states.add(state);
    await tester.pump();
    await tester.pump();
  }

  Finder key(String name) => find.byKey(Key(name));

  Future<void> open(WidgetTester tester, int input) async {
    await tester.tap(key('input_row_$input'));
    await tester.pumpAndSettle();
  }

  SetupSwitch switchOf(WidgetTester tester, String name) =>
      tester.widget<SetupSwitch>(key(name));

  Future<AppLocalizations> english() =>
      AppLocalizations.delegate.load(const Locale('en'));

  group('the list', () {
    testWidgets('the knob reaches and marks everything', (tester) async {
      await pump(tester);
      expectKnobReachesEveryTap(tester);
    });

    testWidgets('has one row per input, under the device and its count', (
      tester,
    ) async {
      await pump(tester);
      final l10n = await english();
      expect(find.text(l10n.routingTabInputSetup), findsOneWidget);
      expect(
        find.text(l10n.setupInputsHead('Scarlett 4i4 USB', 4)),
        findsOneWidget,
      );
      expect(find.text(l10n.setupInputsHelp), findsOneWidget);
      for (final input in [0, 1, 2, 3]) {
        expect(key('input_row_$input'), findsOneWidget);
        expect(find.text(l10n.setupInputsIn(input + 1)), findsOneWidget);
      }
      expect(key('input_row_4'), findsNothing);
    });

    testWidgets('rows are the board grid: 96 high and a 2 px rule', (
      tester,
    ) async {
      await pump(tester);
      expect(tester.getSize(key('input_row_0')).height, 98);
      expect(tester.getSize(key('input_row_3')).height, 96);
      expect(
        tester.getRect(key('input_row_1')).top -
            tester.getRect(key('input_row_0')).bottom,
        0,
      );
    });

    testWidgets('48 V shows only where the interface has it', (tester) async {
      await pump(tester);
      expect(key('input_phantom_0'), findsOneWidget);
      expect(key('input_phantom_1'), findsOneWidget);
      expect(key('input_phantom_2'), findsNothing);
      expect(key('input_phantom_3'), findsNothing);
    });

    testWidgets('a stereo pair tags both of its rows', (tester) async {
      await pump(tester, state: _withSetup(InputSetup(pairs: const {2: 0})));
      final l10n = await english();
      expect(find.text(l10n.setupInputsStereo(3, 4)), findsNWidgets(2));
      expect(find.text(l10n.setupInputsStereo(1, 2)), findsNothing);
    });

    testWidgets('the meter draws the gain band and a clip', (tester) async {
      await pump(tester);
      expect(
        tester.widget<InputMeter>(find.byType(InputMeter).first).clipping,
        isFalse,
      );
      await push(
        tester,
        LooperState(
          tracks: _rig.tracks,
          status: const EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Scarlett 4i4 USB',
            inputChannels: 4,
            outputChannels: 4,
            inputClipMask: 1,
          ),
        ),
      );
      expect(
        tester.widget<InputMeter>(find.byType(InputMeter).first).clipping,
        isTrue,
      );
    });

    testWidgets('with no interface open it says so', (tester) async {
      await pump(
        tester,
        state: const LooperState(
          status: EngineStatus(
            isConnected: true,
            deviceName: 'Fake Device',
            inputChannels: 4,
            outputChannels: 4,
          ),
        ),
      );
      final l10n = await english();
      expect(find.text(l10n.routingNoPortsYet), findsOneWidget);
      expect(key('input_row_0'), findsNothing);
    });

    testWidgets('a row opens its input and Back returns to the list', (
      tester,
    ) async {
      await pump(tester);
      final l10n = await english();
      await open(tester, 2);
      expect(key('input_rename'), findsOneWidget);
      expect(find.text(l10n.routingRecordAs), findsOneWidget);
      expect(key('input_row_0'), findsNothing);
      await tester.tap(key('setup_leading'));
      await tester.pumpAndSettle();
      expect(key('input_row_0'), findsOneWidget);
    });
  });

  group('one input', () {
    testWidgets('a mono input shows Pan; a pair shows Balance and its side', (
      tester,
    ) async {
      await pump(tester);
      final l10n = await english();
      await open(tester, 0);
      expect(find.text(l10n.routingPan), findsOneWidget);
      expect(find.text(l10n.routingFormatMonoNote), findsOneWidget);

      await push(tester, _withSetup(InputSetup(pairs: const {0: 0})));
      expect(find.text(l10n.routingBalance), findsOneWidget);
      expect(find.text(l10n.routingPan), findsNothing);
      expect(
        find.text(l10n.routingTrimSide(l10n.routingPairLeft)),
        findsOneWidget,
      );
    });

    testWidgets('Stereo pairs it with the next input', (tester) async {
      await pump(tester);
      await open(tester, 0);
      await tester.tap(key('routing_format_stereo'));
      await tester.pump();
      verify(() => bloc.add(const LooperInputPairChanged(0, paired: true)))
          .called(1);
    });

    testWidgets('the placement slider commits once, as a pan', (tester) async {
      await pump(tester);
      await open(tester, 0);
      final slider = key('routing_placement_slider');
      await tester.tapAt(tester.getTopLeft(slider) + const Offset(700, 20));
      await tester.pump(const Duration(milliseconds: 400));
      final captured = verify(
        () => bloc.add(captureAny(that: isA<LooperInputPanChanged>())),
      ).captured.cast<LooperInputPanChanged>();
      expect(captured, hasLength(1));
      expect(captured.single.input, 0);
      expect(captured.single.pan, greaterThan(0));
    });

    testWidgets('the trim slider commits in half-decibel steps', (
      tester,
    ) async {
      await pump(tester);
      await open(tester, 0);
      final slider = key('routing_trim_slider');
      await tester.tapAt(tester.getTopLeft(slider) + const Offset(200, 20));
      await tester.pump(const Duration(milliseconds: 400));
      final captured = verify(
        () => bloc.add(captureAny(that: isA<LooperInputTrimChanged>())),
      ).captured.cast<LooperInputTrimChanged>();
      expect(captured, hasLength(1));
      expect(captured.single.db % kInputTrimStepDb, 0);
      expect(captured.single.db, inInclusiveRange(kMinInputTrimDb, 0));
    });

    testWidgets('double taps restore center and zero', (tester) async {
      await pump(tester);
      await open(tester, 0);
      final placement = key('routing_placement_slider');
      final panPoint = tester.getTopLeft(placement) + const Offset(700, 20);
      await tester.tapAt(panPoint);
      await tester.pump(const Duration(milliseconds: 40));
      await tester.tapAt(panPoint);
      await tester.pump();
      verify(() => bloc.add(const LooperInputPanChanged(0, pan: 0))).called(1);

      final trim = key('routing_trim_slider');
      final trimPoint = tester.getTopLeft(trim) + const Offset(200, 20);
      await tester.tapAt(trimPoint);
      await tester.pump(const Duration(milliseconds: 40));
      await tester.tapAt(trimPoint);
      await tester.pump();
      verify(() => bloc.add(const LooperInputTrimChanged(0, db: 0))).called(1);
      await tester.pump(const Duration(milliseconds: 400));
    });

    testWidgets('a slider previews under the finger and commits once on '
        'release', (tester) async {
      await pump(tester);
      await open(tester, 0);
      final l10n = await english();
      expect(find.text(l10n.routingTrimDb('0.0')), findsOneWidget);
      final slider = key('routing_trim_slider');
      final gesture = await tester.startGesture(
        tester.getTopLeft(slider) + const Offset(600, 20),
      );
      await gesture.moveTo(tester.getTopLeft(slider) + const Offset(100, 20));
      await tester.pump();
      expect(find.text(l10n.routingTrimDb('0.0')), findsNothing);
      verifyNever(() => bloc.add(any(that: isA<LooperInputTrimChanged>())));
      await gesture.up();
      await tester.pump();
      verify(() => bloc.add(any(that: isA<LooperInputTrimChanged>())))
          .called(1);
      await tester.pump(const Duration(milliseconds: 400));
    });

    testWidgets('a foreign trim edit cancels an in-progress draft', (
      tester,
    ) async {
      await pump(tester);
      await open(tester, 0);
      final slider = key('routing_trim_slider');
      final gesture = await tester.startGesture(
        tester.getTopLeft(slider) + const Offset(600, 20),
      );
      await gesture.moveTo(tester.getTopLeft(slider) + const Offset(100, 20));
      await tester.pump();
      await push(tester, _withSetup(InputSetup(trimDb: const {0: -6})));
      await gesture.up();
      await tester.pump();
      verifyNever(() => bloc.add(any(that: isA<LooperInputTrimChanged>())));
      await tester.pump(const Duration(milliseconds: 400));
    });

    testWidgets('after a drag cut short, the next drag still writes', (
      tester,
    ) async {
      await pump(tester);
      await open(tester, 0);
      final slider = key('routing_trim_slider');
      final first = await tester.startGesture(
        tester.getTopLeft(slider) + const Offset(600, 20),
      );
      await first.moveTo(tester.getTopLeft(slider) + const Offset(100, 20));
      await tester.pump();
      await push(tester, _withSetup(InputSetup(trimDb: const {0: -6})));
      await first.cancel();
      await tester.pump(const Duration(milliseconds: 400));
      verifyNever(() => bloc.add(any(that: isA<LooperInputTrimChanged>())));

      final second = await tester.startGesture(
        tester.getTopLeft(slider) + const Offset(600, 20),
      );
      await second.moveTo(tester.getTopLeft(slider) + const Offset(100, 20));
      await tester.pump();
      await second.up();
      await tester.pump();
      verify(() => bloc.add(any(that: isA<LooperInputTrimChanged>())))
          .called(1);
      await tester.pump(const Duration(milliseconds: 400));
    });

    testWidgets('closing the page during a drag is harmless', (tester) async {
      await pump(tester);
      await open(tester, 0);
      final slider = key('routing_trim_slider');
      final gesture = await tester.startGesture(
        tester.getTopLeft(slider) + const Offset(600, 20),
      );
      await gesture.moveTo(tester.getTopLeft(slider) + const Offset(100, 20));
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(tester.takeException(), isNull);
      await gesture.cancel();
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('a clipping input says so, and the meter reads CLIP', (
      tester,
    ) async {
      await pump(tester);
      await open(tester, 0);
      final l10n = await english();
      expect(find.text(l10n.routingClipNote), findsNothing);
      expect(find.text(l10n.routingTrimNote), findsOneWidget);
      await push(
        tester,
        LooperState(
          tracks: _rig.tracks,
          status: const EngineStatus(
            isConnected: true,
            devicePresent: true,
            deviceName: 'Scarlett 4i4 USB',
            inputChannels: 4,
            outputChannels: 4,
            inputClipMask: 1,
          ),
        ),
      );
      expect(find.text(l10n.routingClipNote), findsOneWidget);
      expect(find.text(l10n.routingTrimNote), findsOneWidget);
      expect(find.text(l10n.routingClip), findsOneWidget);
    });

    testWidgets('the format lock covers both members of a pair', (
      tester,
    ) async {
      await pump(tester, state: _recording(0));
      final l10n = await english();
      await open(tester, 1);
      expect(find.text(l10n.routingLockedFormat), findsOneWidget);
      await tester.tap(key('routing_format_stereo'));
      await tester.pump();
      verifyNever(() => bloc.add(any(that: isA<LooperInputPairChanged>())));

      await tester.tap(key('setup_leading'));
      await tester.pumpAndSettle();
      await open(tester, 2);
      expect(find.text(l10n.routingLockedFormat), findsNothing);
    });

    testWidgets('a device without the input returns to the list', (
      tester,
    ) async {
      await pump(tester);
      await open(tester, 3);
      await push(tester, _recording(0, inputs: 2));
      await tester.pumpAndSettle();
      expect(key('input_rename'), findsNothing);
      expect(key('input_row_1'), findsOneWidget);
      expect(key('input_row_3'), findsNothing);
    });
  });

  group('the interface switches', () {
    testWidgets('show exactly the switches the input has', (tester) async {
      await pump(tester);
      await open(tester, 0);
      expect(
        tester
            .widget<SetupChoice<InputLevel>>(key('routing_interface_level'))
            .selected,
        InputLevel.inst,
      );
      expect(switchOf(tester, 'routing_interface_pad').on, isFalse);
      expect(switchOf(tester, 'routing_interface_air').on, isFalse);
      expect(switchOf(tester, 'routing_interface_phantom').on, isFalse);
      expect(key('routing_interface_air_choice'), findsNothing);

      await tester.tap(key('setup_leading'));
      await tester.pumpAndSettle();
      await open(tester, 1);
      expect(switchOf(tester, 'routing_interface_pad').on, isTrue);
      expect(switchOf(tester, 'routing_interface_air').on, isTrue);

      await tester.tap(key('setup_leading'));
      await tester.pumpAndSettle();
      await open(tester, 2);
      expect(key('routing_interface_level'), findsNothing);
      expect(key('routing_interface_phantom'), findsNothing);
      expect(key('routing_interface_no_switches'), findsOneWidget);
    });

    testWidgets('the ? explains only the switches the input has (SEG-290)', (
      tester,
    ) async {
      await pump(tester);
      await open(tester, 1);
      final l10n = await english();
      final mark = find.byKey(Key('explain_${l10n.routingInterface}'));
      await tester.ensureVisible(mark);
      await tester.pumpAndSettle();
      await tester.tap(mark);
      await tester.pumpAndSettle();
      expect(find.textContaining(l10n.explainPad), findsOneWidget);
      expect(find.textContaining(l10n.explainAir), findsOneWidget);
      await tester.tap(find.byKey(const Key('explain_scrim')));
      await tester.pumpAndSettle();

      await tester.tap(key('setup_leading'));
      await tester.pumpAndSettle();
      await open(tester, 2);
      expect(mark, findsNothing);
    });

    testWidgets('a shared 48 V switch names both inputs', (tester) async {
      await pump(tester);
      await open(tester, 0);
      final l10n = await english();
      expect(find.text(l10n.routingInterfacePhantomInputs(1, 2)), findsOne);
    });

    testWidgets('a three-way Air is a choice', (tester) async {
      onInterface = const InterfaceInputs(
        status: InterfaceInputsStatus.controls,
        inputs: [
          InterfaceInput(
            level: InputLevel.line,
            air: InputAir.presenceDrive,
            airThreeWay: true,
          ),
        ],
      );
      await pump(tester);
      await open(tester, 0);
      expect(key('routing_interface_air'), findsNothing);
      expect(
        tester
            .widget<SetupChoice<InputAir>>(key('routing_interface_air_choice'))
            .selected,
        InputAir.presenceDrive,
      );
      await tester.tap(key('routing_interface_air_presence'));
      await tester.pump();
      verify(() => repository.setInterfaceInputAir(0, InputAir.presence));
    });

    testWidgets('choosing what is already set writes nothing', (tester) async {
      await pump(tester);
      await open(tester, 0);
      await tester.tap(key('routing_interface_level_inst'));
      await tester.pump();
      verifyNever(() => repository.setInterfaceInputLevel(any(), any()));
    });

    testWidgets('each switch writes its input', (tester) async {
      await pump(tester);
      await open(tester, 0);
      await tester.tap(key('routing_interface_level_line'));
      await tester.tap(key('routing_interface_pad'));
      await tester.tap(key('routing_interface_air'));
      await tester.pump();
      verify(() => repository.setInterfaceInputLevel(0, InputLevel.line));
      verify(() => repository.setInterfaceInputPad(0, on: true));
      verify(() => repository.setInterfaceInputAir(0, InputAir.presence));
    });

    testWidgets('a recording on the input disables them and says why', (
      tester,
    ) async {
      await pump(tester, state: _recording(0));
      await open(tester, 0);
      final l10n = await english();
      expect(switchOf(tester, 'routing_interface_pad').onChanged, isNull);
      expect(switchOf(tester, 'routing_interface_phantom').onChanged, isNull);
      expect(
        tester
            .widget<SetupChoice<InputLevel>>(key('routing_interface_level'))
            .onChanged,
        isNull,
      );
      expect(find.text(l10n.routingLockedInterface), findsOneWidget);
      expect(find.text(l10n.routingLockedFormat), findsOneWidget);
    });

    testWidgets('a recording on an input the 48 V switch also powers locks '
        'them', (tester) async {
      onInterface = const InterfaceInputs(
        status: InterfaceInputsStatus.controls,
        inputs: [
          InterfaceInput(pad: false, phantomSwitch: 0),
          InterfaceInput(pad: false, phantomSwitch: 0),
          InterfaceInput(pad: false, phantomSwitch: 0),
          InterfaceInput(pad: false, phantomSwitch: 0),
        ],
        phantomSwitches: [
          PhantomSwitch(firstInput: 0, lastInput: 3, on: false),
        ],
      );
      await pump(tester, state: _recording(3));
      expect(switchOf(tester, 'input_phantom_0').onChanged, isNull);
      await open(tester, 0);
      final l10n = await english();
      expect(switchOf(tester, 'routing_interface_pad').onChanged, isNull);
      expect(find.text(l10n.routingLockedInterface), findsOneWidget);
    });

    testWidgets('an interface without switches says to use its own', (
      tester,
    ) async {
      onInterface = InterfaceInputs.none;
      await pump(tester);
      await open(tester, 0);
      expect(key('routing_interface_none'), findsOneWidget);
      expect(key('routing_interface_level'), findsNothing);
    });

    testWidgets('setup mode says so and turns off on request', (tester) async {
      onInterface = const InterfaceInputs(
        status: InterfaceInputsStatus.setupMode,
      );
      await pump(tester);
      await open(tester, 0);
      expect(key('routing_interface_setup_mode'), findsOneWidget);
      tester
          .widget<SetupButton>(key('routing_interface_setup_mode_off'))
          .onTap!();
      await tester.pump();
      verify(() => repository.turnOffInterfaceSetupMode()).called(1);
    });

    testWidgets('after setup mode, asks for a power cycle', (tester) async {
      onInterface = const InterfaceInputs(
        status: InterfaceInputsStatus.setupModeRestart,
      );
      await pump(tester);
      await open(tester, 0);
      expect(key('routing_interface_restart'), findsOneWidget);
    });

    testWidgets('a change the interface refuses is said', (tester) async {
      when(() => repository.setInterfaceInputPad(any(), on: any(named: 'on')))
          .thenAnswer((_) async => EngineResult.device);
      await pump(tester);
      await open(tester, 0);
      final log = NoticeLog(notices);
      addTearDown(() => unawaited(log.close()));
      await tester.tap(key('routing_interface_pad'));
      await tester.pump();
      await tester.pump();
      expect(log.said(AppNoticeId.interfaceSwitchRefused), isTrue);
      await tester.pump(const Duration(seconds: 10));
    });
  });

  group('48 V', () {
    testWidgets('asks first, naming the inputs, and writes once on confirm', (
      tester,
    ) async {
      await pump(tester);
      await tester.tap(key('input_phantom_0'));
      await tester.pumpAndSettle();
      final l10n = await english();
      expect(find.text(l10n.routingPhantomTitle), findsOneWidget);
      expect(find.text(l10n.setupPhantomBodyRange(1, 2)), findsOneWidget);
      expect(find.text(l10n.setupPhantomNote), findsOneWidget);
      verifyNever(
        () => repository.setInterfacePhantomPower(any(), on: any(named: 'on')),
      );
      await tester.tap(key('phantom_confirm'));
      await tester.pumpAndSettle();
      expect(key('phantom_sheet'), findsNothing);
      verify(() => repository.setInterfacePhantomPower(0, on: true)).called(1);
    });

    testWidgets('the sheet is the board size, under the band', (tester) async {
      await pump(tester);
      await tester.tap(key('input_phantom_0'));
      await tester.pumpAndSettle();
      final sheet = tester.getRect(key('phantom_sheet'));
      expect(sheet.width, 1100);
      expect(sheet.center.dx, 960);
      expect(sheet.center.dy, closeTo(556, 1));
    });

    testWidgets('a recording that starts while it asks writes nothing', (
      tester,
    ) async {
      await pump(tester);
      await tester.tap(key('input_phantom_0'));
      await tester.pumpAndSettle();
      await push(tester, _recording(1));
      await tester.tap(key('phantom_confirm'));
      await tester.pumpAndSettle();
      verifyNever(
        () => repository.setInterfacePhantomPower(any(), on: any(named: 'on')),
      );
    });

    testWidgets('Cancel, the dimmed page and Escape write nothing', (
      tester,
    ) async {
      await pump(tester);
      await tester.tap(key('input_phantom_0'));
      await tester.pumpAndSettle();
      await tester.tap(key('phantom_cancel'));
      await tester.pumpAndSettle();
      expect(key('phantom_sheet'), findsNothing);

      await tester.tap(key('input_phantom_0'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(40, 1040));
      await tester.pumpAndSettle();
      expect(key('phantom_sheet'), findsNothing);

      await tester.tap(key('input_phantom_0'));
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(key('phantom_sheet'), findsNothing);
      verifyNever(
        () => repository.setInterfacePhantomPower(any(), on: any(named: 'on')),
      );
    });

    testWidgets('one input names just that input', (tester) async {
      onInterface = const InterfaceInputs(
        status: InterfaceInputsStatus.controls,
        inputs: [InterfaceInput.none, InterfaceInput(phantomSwitch: 0)],
        phantomSwitches: [
          PhantomSwitch(firstInput: 1, lastInput: 1, on: false),
        ],
      );
      await pump(tester);
      await open(tester, 1);
      await tester.tap(key('routing_interface_phantom'));
      await tester.pumpAndSettle();
      final l10n = await english();
      expect(find.text(l10n.setupPhantomBodyOne(2)), findsOneWidget);
    });

    testWidgets('turns off without asking', (tester) async {
      onInterface = _fourI4(phantom: true);
      await pump(tester);
      await tester.tap(key('input_phantom_0'));
      await tester.pumpAndSettle();
      expect(key('phantom_sheet'), findsNothing);
      verify(() => repository.setInterfacePhantomPower(0, on: false)).called(1);
    });
  });
}
