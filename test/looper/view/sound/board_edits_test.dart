import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/audio_setup/audio_setup.dart';
import 'package:segno/audio_setup/cubit/alias_rename_result.dart';
import 'package:segno/looper/application/fx_edits.dart';
import 'package:segno/looper/cubit/fx_cubit.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/tempo_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/sound_board.dart';
import 'package:segno/looper/view/edit_panel/fx_edit_flows.dart';
import 'package:segno/looper/view/sound/board/board_edits.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../../helpers/sound_harness.dart';

class _MockFx extends Mock implements FxCubit;

class _MockLooper extends Mock implements LooperBloc;

class _MockMonitors extends Mock implements MonitorCubit;

class _MockTempo extends Mock implements TempoCubit;

class _MockInputs extends Mock implements InputsCubit;

class _MockRepository extends Mock implements LooperRepository;

class _MockSettings extends Mock implements SettingsRepository;

/// The app's edits over the rig the looper shows, whose single switches the
/// mocked cubit answers.
class _Edits extends FxEdits {
  new(this._fx, LooperBloc looper, _MockRepository repository)
    : super(
        looper: repository,
        settings: _MockSettings(),
        persistence: FxChainPersistence(looper: repository),
      ) {
    LooperState rig() => looper.state;
    Track track(Invocation call) =>
        rig().tracks[call.positionalArguments.first as int];
    when(() => repository.state).thenAnswer((_) => rig());
    when(repository.allTrackChains).thenAnswer(
      (_) => {
        for (final track in rig().tracks)
          track.channel: const FxChainEnvelope(),
      },
    );
    when(() => repository.trackEffects(any()))
        .thenAnswer((call) => track(call).effects);
    when(() => repository.trackChainEnabled(any()))
        .thenAnswer((call) => track(call).chainEnabled);
    when(() => repository.fxChainHeld(any())).thenAnswer(
      (call) => rig().fxHeld.contains(call.positionalArguments.first),
    );
  }

  final _MockFx _fx;

  @override
  FxEditResult setEffectEnabled(
    FxAddress address,
    String slotId, {
    required bool enabled,
  }) => _fx.setEffectEnabled(address, slotId, enabled: enabled);

  @override
  FxEditResult setGroupEnabled(
    FxAddress address,
    String groupId, {
    required bool enabled,
  }) => _fx.setGroupEnabled(address, groupId, enabled: enabled);

  @override
  FxEditResult setChainEnabled(FxAddress address, {required bool enabled}) =>
      _fx.setChainEnabled(address, enabled: enabled);
}

