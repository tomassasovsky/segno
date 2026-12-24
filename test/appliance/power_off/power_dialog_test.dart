import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:operation_guards/operation_guards.dart';
import 'package:segno/appliance/power_off/cubit/power_cubit.dart';
import 'package:segno/appliance/power_off/power_dialog.dart';
import 'package:segno/appliance/power_off/power_gate.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/storage/cubit/storage_cubit.dart';

import '../../helpers/helpers.dart';
import '../../helpers/open_power.dart';
import '../../helpers/test_log.dart';

const _named = PowerSnapshot(currentSessionName: 'friday-set');

const _unsaved = PowerSnapshot(currentSessionName: 'friday-set', unsaved: true);

/// The save row's sentence, as the switch reads it out; the text beside it is
/// checked to say the same.
String _saveLine(WidgetTester tester) {
  final shown = tester
      .widget<RichText>(
        find.descendant(
          of: find.byKey(const Key('power_save_line')),
          matching: find.byType(RichText),
        ),
      )
      .text
      .toPlainText();
  expect(_switch(tester).semanticLabel, shown);
  return shown;
}

SetupSwitch _switch(WidgetTester tester) =>
    tester.widget<SetupSwitch>(find.byKey(const Key('power_save_first')));

PowerCubit _cubit({List<String>? log, bool resetFails = false}) => PowerCubit(
  log: silentLog,
  stopTransport: () {},
  flush: ({required retry}) {},
  storage: PowerStorage(),
  guards: GuardRegistry(),
  pedalGoodbye: () {},
  pedalResume: () {},
  powerOff: () async {
    log?.add('powerOff');
    if (resetFails) throw StateError('helper');
  },
  reboot: () async {
    log?.add('reboot');
    if (resetFails) throw StateError('helper');
  },
  updateInstalling: () async => false,
  markHold: Duration.zero,
);

Future<void> _pump(
  WidgetTester tester,
  PowerCubit cubit, {
  PowerSnapshot snapshot = _named,
  Future<void> Function()? save,
  String? stagedUpdate,
  UpdateInstall? updateInstall,
  StorageCubit? storage,
}) {
  cubit.open(snapshot);
  _console(tester);
  return tester.pumpApp(
    MultiBlocProvider(
      providers: [
        BlocProvider.value(value: cubit),
        if (storage == null)
          BlocProvider(create: (_) => testStorageCubit())
        else
          BlocProvider.value(value: storage),
      ],
      child: Scaffold(
        body: PowerDialog(
          recording: _recording,
          snapshot: () => snapshot,
          save: save ?? () async {},
          stagedUpdate: () => stagedUpdate,
          updateInstall: () => updateInstall,
        ),
      ),
    ),
  );
}

