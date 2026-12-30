import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue/fx_catalogue.dart';
import 'package:local_storage_client/testing.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:segno/looper/application/fx_edits.dart';
import 'package:segno/looper/cubit/fx_cubit.dart';
import 'package:segno/looper/model/fx_destination.dart';
import 'package:segno/looper/model/fx_library_choice.dart';
import 'package:settings_repository/settings_repository.dart';

class _Repository extends Mock implements LooperRepository;

BuiltInEffect _effect(String id, {FxRack? rack}) =>
    BuiltInEffect(type: TrackEffectType.filter, slotId: id, rack: rack);

void main() {
  const track = FxDestination.recordedTrack(0);
  const address = FxAddress(stage: FxStage.track);
  const reverb = FxSingleChoice(TrackEffectType.reverb);
  const delay = FxSingleChoice(TrackEffectType.delay);
  const preset = FxPreset(
    family: "Ed's Rack",
    name: 'Acoustic Rhythm 1',
    id: 'ed53e7b8',
    type: 0,
    params: {'Compressor': 1, 'Delay': 0, 'Reverb': 1},
  );

  late _Repository repository;
  late SettingsRepository settings;
  late FxChainPersistence persistence;
  late FxCubit cubit;
  late List<TrackEffect> chain;
  late EngineResult settled;
  var session = 1;

  List<String?> ids() => [for (final fx in chain) fx.slotId];
  Future<List<String?>> saved() async => [
    for (final fx in decodeFxChain(await settings.loadTrackFxChain(0)).entries)
      fx.slotId,
  ];
  Future<FxEditResult> audition(FxLibraryChoice choice, {String? rackId}) =>
      cubit.tryChoice(
        address,
        choice,
        placement: FxPlacement.post,
        rackId: rackId,
      );

  setUpAll(() => registerFallbackValue(<FxAddress, List<TrackEffect>>{}));

  setUp(() {
    session = 1;
    settled = EngineResult.ok;
    repository = _Repository();
    chain = [_effect('first'), _effect('second')];
    when(() => repository.mixGeneration).thenReturn(1);
    when(() => repository.sessionRevision).thenAnswer((_) => session);
    when(() => repository.fxRoomNs).thenReturn(1 << 40);
    when(() => repository.fxGrowthNs(any())).thenReturn(0);
    when(() => repository.fxRecipesSettled).thenReturn(true);
    when(() => repository.fxReplayConfirmed)
        .thenAnswer((_) => const Stream.empty());
    when(() => repository.state)
        .thenReturn(const LooperState(tracks: [Track()]));
    when(() => repository.trackEffects(0)).thenAnswer((_) => chain);
    when(() => repository.trackChainEnabled(0)).thenReturn(true);
    when(
      () => repository.setTrackEffects(
        channel: 0,
        effects: any(named: 'effects'),
      ),
    ).thenAnswer((call) {
      chain = call.namedArguments[#effects]! as List<TrackEffect>;
      return EngineResult.ok;
    });
    when(
      () => repository.settleFxRecipes(
        waitForCallback: true,
        cancelled: any(named: 'cancelled'),
      ),
    ).thenAnswer((_) async => settled);
    settings = SettingsRepository(store: FakeKeyValueStore());
    persistence = FxChainPersistence(looper: repository);
    cubit = FxCubit(
      repository: repository,
      edits: FxEdits(
        looper: repository,
        settings: settings,
        persistence: persistence,
      ),
      initial: track,
    );
    addTearDown(() async {
      await cubit.close();
      await persistence.close();
    });
  });

  test('a trial plays after the chain, and Stop restores it', () async {
    expect((await audition(reverb)).status, FxEditStatus.applied);
    expect(chain, hasLength(3));
    expect(cubit.state.trying, reverb);

    expect((await cubit.stopTrial()).status, FxEditStatus.applied);
    expect(ids(), ['first', 'second']);
    expect(cubit.state.trying, isNull);
  });

  test('Stop restores the chain when its room was used meanwhile', () async {
    await audition(reverb);
    when(() => repository.fxRoomNs).thenReturn(-1);
    when(() => repository.fxGrowthNs(any())).thenAnswer(
      (call) =>
          (call.positionalArguments.first as Map<FxAddress, List<TrackEffect>>)
                  .values
                  .single
                  .length ==
              2
          ? 100
          : 0,
    );

    expect((await cubit.stopTrial()).status, FxEditStatus.applied);
    expect(ids(), ['first', 'second']);
  });

  test('a save during a trial writes the chain without it', () async {
    await audition(reverb);
    await persistence.saveConfirmed(address, settings);

    expect(chain, hasLength(3));
    expect(await saved(), ['first', 'second']);
    expect(
      persistence.project(address, FxChainEnvelope(entries: chain)).entries,
      hasLength(2),
    );
  });

  test('another trial takes the place of the first', () async {
    await audition(reverb);
    await audition(delay);

    expect(chain, hasLength(3));
    expect((chain.last as BuiltInEffect).type, TrackEffectType.delay);
    expect(cubit.state.trying, delay);
    expect(persistence.trialsAt(address), hasLength(1));
  });

  test(
    'a Stop that lands after a newer trial leaves that one marked',
    () async {
      await audition(reverb);
      final stopped = cubit.stopTrial();
      final next = audition(delay);
      await Future.wait([stopped, next]);

      expect(cubit.state.trying, delay);
      await persistence.saveConfirmed(address, settings);
      expect(await saved(), ['first', 'second']);
      await cubit.stopTrial();
      expect(ids(), ['first', 'second']);
    },
  );

  test('adding the tested choice keeps it playing, with no new write to the '
      'engine', () async {
    final trial = await audition(reverb);
    clearInteractions(repository);
    final added = await cubit.appendChoice(track, reverb);

    expect(added.status, FxEditStatus.applied);
    expect(added.groupId, trial.groupId);
    verifyNever(
      () => repository.setTrackEffects(
        channel: 0,
        effects: any(named: 'effects'),
      ),
    );
    expect(cubit.state.trying, isNull);
    expect(await saved(), ids());
    await cubit.stopTrial();
    expect(chain, hasLength(3));
  });

  test('adding another choice drops the trial in the same write', () async {
    await audition(reverb);
    await cubit.appendChoice(track, delay);

    expect(chain, hasLength(3));
    expect((chain.last as BuiltInEffect).type, TrackEffectType.delay);
    expect(cubit.state.trying, isNull);
    expect(await saved(), ids());
  });

  test('a factory rack already there is stood in for, then comes back in its '
      'place', () async {
    const choice = FxRackChoice(preset);
    await cubit.appendChoice(track, choice);
    chain = [...chain, _effect('last')];
    final before = chain;

    await audition(choice);
    expect(chain, hasLength(before.length));
    expect(ids(), isNot([for (final fx in before) fx.slotId]));
    expect(chain.last.slotId, 'last');

    await cubit.stopTrial();
    expect(chain, before);
  });

  test('a change to the chain during a trial stays when it ends', () async {
    await audition(reverb);
    chain = [
      (chain.first as BuiltInEffect).copyWith(enabled: false),
      ...chain.skip(1),
    ];
    await cubit.stopTrial();

    expect(ids(), ['first', 'second']);
    expect(chain.first.enabled, isFalse);
  });

  test('inside a rack it plays among its modules and leaves them in their '
      'order and channels', () async {
    const rack = FxRack(id: 'R', name: 'Mine', art: 'guitar');
    chain = fxSetGroupChannels(
      [_effect('a', rack: rack), _effect('b', rack: rack), _effect('after')],
      0,
      2,
      const FxChannels(level: 0.5),
    );
    final before = chain;
    await audition(reverb, rackId: 'R');
    expect(fxChainGroups(chain).first.length, 3);

    await cubit.stopTrial();
    expect(chain, before);
  });

  test('a refused trial changes nothing and is not marked', () async {
    when(
      () => repository.setTrackEffects(
        channel: 0,
        effects: any(named: 'effects'),
      ),
    ).thenReturn(EngineResult.invalid);

    expect((await audition(reverb)).status, FxEditStatus.refused);
    expect(cubit.state.trying, isNull);
    expect(persistence.trialsAt(address), isEmpty);
  });

  test('a trial the engine has not confirmed is still kept out of saves and '
      'still stops', () async {
    settled = EngineResult.invalid;
    expect((await audition(reverb)).status, FxEditStatus.refused);
    expect(
      persistence.project(address, FxChainEnvelope(entries: chain)).entries,
      hasLength(2),
    );
    settled = EngineResult.ok;
    await cubit.stopTrial();
    expect(ids(), ['first', 'second']);
  });

  test('leaving Effects ends the trial', () async {
    await audition(reverb);
    await cubit.close();
    await pumpEventQueue();
    expect(ids(), ['first', 'second']);
  });

  test('a loaded session forgets the trial of the one before', () async {
    await audition(reverb);
    session = 2;
    chain = [_effect('other')];
    expect(persistence.trialsAt(address), isEmpty);
    await cubit.stopTrial();
    expect(ids(), ['other']);
  });
}
