import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno/looper/application/playback_settings.dart';
import 'package:segno/looper/cubit/playback_options_cubit.dart';
import 'package:segno/looper/model/overdub_decay.dart';
import 'package:segno/looper/model/playback_options.dart';
import 'package:settings_repository/settings_repository.dart';

import '../../helpers/helpers.dart';
import '../../helpers/test_log.dart';

class _Store extends FakeKeyValueStore {
  Completer<void>? onceWrite;
  @override
  Future<void> setBool(String key, {required bool value}) async {
    if (key == 'looper.default_one_shot') await onceWrite?.future;
    await super.setBool(key, value: value);
  }
}

void main() {
  late _Store store;
  late LooperRepository repository;
  late PlaybackSettings owner;
  late PlaybackOptionsCubit cubit;

  setUp(() {
    store = _Store();
    repository = LooperRepository(engine: FakeAudioEngine());
    owner = PlaybackSettings(
      log: silentLog,
      repository: repository,
      settings: SettingsRepository(store: store),
    );
    cubit = PlaybackOptionsCubit(settings: owner);
  });
  tearDown(() async {
    await cubit.close();
    await owner.close();
    await repository.dispose();
  });

  blocTest<PlaybackOptionsCubit, PlaybackOptions>(
    'projects readiness and forwards explicit zero and false '
    'without inheritance',
    build: () => cubit,
    act: (cubit) async {
      expect(cubit.state.decaySnapshot, isNull);
      expect(cubit.state.oneShotSnapshot, isNull);
      await owner.load();
      await cubit.setOverdubDecay(40);
      await cubit.setDefaultOneShot(value: true);
      await cubit.setTrackOverdubDecay(channel: 0, percent: 0);
      await cubit.setTrackOneShot(channel: 0, oneShot: false);
      expect(cubit.state, same(owner.state));
      expect(cubit.state.decaySnapshot!.trackOverrides, {0: 0});
      expect(cubit.state.oneShotSnapshot!.trackOverrides, {0: false});
      expect(store.values['track_overdub_decay.0'], 0);
      expect(store.values['track_one_shot.0'], isFalse);
      await cubit.setTrackOverdubDecay(channel: 0, percent: null);
      await cubit.setTrackOneShot(channel: 0, oneShot: null);
      expect(cubit.state.decaySnapshot!.trackOverrides, isEmpty);
      expect(cubit.state.oneShotSnapshot!.trackOverrides, isEmpty);
    },
  );

  blocTest<PlaybackOptionsCubit, PlaybackOptions>(
    'closing and remounting a view leaves the accepted owner available',
    build: () => cubit,
    act: (cubit) async {
      await owner.load();
      await cubit.close();
      expect(
        (await owner.decayControl.setOverdubDecay(
          const DecayAddress.defaults(),
          35,
        )).isOk,
        isTrue,
      );
      final reopened = PlaybackOptionsCubit(settings: owner);
      expect(reopened.state, same(owner.state));
      expect(reopened.state.overdubDecay, 35);
      await reopened.setDefaultOneShot(value: true);
      expect(owner.oneShotControl.oneShotSnapshot!.defaultOneShot, isTrue);
      await reopened.close();
    },
  );

  blocTest<PlaybackOptionsCubit, PlaybackOptions>(
    'an admitted write finishes after its UI projection closes',
    build: () => cubit,
    act: (cubit) async {
      await owner.load();
      final gate = Completer<void>();
      store.onceWrite = gate;
      final pending = cubit.setDefaultOneShot(value: true);
      await pumpEventQueue();
      await cubit.close();
      final closedState = cubit.state;
      gate.complete();
      await pending;
      expect(cubit.state, same(closedState));
      expect(owner.oneShotControl.oneShotSnapshot!.defaultOneShot, isTrue);
      expect(store.values['looper.default_one_shot'], isTrue);
      expect((await owner.oneShotOwner.flush()).isOk, isTrue);
    },
  );

  test('Quantize saves a note and an amount per track, and a track goes back '
      'to the default (SEG-306)', () async {
    expect(cubit.state.loopQuantize, isNull);
    await owner.load();
    expect(cubit.state.loopQuantize!.defaultValue, LoopQuantize.off);
    expect(store.values.keys, isNot(contains('looper.default_loop_quantize')));

    const eighths = LoopQuantize(LoopQuantizeNote.eighth, amount: 65);
    await cubit.setLoopQuantize(value: eighths);
    await cubit.setLoopQuantize(value: LoopQuantize.off, channel: 3);
    expect(cubit.state.loopQuantize!.defaultValue, eighths);
    expect(cubit.state.loopQuantize!.effective(3), LoopQuantize.off);
    expect(repository.defaultLoopQuantize, eighths);
    expect(store.values['looper.default_loop_quantize'], eighths.code);
    expect(store.values['track_loop_quantize.3'], LoopQuantize.off.code);

    await cubit.setLoopQuantize(value: null, channel: 3);
    expect(cubit.state.loopQuantize!.trackOverrides, isEmpty);
    expect(cubit.state.loopQuantize!.effective(3), eighths);
    expect(store.values.keys, isNot(contains('track_loop_quantize.3')));

    // An amount no setting has changes nothing.
    await cubit.setLoopQuantize(
      value: const LoopQuantize(LoopQuantizeNote.eighth, amount: 120),
    );
    expect(cubit.state.loopQuantize!.defaultValue, eighths);
    expect(store.values['looper.default_loop_quantize'], eighths.code);
  });

  test('an unknown stored Quantize code waits for Retry, which clears it and '
      'keeps the rest (SEG-306)', () async {
    const eighths = LoopQuantize(LoopQuantizeNote.eighth);
    store.values['looper.default_loop_quantize'] = eighths.code;
    store.values['track_loop_quantize.5'] = 9100;
    await owner.load();
    expect(owner.loopQuantizeOwner.ready, isFalse);
    expect(cubit.state.loopQuantize, isNull);

    await owner.loopQuantizeOwner.recover();
    expect(cubit.state.loopQuantize!.defaultValue, eighths);
    expect(cubit.state.loopQuantize!.trackOverrides, isEmpty);
    expect(store.values.keys, isNot(contains('track_loop_quantize.5')));
  });
}
