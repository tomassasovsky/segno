import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/looper/cubit/fx_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/view/edit_panel/fx_block_options.dart';

import '../../../helpers/helpers.dart';

class _MockFxCubit extends MockCubit<FxState> implements FxCubit;

class _MockControlCubit extends MockCubit<ControlState> implements ControlCubit;

const _destination = FxDestination.recordedTrack(0);
const _address = FxAddress(stage: FxStage.track);
const _rack = FxRack(id: 'r1', name: 'Ambient rack');
const _applied = FxEditResult(FxEditStatus.applied);

void main() {
  late FxCubit fx;
  late ControlCubit control;
  var closed = 0;

  setUpAll(() => registerFallbackValue(_address));

  setUp(() {
    fx = _MockFxCubit();
    control = _MockControlCubit();
    when(() => control.state).thenReturn(const ControlState());
    when(() => fx.removeEffect(any(), any())).thenAnswer((_) async => _applied);
    when(() => fx.removeRackModule(any(), any(), any()))
        .thenAnswer((_) async => _applied);
    when(() => fx.removeRack(any(), any())).thenAnswer((_) async => _applied);
    closed = 0;
  });

  Future<void> pump(
    WidgetTester tester,
    TrackEffect entry,
    List<TrackEffect> chain,
  ) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpApp(
      MultiBlocProvider(
        providers: [
          BlocProvider<FxCubit>.value(value: fx),
          BlocProvider<ControlCubit>.value(value: control),
        ],
        child: Material(
          child: Center(
            child: FxBlockOptions(
              destination: _destination,
              entry: entry,
              chain: chain,
              after: true,
              arrowTop: 40,
              onClose: () => closed++,
            ),
          ),
        ),
      ),
    );
  }

  BuiltInEffect effect(String slot, TrackEffectType type, {FxRack? rack}) =>
      BuiltInEffect(type: type, slotId: slot, rack: rack);

  testWidgets('a single effect offers Remove with its name, and removes it', (
    tester,
  ) async {
    final delay = effect('d', TrackEffectType.delay);
    await pump(tester, delay, [delay]);
    expect(find.text('Remove Delay'), findsOneWidget);
    expect(find.byKey(const Key('fx_option_remove_rack')), findsNothing);
    await tester.tap(find.byKey(const Key('fx_option_remove')));
    await tester.pump();
    verify(() => fx.removeEffect(_address, 'd')).called(1);
    expect(closed, 1);
  });

  for (final (placement, line) in const [
    (FxPlacement.pre, 'Recorded into loop'),
    (FxPlacement.post, 'Can ring after Stop'),
  ]) {
    testWidgets('Placement says what ${placement.name} does (SEG-290)', (
      tester,
    ) async {
      final delay = BuiltInEffect(
        type: TrackEffectType.delay,
        slotId: 'd',
        placement: placement,
      );
      await pump(tester, delay, [delay]);
      expect(
        find.descendant(
          of: find.byKey(const Key('fx_option_placement')),
          matching: find.text(line),
        ),
        findsOneWidget,
      );
    });
  }

  testWidgets('a module of a rack removes itself or the whole rack', (
    tester,
  ) async {
    final delay = effect('d', TrackEffectType.delay, rack: _rack);
    final reverb = effect('v', TrackEffectType.reverb, rack: _rack);
    await pump(tester, delay, [delay, reverb]);
    expect(find.text('Remove Delay'), findsOneWidget);
    expect(find.text('Remove Ambient rack'), findsOneWidget);
    await tester.tap(find.byKey(const Key('fx_option_remove')));
    await tester.pump();
    verify(() => fx.removeRackModule(_address, 'r1', 'd')).called(1);
    await tester.tap(find.byKey(const Key('fx_option_remove_rack')));
    await tester.pump();
    verify(() => fx.removeRack(_address, 'r1')).called(1);
  });

  testWidgets("a rack's last module goes only with its rack", (tester) async {
    final delay = effect('d', TrackEffectType.delay, rack: _rack);
    await pump(tester, delay, [delay]);
    expect(find.byKey(const Key('fx_option_remove')), findsNothing);
    expect(find.text('Remove Ambient rack'), findsOneWidget);
  });
}