void main() {
  late _MockFx fx;
  late _MockLooper looper;
  late _MockInputs inputs;
  late BoardEdits edits;
  late List<FxEditStatus> said;
  late List<FxEditAction> asked;
  const home = FxDestination(kind: FxDestinationKind.recordedTrack, index: 0);

  setUpAll(() {
    registerFallbackValue(MonitorThrough.off);
    registerFallbackValue(const <FxAddress>[]);
    registerFallbackValue(const FxAddress(stage: FxStage.track));
  });

  setUp(() {
    fx = _MockFx();
    looper = _MockLooper();
    inputs = _MockInputs();
    said = [];
    asked = [];
    final shared = _Edits(fx, looper, _MockRepository());
    when(() => fx.setPedalOn(any(), any(), on: any(named: 'on'))).thenAnswer(
      (call) => shared.setPedalOn(
        call.positionalArguments[0] as FxAddress,
        call.positionalArguments[1] as String,
        on: call.namedArguments[#on] as bool,
      ),
    );
    when(() => fx.setAllOn(any(), on: any(named: 'on'))).thenAnswer(
      (call) => shared.setAllOn(
        call.positionalArguments.single as Iterable<FxAddress>,
        on: call.namedArguments[#on] as bool,
      ),
    );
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

  void restores(FxEditStatus status) => when(
    () => fx.restoreChain(home.address!, any(), after: any(named: 'after')),
  ).thenAnswer((_) async => FxEditResult(status));

  test('a pedal moved to another chain goes back in one step', () async {
    const there = FxDestination(
      kind: FxDestinationKind.recordedTrack,
      index: 1,
    );
    final pedal = BuiltInEffect(type: TrackEffectType.delay, slotId: 'a');
    final changes = <FxChainChange>[
      (address: home.address!, before: [pedal], after: const []),
      (address: there.address!, before: const [], after: [pedal]),
    ];
    when(() => looper.state).thenReturn(const LooperState());
    when(
      () => fx.carryEntry(
        home,
        'a',
        there,
        at: 0,
        placement: any(named: 'placement'),
      ),
    ).thenAnswer((_) async => (status: FxEditStatus.applied, changes: changes));
    when(
      () => fx.restoreChains(changes),
    ).thenAnswer((_) async => (status: FxEditStatus.applied, changes: changes));

    expect(await edits.move(home, 'a', (destination: there, at: 0)), isTrue);
    await edits.undo();

    verify(() => fx.restoreChains(changes)).called(1);
    expect(edits.canUndo, isFalse);
    expect(said, [FxEditStatus.applied, FxEditStatus.applied]);
  });

  Future<void> remove() async {
    when(() => fx.removeEntry(home.address!, any())).thenAnswer(
      (_) async =>
          const FxEditResult(FxEditStatus.applied, before: [], after: []),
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

  group('a tap on a pedal of a rack that is off', () {
    const rack = FxRack(id: 'r', name: 'Clean', bypassed: true);
    const applied = FxEditResult(FxEditStatus.applied);
    BuiltInEffect pedal(String slot, {bool on = true}) => BuiltInEffect(
      type: TrackEffectType.delay,
      slotId: slot,
      enabled: on,
      rack: rack,
    );

    setUp(() {
      when(() => looper.state).thenReturn(
        LooperState(
          tracks: [
            Track(effects: [pedal('a'), pedal('b', on: false), pedal('c')]),
          ],
        ),
      );
      when(
        () => fx.setEffectEnabled(
          home.address!,
          any(),
          enabled: any(named: 'enabled'),
        ),
      ).thenReturn(applied);
    });

    test('lights it alone, and one undo puts all back', () async {
      when(
        () => fx.setGroupEnabled(
          home.address!,
          'r',
          enabled: any(named: 'enabled'),
        ),
      ).thenReturn(applied);
      edits.toggle(home, pedal('a'), shownOn: false);
      verifyInOrder([
        () => fx.setEffectEnabled(home.address!, 'c', enabled: false),
        () => fx.setGroupEnabled(home.address!, 'r', enabled: true),
      ]);
      await edits.undo();
      verifyInOrder([
        () => fx.setGroupEnabled(home.address!, 'r', enabled: false),
        () => fx.setEffectEnabled(home.address!, 'c', enabled: true),
      ]);
      expect(edits.canUndo, isFalse);
      verifyNever(
        () => fx.setEffectEnabled(
          home.address!,
          any(that: isNot('c')),
          enabled: any(named: 'enabled'),
        ),
      );
    });

    test('a second tap before the first is on show changes nothing', () {
      const same = FxEditResult(FxEditStatus.unchanged);
      when(() => fx.setEffectEnabled(home.address!, 'c', enabled: false))
          .thenReturn(same);
      when(() => fx.setGroupEnabled(home.address!, 'r', enabled: true))
          .thenReturn(same);
      edits.toggle(home, pedal('a'), shownOn: false);
      expect(edits.canUndo, isFalse);
      verifyNever(
        () => fx.setEffectEnabled(home.address!, any(), enabled: true),
      );
    });

    test('leaves the preset as it was when the pedal itself has no room', () {
      when(
        () => fx.setGroupEnabled(
          home.address!,
          'r',
          enabled: any(named: 'enabled'),
        ),
      ).thenReturn(applied);
      when(() => fx.setEffectEnabled(home.address!, 'b', enabled: true))
          .thenReturn(const FxEditResult(FxEditStatus.overBudget));
      edits.toggle(home, pedal('b', on: false), shownOn: false);
      verifyInOrder([
        () => fx.setGroupEnabled(home.address!, 'r', enabled: true),
        () => fx.setEffectEnabled(home.address!, 'b', enabled: true),
        () => fx.setGroupEnabled(home.address!, 'r', enabled: false),
        () => fx.setEffectEnabled(home.address!, 'c', enabled: true),
        () => fx.setEffectEnabled(home.address!, 'a', enabled: true),
      ]);
      expect(said.last, FxEditStatus.overBudget);
      expect(edits.canUndo, isFalse);
    });

    test('leaves every switch as it was when there is no room', () {
      when(() => fx.setGroupEnabled(home.address!, 'r', enabled: true))
          .thenReturn(const FxEditResult(FxEditStatus.overBudget));
      edits.toggle(home, pedal('b', on: false), shownOn: false);
      verifyInOrder([
        () => fx.setEffectEnabled(home.address!, 'a', enabled: false),
        () => fx.setEffectEnabled(home.address!, 'c', enabled: false),
        () => fx.setEffectEnabled(home.address!, 'c', enabled: true),
        () => fx.setEffectEnabled(home.address!, 'a', enabled: true),
      ]);
      verifyNever(
        () => fx.setEffectEnabled(
          home.address!,
          'b',
          enabled: any(named: 'enabled'),
        ),
      );
      expect(said.last, FxEditStatus.overBudget);
      expect(edits.canUndo, isFalse);
    });
  });

  group('a tap on a pedal of a chain that is off', () {
    const applied = FxEditResult(FxEditStatus.applied);
    BuiltInEffect pedal(String slot, {bool on = true}) =>
        BuiltInEffect(type: TrackEffectType.delay, slotId: slot, enabled: on);
    void chainSwitches(FxEditResult result) => when(
      () => fx.setChainEnabled(home.address!, enabled: any(named: 'enabled')),
    ).thenReturn(result);

    setUp(() {
      when(() => looper.state).thenReturn(
        LooperState(
          tracks: [
            Track(
              effects: [pedal('a'), pedal('b', on: false)],
              chainEnabled: false,
            ),
          ],
        ),
      );
      when(
        () => fx.setEffectEnabled(
          home.address!,
          any(),
          enabled: any(named: 'enabled'),
        ),
      ).thenReturn(applied);
    });

    test('lights it alone, and one undo puts all back', () async {
      chainSwitches(applied);
      edits.toggle(home, pedal('b', on: false), shownOn: false);
      verifyInOrder([
        () => fx.setEffectEnabled(home.address!, 'a', enabled: false),
        () => fx.setChainEnabled(home.address!, enabled: true),
        () => fx.setEffectEnabled(home.address!, 'b', enabled: true),
      ]);
      await edits.undo();
      verifyInOrder([
        () => fx.setEffectEnabled(home.address!, 'b', enabled: false),
        () => fx.setChainEnabled(home.address!, enabled: false),
        () => fx.setEffectEnabled(home.address!, 'a', enabled: true),
      ]);
      expect(edits.canUndo, isFalse);
    });

    test('leaves every switch as it was when there is no room', () {
      chainSwitches(const FxEditResult(FxEditStatus.overBudget));
      edits.toggle(home, pedal('b', on: false), shownOn: false);
      verifyInOrder([
        () => fx.setEffectEnabled(home.address!, 'a', enabled: false),
        () => fx.setEffectEnabled(home.address!, 'a', enabled: true),
      ]);
      expect(said.last, FxEditStatus.overBudget);
      expect(edits.canUndo, isFalse);
    });
  });

  group('a chain held off for room', () {
    const shared = FxDestination(
      kind: FxDestinationKind.recordedTrack,
      index: 1,
    );
    const off = FxRack(id: 'r', name: 'Clean', bypassed: true);
    final a = BuiltInEffect(type: TrackEffectType.delay, slotId: 'a');

    void comesOn(FxEditStatus status) =>
        when(() => fx.setChainEnabled(home.address!, enabled: true))
            .thenReturn(FxEditResult(status));

    setUp(() {
      when(() => looper.state).thenReturn(
        LooperState(
          tracks: [
            Track(effects: [a]),
            Track(channel: 1, effects: [a.inRack(off)]),
          ],
          fxHeld: {home.address!},
        ),
      );
    });

    test('that does not fit is refused with nothing written', () {
      comesOn(FxEditStatus.overBudget);
      edits.toggle(home, a, shownOn: false);
      expect(said, [FxEditStatus.overBudget]);
      expect(edits.canUndo, isFalse);
      verifyNever(
        () => fx.setEffectEnabled(any(), any(), enabled: any(named: 'enabled')),
      );
    });

    test('that comes back with nothing else changed leaves no step', () {
      comesOn(FxEditStatus.applied);
      edits.toggle(home, a, shownOn: false);
      expect(said, [FxEditStatus.applied]);
      expect(edits.canUndo, isFalse);
    });

    test('does not keep a preset beside it off', () {
      comesOn(FxEditStatus.overBudget);
      when(() => fx.setGroupEnabled(shared.address!, 'r', enabled: true))
          .thenReturn(const FxEditResult(FxEditStatus.applied));
      edits.allEffects([home, shared], on: true);
      expect(said, [FxEditStatus.overBudget, FxEditStatus.applied]);
      expect(edits.canUndo, isTrue);
    });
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
      when(
        () => fx.restoreChain(home.address!, any(), after: any(named: 'after')),
      ).thenAnswer((_) => restored.future);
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

  group('Monitor through track', () {
    setUp(
      () => when(() => looper.state).thenReturn(
        const LooperState(
          tracks: [Track(monitorThrough: MonitorThrough.recording)],
        ),
      ),
    );

    void answers(FxEditStatus status) =>
        when(() => fx.setMonitorThrough(0, any()))
            .thenAnswer((_) async => FxEditResult(status));

    test('a change is undone to what it was', () async {
      answers(FxEditStatus.applied);
      await edits.setMonitorThrough(0, MonitorThrough.armed);
      expect(edits.canUndo, isTrue);
      await edits.undo();
      verify(() => fx.setMonitorThrough(0, MonitorThrough.recording)).called(1);
      expect(edits.canUndo, isFalse);
    });

    test('one with no room is told beside the setting alone, until the '
        'player goes on', () async {
      answers(FxEditStatus.overBudget);
      await edits.setMonitorThrough(0, MonitorThrough.armed);
      expect(edits.throughRefused, 0);
      expect(said, isEmpty);
      expect(edits.canUndo, isFalse);
      edits.forgetRefusal();
      expect(edits.throughRefused, isNull);

      await edits.setMonitorThrough(0, MonitorThrough.armed);
      expect(edits.throughRefused, 0);
      edits.forget();
      expect(edits.throughRefused, isNull);

      await edits.setMonitorThrough(0, MonitorThrough.armed);
      expect(edits.throughRefused, 0);
      await remove();
      expect(edits.throughRefused, isNull);
    });

    test('one that was not saved is told and can be undone', () async {
      answers(FxEditStatus.unsaved);
      await edits.setMonitorThrough(0, MonitorThrough.armed);
      expect(said, [FxEditStatus.unsaved]);
      expect(edits.canUndo, isTrue);
    });
  });
}
