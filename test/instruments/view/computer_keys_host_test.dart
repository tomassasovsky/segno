import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:instrument_repository/instrument_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/appliance/appliance_host.dart';
import 'package:segno/instruments/application/instrument_settings.dart';
import 'package:segno/instruments/cubit/computer_keys_cubit.dart';
import 'package:segno/instruments/view/computer_keys_host.dart';

import '../helpers/instruments_harness.dart';
import '../helpers/instruments_rig.dart';

void main() {
  late InstrumentsRig rig;

  setUp(() async {
    rig = InstrumentsRig();
    await rig.start();
    await seedPenInstruments(rig);
  });

  tearDown(() => rig.dispose());

  Iterable<String> held() => rig.instruments.notes.keysDown;

  /// The app's shape: the host above the navigator, a page with a text
  /// field and a focused surface.
  /// With [outside], a focus stop sits outside the host, where focus goes
  /// when it leaves the app.
  Future<void> pumpHost(
    WidgetTester tester, {
    bool appliance = false,
    bool outside = false,
  }) => tester.pumpWidget(
    MultiRepositoryProvider(
      providers: [
        RepositoryProvider<InstrumentSettings?>.value(value: rig.settings),
        RepositoryProvider.value(value: ApplianceHost(isConsole: appliance)),
      ],
      child: MaterialApp(
        builder: (_, child) => Column(
          children: [
            if (outside)
              const Focus(child: SizedBox(key: Key('outside'), height: 1)),
            Expanded(child: ComputerKeysHost(child: child!)),
          ],
        ),
        home: const Scaffold(
          body: Column(
            children: [
              TextField(key: Key('field')),
              Focus(
                autofocus: true,
                child: SizedBox(key: Key('surface'), height: 40),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  testWidgets('a mapped key plays while held; a repeat plays nothing more', (
    tester,
  ) async {
    await pumpHost(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);
    expect(held(), ['A']);
    final voices = rig.engine.instrumentCalls.length;
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyA);
    expect(rig.engine.instrumentCalls.length, voices);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
    expect(held(), isEmpty);
    // A key no instrument maps plays nothing.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
    expect(held(), isEmpty);
  });

  testWidgets('a text field keeps its keys, but a key up always ends a note', (
    tester,
  ) async {
    await pumpHost(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyS);
    expect(held(), ['S']);
    await tester.tap(find.byKey(const Key('field')));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyD);
    expect(held(), ['S'], reason: 'typing plays nothing');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyS);
    expect(held(), isEmpty, reason: 'the note started before still ends');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyD);
  });

  testWidgets('a text field keeps the repeats of a mapped key', (tester) async {
    await pumpHost(tester);
    await tester.tap(find.byKey(const Key('field')));
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);
    expect(await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyA), isFalse);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
    expect(held(), isEmpty);
    // Off the field, a playing key's repeat is taken and plays nothing.
    Focus.of(tester.element(find.byKey(const Key('surface')))).requestFocus();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);
    expect(await tester.sendKeyRepeatEvent(LogicalKeyboardKey.keyA), isTrue);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyA);
  });

  testWidgets('a held modifier leaves the key to shortcuts', (tester) async {
    await pumpHost(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    expect(held(), isEmpty);
  });

  testWidgets('the window deactivating lets go of every key', (tester) async {
    await pumpHost(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyG);
    expect(held(), ['A', 'G']);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(held(), isEmpty);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });

  testWidgets('the app pausing lets go of every key', (tester) async {
    await pumpHost(tester);
    final cubit = tester
        .element(find.byKey(const Key('surface')))
        .read<ComputerKeysCubit>();
    tester.binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    // A key the dispatcher still holds as the app goes on to pause.
    cubit.keyDown('A');
    expect(held(), ['A']);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(held(), isEmpty);
    tester.binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });

  testWidgets('focus leaving the app lets go of every key', (tester) async {
    await pumpHost(tester, outside: true);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.keyA);
    expect(held(), ['A']);
    Focus.of(tester.element(find.byKey(const Key('outside')))).requestFocus();
    await tester.pump();
    expect(held(), isEmpty);
  });

  testWidgets('the host claims only keys of instruments whose keys are on', (
    tester,
  ) async {
    await pumpHost(tester);
    final cubit = tester
        .element(find.byKey(const Key('surface')))
        .read<ComputerKeysCubit>();
    expect(cubit.state.claims['A']!.name, 'Electric keys');
    expect(cubit.state.claims, hasLength(13));
    final id = rig.settings.confirmed.instruments.first.id;
    await tester.runAsync(
      () => rig.settings.setComputerKeys(id, const ComputerKeys()),
    );
    await tester.pump();
    expect(cubit.state.claims, isEmpty);
  });

  testWidgets('the appliance has no computer keys', (tester) async {
    await pumpHost(tester, appliance: true);
    expect(
      tester
          .element(find.byKey(const Key('surface')))
          .read<ComputerKeysCubit?>(),
      isNull,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    expect(held(), isEmpty);
  });
}
