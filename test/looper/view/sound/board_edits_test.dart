import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/audio_setup/audio_setup.dart';
import 'package:segno/audio_setup/cubit/alias_rename_result.dart';
import 'package:segno/looper/cubit/fx_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/sound_board.dart';
import 'package:segno/looper/view/edit_panel/fx_edit_flows.dart';
import 'package:segno/looper/view/sound/board/board_edits.dart';

import '../../../helpers/sound_harness.dart';

class _MockFx extends Mock implements FxCubit;

class _MockLooper extends Mock implements LooperBloc;

class _MockMonitors extends Mock implements MonitorCubit;

class _MockTempo extends Mock implements TempoCubit;

class _MockInputs extends Mock implements InputsCubit;

void main() {
  late _MockFx fx;
  late _MockInputs inputs;
  late _MockLooper looper;
  late BoardEdits edits;
  late List<FxEditStatus> said;
  late List<FxEditAction> asked;
  const home = FxDestination(kind: FxDestinationKind.recordedTrack, index: 0);

  setUp(() {
    fx = _MockFx();
    inputs = _MockInputs();
    looper = _MockLooper();
    said = [];
    asked = [];
    edits = BoardEdits(
      fx: fx,
      looper: looper,
      monitors: _MockMonitors(),
      tempo: _MockTempo(),
      backing: MockSoundBacking(),
      inputs: inputs,
      report: (result, action) {
        said.add(result.status);
        asked.add(action);
      },
    )..here = (spot: const ChainSpot(home), open: 0, shared: null);
    addTearDown(edits.dispose);
    when(() => inputs.state).thenReturn(const InputsState());
  });

  void restores(FxEditStatus status) =>
      when(() => fx.restoreChain(home.address!, any()))
          .thenAnswer((_) async => FxEditResult(status));

  Future<void> remove() async {
    when(() => fx.removeEntry(home.address!, any())).thenAnswer(
      (_) async => const FxEditResult(FxEditStatus.applied, before: []),
    );
    await edits.remove(home, 'a');
  }

  void renames(AliasRenameResult result) =>
      when(
        () => inputs.rename(
          0,
          any(),
          expectedLifetime: any(named: 'expectedLifetime'),
          onResult: any(named: 'onResult'),
        ),
      ).thenAnswer((call) async {
        (call.namedArguments[#onResult] as void Function(AliasRenameResult))(
          result,
        );
      });

  test('a change says what it asked for', () async {
    const none = FxEditResult(FxEditStatus.overBudget);
    when(() => fx.setEffectEnabled(home.address!, 'a', enabled: false))
        .thenReturn(const FxEditResult(FxEditStatus.applied));
    when(() => fx.setEffectEnabled(home.address!, 'a', enabled: true))
        .thenReturn(none);
    when(() => fx.setParameter(home.address!, 'a', 0, 1)).thenReturn(none);
    await remove();
    expect(asked.last, FxEditAction.add);
    edits
      ..toggle(
        home,
        BuiltInEffect(type: TrackEffectType.drive, slotId: 'a'),
        shownOn: true,
      )
      ..setParam(home, 'a', 0, 1);
    expect(asked.last, FxEditAction.setting);
    await edits.undo();
    expect(said.last, FxEditStatus.overBudget);
    expect(asked.last, FxEditAction.turnOn);
  });

  test('an undo with no room stays to be tried again', () async {
    await remove();
    restores(FxEditStatus.overBudget);
    await edits.undo();
    expect(said.last, FxEditStatus.overBudget);
    expect(edits.canUndo, isTrue);
    restores(FxEditStatus.applied);
    await edits.undo();
    expect(edits.canUndo, isFalse);
  });

  test('an input the interface lacks cannot be put back until it is there '
      'again', () async {
    LooperState rig(int inputs) => soundPedalRig(inputChannels: inputs);
    when(() => looper.state).thenReturn(rig(1));
    edits.setRecords(4, 1, on: false);
    await edits.undo();
    expect(said, [FxEditStatus.refused]);
    expect(edits.canUndo, isTrue);
    when(() => looper.state).thenReturn(rig(2));
    await edits.undo();
    expect(edits.canUndo, isFalse);
    verifyInOrder([
      () =>
          looper.add(const LooperRecordingInputChanged(4, 1, selected: false)),
      () => looper.add(const LooperRecordingInputChanged(4, 1, selected: true)),
    ]);
  });

  test('an undo refused twice makes way for the one before it', () async {
    await remove();
    restores(FxEditStatus.refused);
    await edits.undo();
    await edits.undo();
    expect(edits.canUndo, isFalse);
  });

  test(
    'an undo refused after the session changed does not come back',
    () async {
      await remove();
      final restored = Completer<FxEditResult>();
      when(() => fx.restoreChain(home.address!, any()))
          .thenAnswer((_) => restored.future);
      final undo = edits.undo();
      edits.forget();
      restored.complete(const FxEditResult(FxEditStatus.refused));
      await undo;
      expect(edits.canUndo, isFalse);
    },
  );

  test(
    'a name that was not saved is told and leaves nothing to undo',
    () async {
      renames(AliasRenameResult.storageFailed);
      expect(
        await edits.rename(0, 'Voice', lifetime: 0),
        AliasRenameResult.storageFailed,
      );
      await edits.plugged(0, 'Voice');
      expect(said, [FxEditStatus.refused]);
      expect(edits.canUndo, isFalse);
      renames(AliasRenameResult.applied);
      await edits.plugged(0, 'Voice');
      expect(edits.canUndo, isTrue);
    },
  );
}