/// The sheet is drawn for the console's 1920 x 1080 screen.
void _console(WidgetTester tester) {
  tester.view
    ..physicalSize = const Size(1920, 1080)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  // The panel is laid out for the app's own face, not the test font's wide
  // squares.
  setUpAll(loadScreenshotFonts);

  group(PowerDialog, () {
    testWidgets('refuse has exactly one action (Keep playing)', (tester) async {
      final cubit = _cubit();
      addTearDown(cubit.close);
      _console(tester);
      await _pump(
        tester,
        cubit,
        snapshot: const PowerSnapshot(takeInFlight: true),
      );

      expect(find.text('Stop the take first'), findsOneWidget);
      expect(find.byKey(const Key('power_keep_playing')), findsOneWidget);
      expect(find.byKey(const Key('power_restart')), findsNothing);
      expect(find.byKey(const Key('power_shut_down')), findsNothing);
      expect(
        tester
            .widget<SystemButton>(find.byKey(const Key('power_keep_playing')))
            .primary,
        isTrue,
      );
    });

    testWidgets('a transfer refuses with its own words and only Keep '
        'playing; a take wins when both are in flight', (tester) async {
      final cubit = _cubit();
      addTearDown(cubit.close);
      _console(tester);
      await _pump(
        tester,
        cubit,
        snapshot: const PowerSnapshot(transferInFlight: true),
      );

      expect(find.text('Wait for the transfer'), findsOneWidget);
      expect(find.text('Stop the take first'), findsNothing);
      expect(find.byKey(const Key('power_keep_playing')), findsOneWidget);
      expect(find.byKey(const Key('power_restart')), findsNothing);
      expect(find.byKey(const Key('power_shut_down')), findsNothing);

      cubit.dismiss();
      await tester.pumpAndSettle();
      await _pump(
        tester,
        cubit,
        snapshot: const PowerSnapshot(
          takeInFlight: true,
          transferInFlight: true,
        ),
      );
      expect(find.text('Stop the take first'), findsOneWidget);
      expect(find.text('Wait for the transfer'), findsNothing);
    });

    testWidgets('an update install refuses with its own words and only Keep '
        'playing; a take wins over it, and it wins over a transfer', (
      tester,
    ) async {
      final cubit = _cubit();
      addTearDown(cubit.close);
      _console(tester);
      await _pump(
        tester,
        cubit,
        snapshot: const PowerSnapshot(
          updateInFlight: true,
          transferInFlight: true,
        ),
      );

      expect(find.text('Wait for the update'), findsOneWidget);
      expect(
        find.text(
          'An update is still being downloaded or installed. Segno cannot '
          'restart or power off until it finishes.',
        ),
        findsOneWidget,
      );
      // Its version and progress are not known here (a USB install, or one
      // that an earlier run started).
      expect(find.textContaining('Installing Segno'), findsNothing);
      expect(find.text('Wait for the transfer'), findsNothing);
      expect(find.byKey(const Key('power_keep_playing')), findsOneWidget);
      expect(find.byKey(const Key('power_restart')), findsNothing);
      expect(find.byKey(const Key('power_shut_down')), findsNothing);

      cubit.dismiss();
      await tester.pumpAndSettle();
      await _pump(
        tester,
        cubit,
        snapshot: const PowerSnapshot(takeInFlight: true, updateInFlight: true),
      );
      expect(find.text('Stop the take first'), findsOneWidget);
      expect(find.text('Wait for the update'), findsNothing);
    });

    testWidgets('the update refusal shows a known install, and no other '
        'refusal does', (tester) async {
      final cubit = _cubit();
      addTearDown(cubit.close);
      const install = (version: '1.1.0', percent: 62);
      await _pump(
        tester,
        cubit,
        snapshot: const PowerSnapshot(updateInFlight: true),
        updateInstall: install,
      );
      expect(find.text('Installing Segno 1.1.0 · 62%'), findsOneWidget);

      cubit.dismiss();
      await _pump(
        tester,
        cubit,
        snapshot: const PowerSnapshot(takeInFlight: true, updateInFlight: true),
        updateInstall: install,
      );
      expect(find.text('Stop the take first'), findsOneWidget);
      expect(find.textContaining('Installing Segno'), findsNothing);
    });

    testWidgets('the refusal keeps its words until the host says the '
        'install ended', (tester) async {
      final cubit = _cubit();
      addTearDown(cubit.close);
      _console(tester);
      final changes = StreamController<Object?>();
      addTearDown(changes.close);
      var snapshot = const PowerSnapshot(updateInFlight: true);
      cubit.open(snapshot);
      await tester.pumpApp(
        BlocProvider.value(
          value: cubit,
          child: Scaffold(
            body: PowerDialog(
              recording: _recording,
              snapshot: () => snapshot,
              save: () async {},
              changes: [changes.stream],
            ),
          ),
        ),
      );
      expect(find.text('Wait for the update'), findsOneWidget);

      snapshot = const PowerSnapshot();
      changes.add(null);
      await tester.pump();

      expect(find.text('Wait for the update'), findsOneWidget);
      expect(find.text('Stop the take first'), findsNothing);
    });

    testWidgets('Power options: two equal tiles, Shut down filled and first '
        'in focus, the save switch on, and a cross', (tester) async {
      final cubit = _cubit();
      addTearDown(cubit.close);
      await _pump(tester, cubit, snapshot: _unsaved);
      await tester.pump();

      expect(find.text('Power'), findsOneWidget);
      expect(_saveLine(tester), 'Save friday-set first');
      expect(_switch(tester).on, isTrue);
      expect(find.byKey(const Key('power_close')), findsOneWidget);
      expect(find.byKey(const Key('power_note')), findsNothing);
      Rect rect(String key) => tester.getRect(find.byKey(Key(key)));
      final off = rect('power_shut_down');
      final restart = rect('power_restart');
      expect(off.size, restart.size);
      expect(off.top, restart.top);
      expect(restart.left - off.right, 20);
      expect(rect('power_close').right, restart.right);
      expect(rect('power_save_first').right, restart.right);
      expect(rect('power_save_line').left, off.left);
      expect(Focus.of(tester.element(find.text('Shut down'))).hasFocus, isTrue);
    });

    testWidgets('an unnamed session names the session it is saved as', (
      tester,
    ) async {
      final cubit = _cubit();
      addTearDown(cubit.close);
      await _pump(
        tester,
        cubit,
        snapshot: const PowerSnapshot(
          automaticName: 'New session 5',
          unsaved: true,
        ),
      );
      expect(_saveLine(tester), 'Save as New session 5 first');
    });

    testWidgets('a long name is cut, and leaves the switch in place', (
      tester,
    ) async {
      final cubit = _cubit();
      addTearDown(cubit.close);
      await _pump(
        tester,
        cubit,
        snapshot: PowerSnapshot(
          currentSessionName: 'friday ' * 20,
          unsaved: true,
        ),
      );
      expect(tester.takeException(), isNull);
      expect(
        tester.getRect(find.byKey(const Key('power_save_first'))).right,
        tester.getRect(find.byKey(const Key('power_restart'))).right,
      );
    });

    for (final (tile, title, answer, reset) in [
      (
        'power_shut_down',
        'Shut down without saving?',
        'Shut down without saving',
        'powerOff',
      ),
      (
        'power_restart',
        'Restart without saving?',
        'Restart without saving',
        'reboot',
      ),
    ]) {
      for (final (name, saved, lost) in [
        ('set', false, 'This session was never saved, and it will be lost.'),
        ('set', true, 'Changes to set since it was last saved are lost.'),
        (null, false, 'This session was never saved, and it will be lost.'),
      ]) {
        testWidgets('with the switch off: "$title" '
            '(${name ?? 'unnamed'}, saved: $saved)', (tester) async {
          final log = <String>[];
          final cubit = _cubit(log: log);
          addTearDown(cubit.close);
          await _pump(
            tester,
            cubit,
            snapshot: PowerSnapshot(
              currentSessionName: name,
              unsaved: true,
              savedBefore: saved,
            ),
            save: () async => log.add('save'),
            stagedUpdate: '1.1.0',
          );
          await tester.tap(find.byKey(const Key('power_save_first')));
          await tester.pump();
          expect(_switch(tester).on, isFalse);
          await tester.tap(find.byKey(Key(tile)));
          await tester.pump();

          expect(find.text(title), findsOneWidget);
          expect(find.text(lost), findsOneWidget);
          expect(find.text('This cannot be undone.'), findsOneWidget);
          expect(find.text(answer), findsOneWidget);
          expect(find.byKey(const Key('power_shut_down')), findsNothing);

          await tester.tap(find.byKey(const Key('power_discard_back')));
          await tester.pump();
          expect(_switch(tester).on, isFalse);
          expect(log, isEmpty);

          await tester.tap(find.byKey(Key(tile)));
          await tester.pump(PowerCubit.turnedHold);
          await tester.tap(find.byKey(const Key('power_discard_confirm')));
          await tester.pump();
          await tester.pump();
          expect(log, [reset]);
          expect(cubit.state.session, isNull);
        });
      }
    }

    testWidgets('no switch while nothing is unsaved', (tester) async {
      final cubit = _cubit();
      addTearDown(cubit.close);
      await _pump(tester, cubit);
      expect(find.byKey(const Key('power_save_first')), findsNothing);
      expect(find.text('Nothing to save'), findsOneWidget);
    });

    testWidgets('an empty unnamed session says nothing will be saved, and '
        'Restart reboots without saving', (tester) async {
      final log = <String>[];
      final cubit = _cubit(log: log);
      addTearDown(cubit.close);
      await _pump(
        tester,
        cubit,
        snapshot: const PowerSnapshot(sessionHasContent: false),
        save: () async => log.add('save'),
      );

      expect(find.text('Nothing to save'), findsOneWidget);
      expect(find.byKey(const Key('power_restart')), findsOneWidget);
      expect(find.byKey(const Key('power_shut_down')), findsOneWidget);

      await tester.tap(find.byKey(const Key('power_restart')));
      await tester.pump();
      await tester.pump();
      expect(log, ['reboot']);
      expect(cubit.state.phase, PowerPhase.goodbye);
    });

    testWidgets('the save row follows the rig while the panel is open, and '
        'the panel keeps its size through every state and question', (
      tester,
    ) async {
      final cubit = _cubit();
      addTearDown(cubit.close);
      _console(tester);
      final changes = StreamController<Object?>();
      addTearDown(changes.close);
      var reading = const PowerSnapshot(sessionHasContent: false);
      String? staged;
      cubit.open(reading);
      await tester.pumpApp(
        BlocProvider.value(
          value: cubit,
          child: Scaffold(
            body: Center(
              child: PowerDialog(
                recording: _recording,
                snapshot: () => reading,
                save: () async {},
                stagedUpdate: () => staged,
                changes: [changes.stream],
              ),
            ),
          ),
        ),
      );
      Rect panel() => tester.getRect(find.byKey(const Key('power_dialog')));
      Rect tile() => tester.getRect(find.byKey(const Key('power_restart')));
      Rect label() => tester.getRect(find.text('Restart'));
      final (panelAt, tileAt, labelAt) = (panel(), tile(), label());
      expect(panelAt.size, const Size(900, 524));
      expect(find.text('Nothing to save'), findsOneWidget);

      reading = const PowerSnapshot(unsaved: true);
      staged = '1.1.0';
      changes.add(null);
      await tester.pump();

      expect(find.text('Nothing to save'), findsNothing);
      expect(_saveLine(tester), 'Save as New session 1 first');
      expect(find.text('Installs Segno 1.1.0'), findsOneWidget);
      expect((panel(), tile(), label()), (panelAt, tileAt, labelAt));

      await tester.tap(find.byKey(const Key('power_save_first')));
      await tester.pumpAndSettle();
      expect(panel(), panelAt);
      await tester.tap(find.byKey(const Key('power_restart')));
      await tester.pumpAndSettle();
      expect(find.text('Restart without saving?'), findsOneWidget);
      expect(panel(), panelAt);
    });

    testWidgets('the cross returns the cubit to idle', (tester) async {
      final cubit = _cubit();
      addTearDown(cubit.close);
      await _pump(tester, cubit);
      await tester.tap(find.byKey(const Key('power_close')));
      await tester.pump();

      expect(cubit.state.phase, PowerPhase.idle);
    });

    testWidgets('Restart saves, then reboots', (tester) async {
      final log = <String>[];
      final cubit = _cubit(log: log);
      addTearDown(cubit.close);
      await _pump(tester, cubit, save: () async => log.add('save'));
      await tester.tap(find.byKey(const Key('power_restart')));
      await tester.pump();
      await tester.pump();

      expect(log, ['save', 'reboot']);
      expect(cubit.state.action, PowerAction.restart);
    });

    testWidgets('Shut down saves, then powers off', (tester) async {
      final log = <String>[];
      final cubit = _cubit(log: log);
      addTearDown(cubit.close);
      await _pump(tester, cubit, save: () async => log.add('save'));
      await tester.tap(find.byKey(const Key('power_shut_down')));
      await tester.pump();
      await tester.pump();

      expect(log, ['save', 'powerOff']);
    });

    testWidgets('save failure: Segno is staying on, with Stay on and Retry '
        'only', (tester) async {
      final log = <String>[];
      final cubit = _cubit(log: log);
      addTearDown(cubit.close);
      var fail = true;
      await _pump(
        tester,
        cubit,
        save: () async {
          log.add('save');
          if (fail) throw Exception('disk full');
        },
      );
      await tester.tap(find.byKey(const Key('power_shut_down')));
      await tester.pump();
      await tester.pump();

      expect(cubit.state.phase, PowerPhase.saveFailed);
      expect(find.text('Segno is staying on'), findsOneWidget);
      expect(find.byKey(const Key('power_stay_on')), findsOneWidget);
      expect(find.byKey(const Key('power_retry')), findsOneWidget);
      expect(find.byKey(const Key('power_shut_down')), findsNothing);
      expect(find.textContaining('anyway'), findsNothing);
      expect(log, ['save']);
      // The same sheet; Stay on is the action it is for (SysSaveFailed).
      expect(find.byKey(const Key('power_dialog')), findsOneWidget);
      expect(find.text('Your loops are still here.'), findsOneWidget);
      expect(
        tester
            .widget<SystemButton>(find.byKey(const Key('power_stay_on')))
            .primary,
        isTrue,
      );
      expect(
        tester
            .widget<SystemButton>(find.byKey(const Key('power_retry')))
            .primary,
        isFalse,
      );

      fail = false;
      await tester.tap(find.byKey(const Key('power_retry')));
      await tester.pump();
      await tester.pump();
      expect(log, ['save', 'save', 'powerOff']);
    });

    for (final (button, line, reset) in [
      ('power_restart', 'Segno could not restart.', 'reboot'),
      ('power_shut_down', 'Segno could not switch off.', 'powerOff'),
    ]) {
      testWidgets('a reset that fails: "$line", Retry and Stay on', (
        tester,
      ) async {
        final log = <String>[];
        final cubit = _cubit(log: log, resetFails: true);
        addTearDown(cubit.close);
        await _pump(tester, cubit, save: () async => log.add('save'));
        await tester.tap(find.byKey(Key(button)));
        await tester.pumpAndSettle();

        expect(find.text('Segno is staying on'), findsOneWidget);
        expect(find.text(line), findsOneWidget);
        expect(find.text('Your loops are still here.'), findsNothing);
        expect(log, ['save', reset]);

        await tester.tap(find.byKey(const Key('power_retry')));
        await tester.pumpAndSettle();
        expect(log, ['save', reset, reset]);

        await tester.tap(find.byKey(const Key('power_stay_on')));
        await tester.pumpAndSettle();
        expect(cubit.state.phase, PowerPhase.idle);
      });
    }

    testWidgets('a failed save says when Internal is nearly full, and only '
        'then', (tester) async {
      const body =
          'The session could not be saved, so nothing was switched off.';
      final storage = testStorageCubit(low: true);
      addTearDown(storage.close);
      final cubit = _cubit();
      addTearDown(cubit.close);
      await _pump(
        tester,
        cubit,
        save: () async => throw Exception('disk full'),
        storage: storage,
      );
      await tester.tap(find.byKey(const Key('power_shut_down')));
      await tester.pump();
      await tester.pump();
      expect(find.text(body), findsOneWidget);
      expect(find.textContaining('nearly full'), findsNothing);

      await storage.refresh();
      await tester.pump();
      await tester.pump();
      expect(
        find.text('$body Internal storage is nearly full.'),
        findsOneWidget,
      );
      expect(find.text('Your loops are still here.'), findsOneWidget);
    });

    testWidgets(
      'the panel is 900 wide, centred at 56% of the stage under the band',
      (tester) async {
        final cubit = _cubit();
        addTearDown(cubit.close);
        _console(tester);
        cubit.open(_named);
        await tester.pumpApp(
          MultiBlocProvider(
            providers: [
              BlocProvider.value(value: cubit),
              BlocProvider(create: (_) => testStorageCubit()),
            ],
            child: Builder(
              builder: (context) => TextButton(
                onPressed: () => unawaited(
                  showPowerDialog(
                    context,
                    recording: _recording,
                    snapshot: () => _named,
                    save: () async {},
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));

        final sheet = tester.getRect(find.byKey(const Key('power_dialog')));
        expect(sheet.width, 900);
        expect(sheet.center.dx, 960);
        expect(sheet.center.dy, closeTo((1080 - 112) * 0.56, 0.5));
      },
    );

    testWidgets('the refusals and staying on set their text at the left, '
        'under the title', (tester) async {
      Future<void> check(String title, List<String> lines) async {
        final left = tester.getRect(find.text(title)).left;
        for (final line in lines) {
          expect(tester.getRect(find.text(line)).left, left, reason: line);
          expect(
            tester.widget<Text>(find.text(line)).textAlign,
            anyOf(isNull, TextAlign.start),
          );
        }
      }

      final cubit = _cubit();
      addTearDown(cubit.close);
      await _pump(
        tester,
        cubit,
        snapshot: const PowerSnapshot(updateInFlight: true),
        updateInstall: (version: '1.1.0', percent: 62),
      );
      await check('Wait for the update', ['Installing Segno 1.1.0 · 62%']);
      cubit.dismiss();
      await _pump(tester, cubit, save: () async => throw Exception('full'));
      await tester.tap(find.byKey(const Key('power_shut_down')));
      await tester.pump();
      await tester.pump();
      await check('Segno is staying on', [
        'The session could not be saved, so nothing was switched off.',
        'Your loops are still here.',
      ]);
    });

    testWidgets('Stay on after a failed save returns to idle', (tester) async {
      final cubit = _cubit();
      addTearDown(cubit.close);
      _console(tester);
      await _pump(
        tester,
        cubit,
        save: () async => throw Exception('disk full'),
      );
      await tester.tap(find.byKey(const Key('power_restart')));
      await tester.pump();
      await tester.pump();
      await tester.tap(find.byKey(const Key('power_stay_on')));
      await tester.pump();

      expect(cubit.state.phase, PowerPhase.idle);
    });

    testWidgets('scrim pop leaves the cubit on options until host maps it', (
      tester,
    ) async {
      final cubit = _cubit();
      addTearDown(cubit.close);
      _console(tester);
      cubit.open(_named);
      await tester.pumpApp(
        MultiBlocProvider(
          providers: [
            BlocProvider.value(value: cubit),
            BlocProvider(create: (_) => testStorageCubit()),
          ],
          child: Builder(
            builder: (context) => TextButton(
              onPressed: () => unawaited(
                showPowerDialog(
                  context,
                  recording: _recording,
                  snapshot: () => _named,
                  save: () async {},
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('power_dialog')), findsOneWidget);

      await tester.tapAt(const Offset(4, 4));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('power_dialog')), findsNothing);
      expect(cubit.state.phase, PowerPhase.options);
    });
  });
}

final _recording = PowerRecording(finish: () async {}, deliver: (_) async {});
