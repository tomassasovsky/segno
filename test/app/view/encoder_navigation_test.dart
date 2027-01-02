import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/app/view/encoder_navigation.dart';
import 'package:segno/appliance/power_off/cubit/power_cubit.dart';
import 'package:segno/appliance/startup/startup_cover.dart';
import 'package:segno/audio_setup/cubit/audio_setup_cubit.dart';
import 'package:segno/common/encoder_intents.dart';
import 'package:segno/control/control.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/view/loop_settings/loop_settings_widgets.dart';
import 'package:segno/pedal/cubit/encoder_cubit.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

class _MockControl extends MockCubit<ControlState> implements ControlCubit;

class _MockPedal extends MockCubit<PedalState> implements PedalCubit;

class _MockPower extends MockCubit<PowerState> implements PowerCubit;

class _MockAudio extends MockCubit<AudioSetupState> implements AudioSetupCubit;

void main() {
  late FakePedalLink link;
  late PedalRepository pedal;
  late _MockControl control;
  late int stagePresses;
  late _MockPower power;

  setUp(() {
    control = _MockControl();
    when(() => control.state).thenReturn(const ControlState());
    stagePresses = 0;
    power = _MockPower();
    when(() => power.state).thenReturn(const PowerState());
  });

  /// [covered]: under the console's startup screen, which waits on a pedal
  /// board that never answers.
  Future<void> pump(WidgetTester tester, {bool covered = false}) async {
    // Inside the test's zone, so the link's events are delivered by pump.
    link = FakePedalLink();
    pedal = PedalRepository(link);
    link.hello();
    await tester.pump();
    final pedalCubit = _MockPedal();
    final audio = _MockAudio();
    whenListen(
      pedalCubit,
      const Stream<PedalState>.empty(),
      initialState: const PedalState(),
    );
    whenListen(
      audio,
      const Stream<AudioSetupState>.empty(),
      initialState: const AudioSetupState(),
    );
    await tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider(create: (_) => EncoderCubit(pedal: pedal)),
          BlocProvider<ControlCubit>.value(value: control),
          BlocProvider<PowerCubit>.value(value: power),
          BlocProvider<PedalCubit>.value(value: pedalCubit),
          BlocProvider<AudioSetupCubit>.value(value: audio),
        ],
        child: MaterialApp(
          navigatorKey: segnoNavigatorKey,
          theme: AppTheme.neon,
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          builder: (context, child) {
            final stage = EncoderNavigation(
              onStagePress: () async => stagePresses++,
              child: child!,
            );
            return covered
                ? StartupCover(
                    pedalTimeout: const Duration(milliseconds: 100),
                    child: stage,
                  )
                : stage;
          },
          home: const Scaffold(body: Text('stage')),
        ),
      ),
    );
  }

  /// Unmounts and closes the repository inside the test, so its liveness
  /// timer is not left pending.
  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    // The watchdog is cancelled synchronously; the stream closes then drain
    // on the next pump.
    unawaited(pedal.dispose());
    await tester.pump();
  }

  Future<void> openPage(WidgetTester tester, Widget body) async {
    segnoNavigatorKey.currentState!.push(
      MaterialPageRoute<void>(builder: (_) => Scaffold(body: body)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> turn(WidgetTester tester, int delta) async {
    link.turn(delta);
    await tester.pump();
  }

  Future<void> press(WidgetTester tester) async {
    link
      ..pressEncoder(down: true)
      ..pressEncoder(down: false);
    await tester.pump();
  }

  /// Whether the primary focus sits inside the control keyed [key].
  bool focused(WidgetTester tester, String key) {
    final target = tester.element(find.byKey(Key(key)));
    final node = FocusManager.instance.primaryFocus?.context;
    if (node is! Element) return false;
    if (node == target) return true;
    var inside = false;
    node.visitAncestorElements((element) {
      inside = element == target;
      return !inside;
    });
    return inside;
  }

  group('on the stage', () {
    for (final phase in [PowerPhase.saving, PowerPhase.goodbye]) {
      testWidgets('while Segno switches off (${phase.name}) a turn and a press '
          'do nothing (SEG-275)', (tester) async {
        final state = PowerState(
          phase: phase,
          action: PowerAction.shutDown,
          step: phase == PowerPhase.saving ? PowerStep.renderStems : null,
        );
        when(() => power.state).thenReturn(state);
        await pump(tester);
        await turn(tester, 2);
        await press(tester);
        verifyNever(() => control.encoderTurned(any()));
        expect(stagePresses, 0);
        await finish(tester);
      });
    }

    testWidgets('a turn is the performance control', (tester) async {
      await pump(tester);
      await turn(tester, 3);
      verify(() => control.encoderTurned(3)).called(1);
      await finish(tester);
    });

    testWidgets('a press opens Settings', (tester) async {
      await pump(tester);
      await press(tester);
      expect(stagePresses, 1);
      verifyNever(() => control.encoderTurned(any()));
      await finish(tester);
    });

    testWidgets('the encoder waits while the startup screen covers the '
        'stage', (tester) async {
      await pump(tester, covered: true);
      await turn(tester, 3);
      await press(tester);
      verifyNever(() => control.encoderTurned(any()));
      expect(stagePresses, 0);
      // No pedal board answers: the cover goes after its timeout.
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      await turn(tester, 2);
      verify(() => control.encoderTurned(2)).called(1);
      await finish(tester);
    });
  });

  testWidgets('a push, a turn or Escape closes a ? bubble opened by touch and '
      'reaches nothing on the page (SEG-290)', (tester) async {
    await pump(tester);
    var pressed = 0;
    final control = FocusNode();
    addTearDown(control.dispose);
    await openPage(
      tester,
      SetupFrame(
        title: 'Loop',
        body: Align(
          alignment: Alignment.bottomLeft,
          child: SizedBox(
            width: 600,
            child: SetupBlock(
              title: 'Hear the click',
              explain: 'When you hear it.',
              children: [
                FocusableActionDetector(
                  focusNode: control,
                  actions: {
                    ActivateIntent: CallbackAction<ActivateIntent>(
                      onInvoke: (_) => pressed++,
                    ),
                  },
                  child: const SizedBox(height: 60),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    control.requestFocus();
    await tester.pump();
    final bubble = find.byKey(const Key('explain_bubble'));
    for (final close in <Future<void> Function()>[
      () => press(tester),
      () => turn(tester, 1),
      () => tester.sendKeyEvent(LogicalKeyboardKey.escape),
    ]) {
      await tester.tap(find.byKey(const Key('explain_Hear the click')));
      await tester.pumpAndSettle();
      expect(bubble, findsOneWidget);
      await close();
      await tester.pumpAndSettle();
      expect(bubble, findsNothing);
      expect(pressed, 0);
      expect(control.hasPrimaryFocus, isTrue);
      expect(find.byType(SetupFrame), findsOneWidget);
    }
    await press(tester);
    expect(pressed, 1);
    await finish(tester);
  });

  group('a layer over the stage that holds focus', () {
    testWidgets('takes the press and the turn before the stage', (
      tester,
    ) async {
      await pump(tester);
      var presses = 0;
      final turns = <int>[];
      final focus = FocusNode();
      addTearDown(focus.dispose);
      segnoNavigatorKey.currentState!.overlay!.insert(
        OverlayEntry(
          builder: (_) => Actions(
            actions: <Type, Action<Intent>>{
              StageEncoderPressIntent: CallbackAction<StageEncoderPressIntent>(
                onInvoke: (_) => presses++,
              ),
              StageEncoderTurnIntent: CallbackAction<StageEncoderTurnIntent>(
                onInvoke: (intent) => turns.add(intent.delta),
              ),
            },
            child: Focus(focusNode: focus, child: const SizedBox()),
          ),
        ),
      );
      await tester.pump();
      focus.requestFocus();
      await tester.pump();
      await press(tester);
      await turn(tester, 2);
      expect(presses, 1);
      expect(turns, [2]);
      expect(stagePresses, 0);
      verifyNever(() => control.encoderTurned(any()));
      await finish(tester);
    });
  });

  group('over a page', () {
    Widget stops(List<String> activated) => Column(
      children: [
        for (final name in ['a', 'b', 'c'])
          LoopFocusable(
            key: Key(name),
            onActivate: () => activated.add(name),
            child: const SizedBox(width: 40, height: 40),
          ),
      ],
    );

    testWidgets('a turn moves focus, never the volume', (tester) async {
      await pump(tester);
      await openPage(tester, stops([]));
      await turn(tester, 1);
      expect(focused(tester, 'a'), isTrue);
      await turn(tester, 2);
      expect(focused(tester, 'c'), isTrue);
      await turn(tester, -1);
      expect(focused(tester, 'b'), isTrue);
      verifyNever(() => control.encoderTurned(any()));
      await finish(tester);
    });

    testWidgets('focus going round a long page scrolls to it', (tester) async {
      await pump(tester);
      await openPage(
        tester,
        SizedBox(height: 100, child: SingleChildScrollView(child: stops([]))),
      );
      final view = tester.getRect(find.byType(SingleChildScrollView));
      void sees(String key) {
        expect(focused(tester, key), isTrue);
        final rect = tester.getRect(find.byKey(Key(key)));
        expect(rect.top, greaterThanOrEqualTo(view.top), reason: key);
        expect(rect.bottom, lessThanOrEqualTo(view.bottom), reason: key);
      }

      await turn(tester, 3);
      sees('c');
      await turn(tester, 1);
      await tester.pump();
      sees('a');
      await turn(tester, -1);
      await tester.pump();
      sees('c');
      await finish(tester);
    });

    testWidgets('a touch hides the mark; the next turn or press shows it where '
        'it was and does nothing else', (tester) async {
      final activated = <String>[];
      FocusHighlightMode mode() => FocusManager.instance.highlightMode;
      await pump(tester);
      await openPage(tester, stops(activated));
      await turn(tester, 2);
      expect(mode(), FocusHighlightMode.traditional);

      await tester.tapAt(const Offset(5, 5));
      await tester.pump();
      expect(mode(), FocusHighlightMode.touch);
      await press(tester);
      expect(mode(), FocusHighlightMode.traditional);
      expect(activated, isEmpty);
      await press(tester);
      expect(activated, ['b']);

      await tester.tapAt(const Offset(5, 5));
      await turn(tester, 1);
      expect(focused(tester, 'b'), isTrue);
      await turn(tester, 1);
      expect(focused(tester, 'c'), isTrue);
      await finish(tester);
    });

    testWidgets('a control in the middle of a list stops clear of its faded '
        'edges, either way', (tester) async {
      await pump(tester);
      await openPage(
        tester,
        SizedBox(
          height: 240,
          child: SingleChildScrollView(
            child: Column(
              children: [
                for (var i = 0; i < 12; i++)
                  SetupButton(key: Key('row$i'), label: '$i', onTap: () {}),
              ],
            ),
          ),
        ),
      );
      final view = tester.getRect(find.byType(SingleChildScrollView));
      Future<void> stopsClear(int turns, String key) async {
        await turn(tester, turns);
        await tester.pump();
        expect(focused(tester, key), isTrue);
        final rect = tester.getRect(find.byKey(Key(key)));
        expect(rect.top - view.top, greaterThanOrEqualTo(47.9));
        expect(view.bottom - rect.bottom, greaterThanOrEqualTo(47.9));
      }

      await stopsClear(8, 'row7');
      await stopsClear(-4, 'row3');
      await finish(tester);
    });

    testWidgets('the mark comes back on the screen when a finger scrolled its '
        'control away', (tester) async {
      await pump(tester);
      await openPage(
        tester,
        SizedBox(
          height: 240,
          child: SingleChildScrollView(
            child: Column(
              children: [
                for (var i = 0; i < 12; i++)
                  SetupButton(key: Key('row$i'), label: '$i', onTap: () {}),
              ],
            ),
          ),
        ),
      );
      await turn(tester, 2);
      final view = find.byType(SingleChildScrollView);
      await tester.drag(view, const Offset(0, -500));
      await tester.pumpAndSettle();
      final row = find.byKey(const Key('row1'));
      expect(tester.getRect(row).bottom, lessThan(tester.getRect(view).top));

      await turn(tester, 1);
      await tester.pump();
      expect(focused(tester, 'row1'), isTrue);
      expect(tester.getRect(row).top, greaterThan(tester.getRect(view).top));
      await finish(tester);
    });

    testWidgets('a press activates the focused control', (tester) async {
      final activated = <String>[];
      await pump(tester);
      await openPage(tester, stops(activated));
      await turn(tester, 2);
      await press(tester);
      expect(activated, ['b']);
      expect(stagePresses, 0);
      await finish(tester);
    });

    testWidgets('a focused layer takes the encoder before the focus moves', (
      tester,
    ) async {
      final activated = <String>[];
      final turns = <int>[];
      var presses = 0;
      final focus = FocusNode();
      addTearDown(focus.dispose);
      await pump(tester);
      await openPage(
        tester,
        Column(
          children: [
            Actions(
              actions: <Type, Action<Intent>>{
                StageEncoderPressIntent:
                    CallbackAction<StageEncoderPressIntent>(
                      onInvoke: (_) => presses++,
                    ),
                StageEncoderTurnIntent: CallbackAction<StageEncoderTurnIntent>(
                  onInvoke: (intent) => turns.add(intent.delta),
                ),
              },
              child: Focus(focusNode: focus, child: const SizedBox()),
            ),
            stops(activated),
          ],
        ),
      );
      focus.requestFocus();
      await tester.pump();
      await turn(tester, 2);
      await press(tester);
      expect(turns, [2]);
      expect(presses, 1);
      expect(focus.hasPrimaryFocus, isTrue);
      expect(activated, isEmpty);
      await finish(tester);
    });

    testWidgets('a press on a Setup button does what a tap does', (
      tester,
    ) async {
      final activated = <String>[];
      await pump(tester);
      await openPage(
        tester,
        Column(
          children: [
            for (final name in ['a', 'b'])
              SetupButton(label: name, onTap: () => activated.add(name)),
            const SetupButton(label: 'off', onTap: null),
          ],
        ),
      );
      await turn(tester, 2);
      await press(tester);
      expect(activated, ['b']);
      // Past the disabled one, round to the first.
      await turn(tester, 1);
      await press(tester);
      expect(activated, ['b', 'a']);
      expect(stagePresses, 0);
      await finish(tester);
    });

    testWidgets('a key held on a Setup button activates it once', (
      tester,
    ) async {
      final activated = <String>[];
      await pump(tester);
      await openPage(
        tester,
        SetupButton(label: 'a', onTap: () => activated.add('a')),
      );
      await turn(tester, 1);
      for (final key in [LogicalKeyboardKey.enter, LogicalKeyboardKey.space]) {
        activated.clear();
        await tester.sendKeyDownEvent(key);
        await tester.sendKeyRepeatEvent(key);
        await tester.sendKeyRepeatEvent(key);
        await tester.sendKeyUpEvent(key);
        expect(activated, ['a'], reason: '$key');
      }
      await finish(tester);
    });

    group('a Setup slider', () {
      late double value;
      late List<String> told;
      late int taps;
      late ValueNotifier<bool> enabled;
      late ValueNotifier<bool> shown;
      late StateSetter setValue;

      Future<void> openSlider(
        WidgetTester tester, {
        bool steps = false,
        bool drags = false,
      }) async {
        value = 0.5;
        told = [];
        taps = 0;
        enabled = ValueNotifier(true);
        addTearDown(enabled.dispose);
        shown = ValueNotifier(true);
        addTearDown(shown.dispose);
        await pump(tester);
        await openPage(
          tester,
          ListenableBuilder(
            listenable: Listenable.merge([enabled, shown]),
            builder: (context, _) => StatefulBuilder(
              builder: (context, setState) {
                setValue = setState;
                return Column(
                  children: [
                    if (shown.value)
                      SetupSlider(
                        value: value,
                        label: 'level',
                        step: 0.1,
                        onChanged: enabled.value && !drags
                            ? (to) => setState(() => value = to)
                            : null,
                        onDragBy: drags ? (_) {} : null,
                        onStep: steps ? (by) => told.add('step $by') : null,
                        onChangeEnd: (to) => told.add(to.toStringAsFixed(1)),
                        onChangeCancel: () => told.add('cancel'),
                      ),
                    SetupButton(label: 'next', onTap: () => taps++),
                  ],
                );
              },
            ),
          ),
        );
        await turn(tester, 1);
      }

      testWidgets('takes the turns between two presses, then lets go', (
        tester,
      ) async {
        await openSlider(tester);
        await press(tester);
        // Two clicks before the next frame count as two.
        link
          ..turn(1)
          ..turn(1);
        await tester.pump();
        expect(value, closeTo(0.7, 0.001));
        await turn(tester, -1);
        expect(value, closeTo(0.6, 0.001));
        expect(told, isEmpty);
        await press(tester);
        expect(told, ['0.6']);
        await turn(tester, 1);
        expect(value, closeTo(0.6, 0.001));
        await press(tester);
        expect(taps, 1);
        verifyNever(() => control.encoderTurned(any()));
        await finish(tester);
      });

      testWidgets('stops at its ends', (tester) async {
        await openSlider(tester);
        await press(tester);
        await turn(tester, 9);
        expect(value, 1);
        await turn(tester, -1);
        expect(value, closeTo(0.9, 0.001));
        await finish(tester);
      });

      testWidgets('a touch elsewhere leaves it held, and the next press ends '
          'it', (tester) async {
        await openSlider(tester);
        await press(tester);
        await turn(tester, 1);
        await tester.tapAt(const Offset(5, 590));
        await tester.pump();
        await press(tester);
        expect(told, ['0.6']);
        await turn(tester, 1);
        await press(tester);
        expect(taps, 1);
        await finish(tester);
      });

      testWidgets('two presses with no turn change nothing', (tester) async {
        await openSlider(tester);
        await press(tester);
        await press(tester);
        expect(told, isEmpty);
        expect(value, 0.5);
        await finish(tester);
      });

      testWidgets('keeps the value when the focus leaves it', (tester) async {
        await openSlider(tester);
        await press(tester);
        await turn(tester, 1);
        FocusManager.instance.primaryFocus!.nextFocus();
        await tester.pump();
        expect(told, ['0.6']);
        await finish(tester);
      });

      testWidgets('turned off while held says cancel', (tester) async {
        await openSlider(tester);
        await press(tester);
        await turn(tester, 1);
        enabled.value = false;
        await tester.pump();
        await tester.pump();
        expect(told, ['cancel']);
        await finish(tester);
      });

      testWidgets('taken away while held says cancel', (tester) async {
        await openSlider(tester);
        await press(tester);
        await turn(tester, 1);
        shown.value = false;
        await tester.pump();
        expect(told, ['cancel']);
        await finish(tester);
      });

      testWidgets('set elsewhere before a turn, the turns start from there', (
        tester,
      ) async {
        await openSlider(tester);
        await press(tester);
        setValue(() => value = 0.2);
        await tester.pump();
        await turn(tester, 1);
        await press(tester);
        expect(told, ['0.3']);
        await finish(tester);
      });

      testWidgets('a drag or an arrow key takes it from the encoder, with '
          'steps of its own too', (tester) async {
        await openSlider(tester, steps: true, drags: true);
        await press(tester);
        await tester.drag(find.byType(SetupSliderTrack), const Offset(80, 0));
        await tester.pump();
        expect(told, ['0.5']);
        // The first click shows the mark the drag hid; the second moves it.
        await turn(tester, 2);
        await press(tester);
        expect(taps, 1);

        await turn(tester, -1);
        await press(tester);
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await turn(tester, 1);
        await press(tester);
        expect(taps, 2);
        expect(told, ['0.5', 'step 1']);
        await finish(tester);
      });

      testWidgets('a finger takes it from the encoder', (tester) async {
        await openSlider(tester);
        await press(tester);
        await turn(tester, 1);
        await tester.tap(find.byType(SetupSliderTrack));
        await tester.pump();
        expect(value, closeTo(0.5, 0.01));
        // Any tap says cancel first, for the drag it could have been.
        expect(told, ['cancel', '0.5']);
        await turn(tester, 2);
        await press(tester);
        expect(taps, 1);
        await finish(tester);
      });

      testWidgets('with steps of its own takes one for each click', (
        tester,
      ) async {
        await openSlider(tester, steps: true);
        await press(tester);
        await turn(tester, -2);
        await press(tester);
        expect(told, ['step -1', 'step -1']);
        expect(value, 0.5);
        await finish(tester);
      });
    });

    testWidgets('a slider: press drafts, turn adjusts, press commits', (
      tester,
    ) async {
      var value = 0.5;
      double? committed;
      await pump(tester);
      await openPage(
        tester,
        StatefulBuilder(
          builder: (context, setState) => Column(
            children: [
              LoopSlider(
                key: const Key('slider'),
                value: value,
                width: 400,
                semanticLabel: 'Level',
                keyboardStep: 0.1,
                onChanged: (next) => setState(() => value = next),
                onChangeEnd: (next) => committed = next,
              ),
              LoopFocusable(
                key: const Key('after'),
                onActivate: () {},
                child: const SizedBox(width: 40, height: 40),
              ),
            ],
          ),
        ),
      );
      await turn(tester, 1);
      expect(focused(tester, 'slider'), isTrue);

      await press(tester);
      await turn(tester, 2);
      expect(value, closeTo(0.7, 1e-9));
      // Still on the slider: the turn adjusted rather than moved focus.
      expect(focused(tester, 'slider'), isTrue);
      expect(committed, isNull);

      await press(tester);
      expect(committed, closeTo(0.7, 1e-9));

      // No draft: the next turn moves on.
      await turn(tester, 1);
      expect(focused(tester, 'after'), isTrue);
      expect(value, closeTo(0.7, 1e-9));
      await finish(tester);
    });
  });
}
