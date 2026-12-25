import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart' show EngineResult;
import 'package:mocktail/mocktail.dart';
import 'package:segno/app/cubit/settings_recovery_cubit.dart';
import 'package:segno/app/mix_settings_coordinator.dart';
import 'package:segno/looper/application/settings_owner.dart';
import 'package:segno/looper/application/settings_owners.dart';
import 'package:segno/looper/model/owned_setting.dart';

import '../../helpers/test_log.dart';

class _MockOwner extends Mock implements SettingsOwner<Object, Object?>;

class _MockMix extends Mock implements MixSettingsCoordinator;

void main() {
  late _MockOwner owner;
  late _MockMix mix;
  late StreamController<SettingOutcome> ownerFailures;
  late StreamController<void> ownerRecovered;
  late StreamController<MixSettingsOutcome> mixFailures;
  late RecordingLog log;

  setUp(() {
    log = RecordingLog();
    owner = _MockOwner();
    mix = _MockMix();
    ownerFailures = StreamController.broadcast(sync: true);
    ownerRecovered = StreamController.broadcast(sync: true);
    mixFailures = StreamController.broadcast(sync: true);
    when(() => owner.key).thenReturn(OwnedSetting.clickVolume);
    when(() => owner.failures).thenAnswer((_) => ownerFailures.stream);
    when(() => owner.recovered).thenAnswer((_) => ownerRecovered.stream);
    when(() => owner.ready).thenReturn(false);
    when(() => mix.failures).thenAnswer((_) => mixFailures.stream);
    when(() => mix.stoppedForRecovery).thenReturn(false);
    when(() => mix.recoveryRequired).thenReturn(false);
  });

  tearDown(() async {
    await ownerFailures.close();
    await ownerRecovered.close();
    await mixFailures.close();
  });

  SettingsRecoveryCubit build() => SettingsRecoveryCubit(
    log: log.sink,
    owners: SettingsOwners([owner]),
    mix: mix,
  );

  group(SettingsRecoveryCubit, () {
    test('starts with nothing to say', () async {
      final cubit = build();
      expect(cubit.state, const SettingsRecoveryState());
      await cubit.close();
    });

    blocTest<SettingsRecoveryCubit, SettingsRecoveryState>(
      'an owed value is a recovery, a refusal says whether the owner is '
      'ready, and a replay is a recovery',
      build: build,
      act: (_) {
        ownerFailures.add(const SettingOutcome(SettingStatus.recoveryRequired));
        when(() => owner.ready).thenReturn(true);
        ownerFailures.add(const SettingOutcome(SettingStatus.rejected));
        ownerRecovered.add(null);
      },
      expect: () => const [
        SettingsRecoveryState(
          serial: 1,
          notice: OwnedRecoveryRequired(OwnedSetting.clickVolume),
        ),
        SettingsRecoveryState(
          serial: 2,
          notice: OwnedRefused(OwnedSetting.clickVolume, ready: true),
        ),
        SettingsRecoveryState(
          serial: 3,
          notice: OwnedRecovered(OwnedSetting.clickVolume),
        ),
      ],
      verify: (_) => expect(log.lines, [
        'E clickVolume: recoveryRequired ',
        'E clickVolume: rejected ',
      ]),
    );

    blocTest<SettingsRecoveryCubit, SettingsRecoveryState>(
      'a superseded change says nothing',
      build: build,
      act: (_) {
        ownerFailures.add(const SettingOutcome(SettingStatus.superseded));
        mixFailures.add(const MixSettingsOutcome(MixSettingsStatus.superseded));
      },
      expect: () => <SettingsRecoveryState>[],
      verify: (_) => expect(log.lines, isEmpty),
    );

    blocTest<SettingsRecoveryCubit, SettingsRecoveryState>(
      'the same refusal twice is said twice',
      build: build,
      act: (_) => ownerFailures
        ..add(const SettingOutcome(SettingStatus.rejected))
        ..add(const SettingOutcome(SettingStatus.rejected)),
      expect: () => const [
        SettingsRecoveryState(
          serial: 1,
          notice: OwnedRefused(OwnedSetting.clickVolume, ready: false),
        ),
        SettingsRecoveryState(
          serial: 2,
          notice: OwnedRefused(OwnedSetting.clickVolume, ready: false),
        ),
      ],
    );

    blocTest<SettingsRecoveryCubit, SettingsRecoveryState>(
      'the mix: a recovery says whether audio stopped, a refusal whether it '
      'was saved and whether a recovery stands',
      build: build,
      act: (_) {
        when(() => mix.stoppedForRecovery).thenReturn(true);
        mixFailures.add(
          const MixSettingsOutcome(MixSettingsStatus.recoveryRequired),
        );
        when(() => mix.recoveryRequired).thenReturn(true);
        mixFailures
          ..add(const MixSettingsOutcome(MixSettingsStatus.storageFailed))
          ..add(const MixSettingsOutcome(MixSettingsStatus.rejected));
      },
      expect: () => const [
        SettingsRecoveryState(
          serial: 1,
          notice: MixRecoveryRequired(stopped: true),
        ),
        SettingsRecoveryState(
          serial: 2,
          notice: MixRefused(notSaved: true, recoveryRequired: true),
        ),
        SettingsRecoveryState(
          serial: 3,
          notice: MixRefused(notSaved: false, recoveryRequired: true),
        ),
      ],
      verify: (_) => expect(log.lines, [
        'E Mix settings: recoveryRequired ',
        'E Mix settings: storageFailed ',
        'E Mix settings: rejected ',
      ]),
    );

    blocTest<SettingsRecoveryCubit, SettingsRecoveryState>(
      'the mix: a refusal says when its effects did not fit (SEG-256)',
      build: build,
      act: (_) => mixFailures.add(
        const MixSettingsOutcome(
          MixSettingsStatus.rejected,
          engineResult: EngineResult.capacity,
        ),
      ),
      expect: () => const [
        SettingsRecoveryState(
          serial: 1,
          notice: MixRefused(
            notSaved: false,
            recoveryRequired: false,
            overBudget: true,
          ),
        ),
      ],
    );

    blocTest<SettingsRecoveryCubit, SettingsRecoveryState>(
      'a Retry that leaves the owner ready reports it recovered',
      build: build,
      setUp: () => when(() => owner.recover()).thenAnswer((_) async {
        when(() => owner.ready).thenReturn(true);
        return const SettingOutcome(SettingStatus.applied);
      }),
      act: (cubit) async {
        cubit.retryOwned(OwnedSetting.clickVolume);
        await pumpEventQueue();
      },
      expect: () => const [
        SettingsRecoveryState(
          serial: 1,
          notice: OwnedRecovered(OwnedSetting.clickVolume),
        ),
      ],
    );

    blocTest<SettingsRecoveryCubit, SettingsRecoveryState>(
      'a Retry that still owes, or that another failure overtook, reports '
      'nothing more',
      build: build,
      setUp: () => when(() => owner.recover())
          .thenAnswer((_) async => const SettingOutcome(SettingStatus.applied)),
      act: (cubit) async {
        // Applied, but the owner is still not ready: a failure raised while
        // the attempt ran keeps the recovery.
        cubit
          ..retryOwned(OwnedSetting.clickVolume)
          // An owner this rig does not have is nothing to retry.
          ..retryOwned(OwnedSetting.fade);
        await pumpEventQueue();
      },
      expect: () => <SettingsRecoveryState>[],
    );

    blocTest<SettingsRecoveryCubit, SettingsRecoveryState>(
      'a mix Retry that ends the recovery reports it, one that does not '
      'reports nothing',
      build: build,
      setUp: () {
        var attempts = 0;
        when(() => mix.recover()).thenAnswer((_) async {
          attempts++;
          when(() => mix.recoveryRequired).thenReturn(attempts == 1);
          return const MixSettingsOutcome(MixSettingsStatus.applied);
        });
      },
      act: (cubit) async {
        cubit.retryMix();
        await pumpEventQueue();
        cubit.retryMix();
        await pumpEventQueue();
      },
      expect: () => const [
        SettingsRecoveryState(serial: 1, notice: MixRecovered()),
      ],
    );

    blocTest<SettingsRecoveryCubit, SettingsRecoveryState>(
      'an owner Retry that fails reports nothing, though the owner reads ready',
      build: build,
      setUp: () {
        when(() => owner.ready).thenReturn(true);
        when(
          () => owner.recover(),
        ).thenAnswer((_) async => const SettingOutcome(SettingStatus.rejected));
      },
      act: (cubit) async {
        cubit.retryOwned(OwnedSetting.clickVolume);
        await pumpEventQueue();
      },
      expect: () => <SettingsRecoveryState>[],
    );

    blocTest<SettingsRecoveryCubit, SettingsRecoveryState>(
      'a mix Retry that fails reports nothing, though no recovery stands',
      build: build,
      setUp: () => when(() => mix.recover()).thenAnswer(
        (_) async => const MixSettingsOutcome(MixSettingsStatus.storageFailed),
      ),
      act: (cubit) async {
        cubit.retryMix();
        await pumpEventQueue();
      },
      expect: () => <SettingsRecoveryState>[],
    );

    test('close stops following the owners and the mix', () async {
      await build().close();
      expect(ownerFailures.hasListener, isFalse);
      expect(ownerRecovered.hasListener, isFalse);
      expect(mixFailures.hasListener, isFalse);
    });
  });
}
