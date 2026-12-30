import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/looper/application/fx_edits.dart';
import 'package:segno/looper/cubit/fx_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_library_choice.dart';
import 'package:segno_engine/segno_engine.dart' as le;
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/helpers.dart';

/// An engine that takes no pedals on the track [refusedTrack].
class _PickyEngine extends FakeAudioEngine {
  int? refusedTrack;

  /// The audio callback takes nothing until [callback].
  void hold() {
    publishFxRecipes = false;
    commandsAreSettled = false;
  }

  /// Applies what waits, except what is for the track [dropped].
  void callback({int? dropped}) {
    for (final key in [...pendingFxRecipeRevisions.keys]) {
      final (owner, channel, lane) = key;
      if (channel == dropped) {
        pendingFxRecipeRevisions.remove(key);
      } else {
        publishFxRecipe(owner: owner, channel: channel, lane: lane);
      }
    }
    publishFxRecipes = true;
    commandsAreSettled = true;
  }

  int pedalsOn(int track) =>
      fxRecipes[(le.FxOwner.track, track, 0)]!.slots.length;

  @override
  le.EngineResult setFxRecipe({
    required le.FxOwner owner,
    required le.FxRecipe recipe,
    required int revision,
    int channel = 0,
    int lane = 0,
  }) => channel == refusedTrack
      ? le.EngineResult.invalid
      : super.setFxRecipe(
          owner: owner,
          recipe: recipe,
          revision: revision,
          channel: channel,
          lane: lane,
        );
}

