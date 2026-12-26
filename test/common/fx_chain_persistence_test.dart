import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/app/fx_chain_persistence.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/helpers.dart';

class _MockLooperRepository extends Mock implements LooperRepository;

/// A track's own chain, as every surface that can switch it saves it.
void main() {
  group('saveFxOwner, of a track', () {
    late _MockLooperRepository looper;
    late SettingsRepository settings;
    late FxChainPersistence projection;

    setUp(() {
      looper = _MockLooperRepository();
      when(() => looper.sessionRevision).thenReturn(0);
      when(() => looper.fxRecipesSettled).thenReturn(true);
      when(() => looper.fxReplayConfirmed)
          .thenAnswer((_) => const Stream.empty());
      projection = FxChainPersistence(looper: looper);
      settings = SettingsRepository(store: FakeKeyValueStore());
      when(() => looper.trackChainEnabled(any())).thenReturn(true);
      when(() => looper.trackEffects(any())).thenReturn(const <TrackEffect>[]);
    });

    test('writes the chain-enabled flag and entries as one envelope', () async {
      when(() => looper.trackChainEnabled(2)).thenReturn(false);
      when(() => looper.trackEffects(2))
          .thenReturn([BuiltInEffect(type: TrackEffectType.drive)]);

      await saveFxOwner(
        projection: projection,
        settings: settings,
        address: const FxAddress(stage: FxStage.track, index: 2),
      );

      final encoded = await settings.loadTrackFxChain(2);
      expect(encoded, isNotNull);
      final envelope = decodeFxChain(encoded);
      expect(envelope.chainEnabled, isFalse);
      expect(envelope.entries, hasLength(1));
    });

    test('round-trips an ENGAGED chain too (the flag is written either way, '
        'so a re-enable is not stored as "never touched")', () async {
      await saveFxOwner(
        projection: projection,
        settings: settings,
        address: const FxAddress(stage: FxStage.track),
      );

      final envelope = decodeFxChain(await settings.loadTrackFxChain(0));
      expect(envelope.chainEnabled, isTrue);
      expect(envelope.entries, isEmpty);
    });

    test(
      'writes per channel, never bleeding one track chain into another',
      () async {
        when(() => looper.trackChainEnabled(1)).thenReturn(false);

        await saveFxOwner(
          projection: projection,
          settings: settings,
          address: const FxAddress(stage: FxStage.track, index: 1),
        );

        expect(
          decodeFxChain(await settings.loadTrackFxChain(1)).chainEnabled,
          isFalse,
        );
        expect(await settings.loadTrackFxChain(0), isNull);
      },
    );
  });
}