void main() {
  const track = FxDestination.recordedTrack(0);
  const address = FxAddress(stage: FxStage.track);
  const other = FxAddress(stage: FxStage.track, index: 1);
  const reverb = FxSingleChoice(TrackEffectType.reverb);
  const delay = FxSingleChoice(TrackEffectType.delay);
  const applied = FxEditStatus.applied;
  const refused = FxEditStatus.refused;

  late _PickyEngine engine;
  late LooperRepository looper;
  late SettingsRepository settings;
  late FxChainPersistence persistence;
  late FxEdits edits;

  BuiltInEffect pedal(String slot, {bool on = true, FxRack? rack}) =>
      BuiltInEffect(
        type: TrackEffectType.filter,
        slotId: slot,
        enabled: on,
        rack: rack,
      );
  void put(List<TrackEffect> chain, {FxAddress at = address}) => expect(
    looper.setTrackEffects(channel: at.index, effects: chain),
    EngineResult.ok,
  );
  List<TrackEffect> chain([FxAddress at = address]) =>
      looper.trackEffects(at.index);
  List<Object?> kinds(List<TrackEffect> chain) => [
    for (final fx in chain) (fx as BuiltInEffect).type,
  ];
  // The pedals switched on by all that can hold one off.
  Set<String?> lit([FxAddress at = address]) => {
    if (looper.trackChainEnabled(at.index))
      for (final fx in chain(at))
        if (fx.effectiveEnabled) fx.slotId,
  };
  Future<List<TrackEffect>> saved() async =>
      decodeFxChain(await settings.loadTrackFxChain(0)).entries;
  FxCubit page() {
    final cubit = FxCubit(repository: looper, edits: edits, initial: track);
    addTearDown(cubit.close);
    return cubit;
  }

  setUp(() {
    engine = _PickyEngine();
    looper = LooperRepository(
      engine: engine,
      ticker: const Stream<void>.empty(),
    )..startEngine(const EngineConfig());
    settings = SettingsRepository(store: FakeKeyValueStore());
    persistence = FxChainPersistence(looper: looper);
    edits = FxEdits(
      looper: looper,
      settings: settings,
      persistence: persistence,
    );
    addTearDown(() async {
      await edits.close();
      await persistence.close();
      await looper.dispose();
    });
  });

  group('two owners of one chain', () {
    test(
      'both keep an edit made while the other waits for the engine',
      () async {
        put([pedal('a')]);
        final cubit = page();
        final results = await Future.wait([
          cubit.appendChoice(track, reverb),
          edits.appendChoice(track, delay),
          cubit.removeEntry(address, 'a'),
        ]);
        expect([
          for (final each in results) each.status,
        ], everyElement(applied));
        const both = [TrackEffectType.reverb, TrackEffectType.delay];
        expect(kinds(chain()), both);
        expect(kinds(await saved()), both);
      },
    );

    test('keep a knob one turns while the other changes the chain', () async {
      put([pedal('a')]);
      final adding = page().appendChoice(track, reverb);
      expect(edits.setParameter(address, 'a', 0, 0.25).status, applied);
      expect((await adding).status, applied);
      await persistence.flush();
      for (final each in [chain(), await saved()]) {
        expect((each.first as BuiltInEffect).params.first, 0.25);
        expect(each, hasLength(2));
      }
    });

    test('an edit by one ends the trial the other plays', () async {
      put([pedal('a')]);
      final cubit = page();
      await cubit.tryChoice(address, reverb, placement: FxPlacement.post);
      expect(cubit.state.trying, reverb);

      expect((await edits.appendChoice(track, delay)).status, applied);
      expect(cubit.state.trying, isNull);
      expect(cubit.state.trialSlots, isEmpty);
      expect(kinds(chain()), [TrackEffectType.filter, TrackEffectType.delay]);
    });

    test('an edit of another chain leaves the trial playing', () async {
      final cubit = page();
      await cubit.tryChoice(address, reverb, placement: FxPlacement.post);
      await edits.appendChoice(const FxDestination.recordedTrack(1), delay);
      expect(cubit.state.trying, reverb);
      expect(chain(), hasLength(1));
    });
  });

  test('a page that is gone changes nothing', () async {
    put([pedal('a')]);
    final cubit = page();
    await cubit.close();
    expect((await cubit.removeEntry(address, 'a')).status, FxEditStatus.stale);
    expect(
      cubit.setEffectEnabled(address, 'a', enabled: false).status,
      refused,
    );
    expect(cubit.setPedalOn(address, 'a', on: false).status, refused);
    expect(lit(), {'a'});
  });

  test(
    'every edit is refused during a session change, and lands after it',
    () async {
      put([pedal('a')]);
      persistence.reserveSessionLoad();
      expect((await edits.appendChoice(track, reverb)).status, refused);
      expect((await edits.removeEntry(address, 'a')).status, refused);
      expect((await edits.replaceBoard([address])).status, refused);
      expect(
        edits.addition(address, reverb, placement: FxPlacement.post),
        isNull,
      );
      for (final result in [
        edits.setEffectEnabled(address, 'a', enabled: false),
        edits.setGroupEnabled(address, 'a', enabled: false),
        edits.setChainEnabled(address, enabled: false),
        edits.setParameter(address, 'a', 0, 0.25),
      ]) {
        expect(result.status, refused);
      }
      expect(edits.setPedalOn(address, 'a', on: false).status, refused);
      expect(edits.setPedalOn(address, 'a', on: true).status, refused);
      expect(edits.setAllOn([address], on: false).status, refused);
      expect(chain(), [pedal('a')]);
      expect(lit(), {'a'});

      persistence.cancelSessionLoad();
      expect((await edits.replaceBoard([address])).status, applied);
    },
  );

  test('a trial still stops during a session change', () async {
    put([pedal('a')]);
    final cubit = page();
    await cubit.tryChoice(address, reverb, placement: FxPlacement.post);
    persistence.reserveSessionLoad();
    await cubit.stopTrial();
    expect(chain(), [pedal('a')]);
    persistence.cancelSessionLoad();
  });

  group('setPedalOn', () {
    const rack = FxRack(id: 'r', name: 'Clean', bypassed: true);

    test('lights the pedal asked for alone when its rack and the chain are '
        'off, and the way back restores all of it', () {
      final before = [
        pedal('a', rack: rack),
        pedal('b', on: false, rack: rack),
        pedal('c'),
        pedal('d', on: false),
      ];
      put(before);
      looper.setTrackChainEnabled(channel: 0, enabled: false);

      final result = edits.setPedalOn(address, 'b', on: true);
      expect(result.status, applied);
      expect(lit(), {'b'});

      for (final undo in result.back) {
        expect(undo().status, applied);
      }
      expect(chain(), before);
      expect(looper.trackChainEnabled(0), isFalse);
    });

    test('off takes one pedal out and leaves the others', () {
      put([pedal('a'), pedal('b')]);
      final result = edits.setPedalOn(address, 'a', on: false);
      expect(result.status, applied);
      expect(lit(), {'b'});
      result.back.single();
      expect(lit(), {'a', 'b'});
    });

    test('on for a pedal that plays already changes nothing', () {
      put([pedal('a')]);
      final result = edits.setPedalOn(address, 'a', on: true);
      expect(result.status, FxEditStatus.unchanged);
      expect(result.back, isEmpty);
    });

    test('of a pedal that is gone is refused', () {
      put([pedal('a')]);
      for (final on in [true, false]) {
        expect(edits.setPedalOn(address, 'gone', on: on).status, refused);
      }
    });
  });

  group('setAllOn', () {
    test('switches every chain, and the way back leaves one that was off '
        'already', () {
      put([pedal('a')]);
      put([pedal('b')], at: other);
      looper.setTrackChainEnabled(channel: 1, enabled: false);

      final result = edits.setAllOn([address, other], on: false);
      expect(result.status, applied);
      expect(lit(), isEmpty);
      result.back.single();
      expect(lit(), {'a'});
      expect(lit(other), isEmpty);
    });

    test('on brings back racks that keep every pedal dark', () {
      const rack = FxRack(id: 'r', name: 'Clean', bypassed: true);
      put([pedal('a', rack: rack), pedal('b', on: false, rack: rack)]);
      expect(edits.setAllOn([address], on: true).status, applied);
      expect(lit(), {'a'});
    });
  });

  group('a pedal carried to another chain', () {
    const there = FxDestination.recordedTrack(1);
    List<String?> slots(FxAddress at) => [
      for (final fx in chain(at)) fx.slotId,
    ];

    setUp(() {
      put([pedal('a'), pedal('b')]);
      put([pedal('c')], at: other);
    });

    test('is never in both, nor in neither while it is on its way', () async {
      final seen = <int>[];
      int pedals() => chain().length + chain(other).length;
      final states = looper.looperState.listen((_) => seen.add(pedals()));
      engine.hold();
      final carried = edits.carryEntry(track, 'a', there, at: 1);
      expect(slots(address), ['b']);
      expect(chain(other), hasLength(2));
      await pumpEventQueue();
      engine.callback();

      final result = await carried;
      await states.cancel();
      expect(result.status, applied);
      expect(slots(other), ['c', 'a']);
      expect(seen, everyElement(3));
      expect(engine.pedalsOn(0), 1);
      expect(engine.pedalsOn(1), 2);
    });

    test('fits on a rig that has no room for another one', () async {
      final cost = fxEntryCostNs(pedal('a'));
      while (looper.fxRoomNs >= cost) {
        put([for (var i = 0; i <= chain().length; i++) pedal('$i')]);
      }
      expect(looper.fxRoomNs, lessThan(cost));
      expect(
        (await edits.copyEntry(there, pedal('a'))).status,
        FxEditStatus.overBudget,
      );
      expect(
        (await edits.carryEntry(track, '0', there, at: 0)).status,
        applied,
      );
    });

    test('can be changed and moved on at once', () async {
      engine.hold();
      final carried = edits.carryEntry(track, 'a', there, at: 0);
      expect(edits.setPedalOn(other, 'a', on: false).status, applied);
      expect(edits.setParameter(other, 'a', 0, 0.25).status, applied);
      final back = edits.carryEntry(there, 'a', track, at: 1);
      await pumpEventQueue();
      engine.callback();

      expect((await carried).status, applied);
      expect((await back).status, applied);
      expect(slots(address), ['b', 'a']);
      expect(slots(other), ['c']);
      final moved = chain().last as BuiltInEffect;
      expect(moved.enabled, isFalse);
      expect(moved.params.first, 0.25);
    });

    test('has an id of its own where another has the same', () async {
      put([pedal('a')], at: other);
      await edits.carryEntry(track, 'a', there, at: 1);
      expect(slots(other).first, 'a');
      expect(slots(other).last, isNot('a'));
    });

    test('goes back in one step', () async {
      final result = await edits.carryEntry(track, 'a', there, at: 0);
      expect((await edits.restoreChains(result.changes)).status, applied);
      expect(chain(), [pedal('a'), pedal('b')]);
      expect(chain(other), [pedal('c')]);
    });

    test('stays when the other chain does not let it in', () async {
      engine.refusedTrack = 1;
      final result = await edits.carryEntry(track, 'a', there, at: 0);
      expect(result.status, refused);
      expect(result.changes, isEmpty);
      expect(slots(address), ['a', 'b']);
      expect(slots(other), ['c']);
    });

    test('has to go to another chain, to a place that is there', () async {
      for (final (to, at) in [(track, 0), (there, 2), (there, -1)]) {
        expect(
          (await edits.carryEntry(track, 'a', to, at: at)).status,
          refused,
        );
      }
      expect(slots(address), ['a', 'b']);
    });
  });

  group('an emptied board', () {
    test('takes every effect off, is saved, and can be put back', () async {
      put([pedal('a'), pedal('b')]);
      final result = await edits.replaceBoard([address]);
      expect(result.status, applied);
      expect(chain(), isEmpty);
      expect(await saved(), isEmpty);

      await edits.restoreChains(result.changes);
      expect(chain(), [pedal('a'), pedal('b')]);
    });

    test('keeps every chain when one of them is not let through', () async {
      put([pedal('a')]);
      put([pedal('b')], at: other);
      engine.refusedTrack = 1;
      expect((await edits.replaceBoard([address, other])).status, refused);
      expect(chain(), [pedal('a')]);
      expect(chain(other), [pedal('b')]);
    });

    test('is refused at once when nothing was written, also while the audio '
        'stands still', () async {
      engine.hold();
      put([pedal('a')]);
      expect(
        await edits
            .replaceBoard([address])
            .timeout(const Duration(seconds: 1))
            .then((result) => result.status),
        refused,
      );
      engine.callback();
      expect(chain(), [pedal('a')]);
    });

    test('comes back whole when the last edit of one chain is still on its '
        'way', () async {
      put([pedal('a')]);
      engine.hold();
      put([pedal('b')], at: other);
      final result = edits.replaceBoard([address, other]);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      engine.callback();

      expect((await result).status, refused);
      expect(chain(), [pedal('a')]);
      expect(chain(other), [pedal('b')]);
      expect(engine.pedalsOn(0), 1);
      expect(engine.pedalsOn(1), 1);
    });

    test('comes back with a knob turned meanwhile when the engine drops one '
        'chain', () async {
      put([pedal('a'), pedal('b')]);
      put([pedal('c')], at: other);
      engine.hold();
      final result = edits.restoreChains([
        (address: address, before: [pedal('a')], after: chain()),
        (address: other, before: const [], after: chain(other)),
      ]);
      expect(edits.setParameter(address, 'a', 0, 0.25).status, applied);
      engine.callback(dropped: 1);

      expect((await result).status, refused);
      expect([for (final fx in chain()) fx.slotId], ['a', 'b']);
      expect((chain().first as BuiltInEffect).params.first, 0.25);
      expect(chain(other), [pedal('c')]);
      expect(engine.pedalsOn(0), 2);
      expect(engine.pedalsOn(1), 1);
    });

    test('comes back when the audio opens again meanwhile', () async {
      put([pedal('a')]);
      put([pedal('b')], at: other);
      engine.hold();
      final result = edits.replaceBoard([address, other]);
      engine.callback(dropped: 1);
      looper.stopEngine();
      expect(looper.startEngine(const EngineConfig()), EngineResult.ok);

      expect((await result).status, FxEditStatus.stale);
      expect(chain(), [pedal('a')]);
      expect(chain(other), [pedal('b')]);
      expect(engine.pedalsOn(0), 1);
      expect(engine.pedalsOn(1), 1);
    });

    test('of a chain with nothing on it writes nothing', () async {
      expect(
        (await edits.replaceBoard([address])).status,
        FxEditStatus.unchanged,
      );
      expect(await settings.loadTrackFxChain(0), isNull);
    });
  });
}
