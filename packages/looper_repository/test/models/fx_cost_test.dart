import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue/fx_catalogue.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart'
    show FxDraining, FxOwner, MockAudioEngine;

BuiltInEffect _fx(TrackEffectType type) => BuiltInEffect(type: type);

int _cost(TrackEffectType type) => fxEntryCostNs(_fx(type));

void main() {
  group('the effects budget', () {
    test('every table has a figure for every setting and every kind', () {
      final n = kFxCostSettings.length;
      expect(n, 8);
      // Every kind has one figure, or one per setting, or PSOLA's.
      expect({
        ...kFxKindCostNs.keys,
        ...kFxSettingCostNs.keys,
        TrackEffectType.smartTune,
        TrackEffectType.eq,
      }, unorderedEquals(TrackEffectType.values));
      expect(kFxKindCostNs.keys, isNot(contains(TrackEffectType.eq)));
      expect(kFxSettingCostNs.keys, isNot(contains(TrackEffectType.eq)));
      expect(kFxEqCostNs, hasLength(n));
      expect(
        kFxKindCostNs.keys.toSet().intersection(kFxSettingCostNs.keys.toSet()),
        isEmpty,
      );
      for (final MapEntry(key: type, value: ns) in kFxSettingCostNs.entries) {
        expect(ns, hasLength(n), reason: type.name);
      }
      expect(kFxPsolaCostNs, hasLength(n));
      expect(kFxBaseUs, hasLength(n));
    });

    test('every kind charges above nothing at every setting', () {
      // A kind added without one would cost nothing and never be refused.
      for (final (:rate, :period) in kFxCostSettings) {
        for (final type in TrackEffectType.values) {
          final ns = fxEntryCostNs(_fx(type), period: period, sampleRate: rate);
          if (type == TrackEffectType.none) {
            expect(ns, 0);
          } else {
            expect(ns, greaterThan(0), reason: '${type.name} $rate/$period');
          }
        }
      }
    });

    test('a device is charged at its own setting, not the worst of eight', () {
      int at(int rate, int period) {
        final s = kFxCostSettings[fxCostSetting(rate, period)];
        return s.rate * 1000 + s.period;
      }

      expect(at(48000, 32), 48000032);
      expect(at(44100, 64), 44100064);
      expect(at(96000, 32), 96000032);
      // A longer block costs no more a frame than 64 frames do.
      expect(at(48000, 128), 48000064);
      expect(at(96000, 512), 96000064);
      // A rate between two measured ones takes the nearer on its side of
      // 88.2 kHz, where the oversampled kinds change how much they run.
      expect(at(50000, 32), 48000032);
      expect(at(72000, 32), 48000032);
      expect(at(88200, 32), 88200032);
      expect(at(192000, 64), 96000064);
      // No rate reported: the bench's.
      expect(at(0, 0), 96000064);
      final overdrive = _fx(TrackEffectType.overdrive);
      final i = fxCostSetting(48000, 32);
      expect(
        fxEntryCostNs(overdrive, period: 32, sampleRate: 48000),
        kFxSettingCostNs[TrackEffectType.overdrive]![i],
      );
      // A kind whose work is the same a frame everywhere charges the same.
      final delay = _fx(TrackEffectType.delay);
      for (final (:rate, :period) in kFxCostSettings) {
        expect(
          fxEntryCostNs(delay, period: period, sampleRate: rate),
          kFxKindCostNs[TrackEffectType.delay],
        );
      }
    });

    test('an entry charges its kind, on or off; PSOLA its own', () {
      final i = fxCostSetting(48000, 32);
      final octaver = _fx(TrackEffectType.octaver);
      int at4832(TrackEffect fx) =>
          fxEntryCostNs(fx, period: 32, sampleRate: 48000);
      expect(at4832(octaver), kFxSettingCostNs[TrackEffectType.octaver]![i]);
      expect(at4832(octaver.copyWith(enabled: false)), at4832(octaver));
      // PSOLA, in the octaver or the Smart Tune.
      final psola = octaver.copyWith(params: [...octaver.params]..[3] = 1);
      expect(at4832(psola), kFxPsolaCostNs[i]);
      expect(at4832(_fx(TrackEffectType.smartTune)), kFxPsolaCostNs[i]);
      expect(
        fxEntryCostNs(
          const PluginEffect(
            ref: PluginRef(format: PluginFormat.vst3, id: 'x'),
          ),
        ),
        0,
      );
    });

    test('a kind on the hop at 44.1 kHz / 64 charges two quarters a block', () {
      for (final type in [
        TrackEffectType.octaver,
        TrackEffectType.whammy,
        TrackEffectType.dualOctaver,
      ]) {
        expect(
          fxEntryCostNs(_fx(type), sampleRate: 44100),
          greaterThanOrEqualTo(
            fxEntryCostNs(_fx(type), period: 32, sampleRate: 44100),
          ),
          reason: type.name,
        );
      }
    });

    test('a kind on the hop costs most a frame at 44.1 kHz', () {
      // Its frame's slots (#1755) fall two to a 32-frame block at 48 kHz,
      // one at 96 kHz, and up to three at 44.1 kHz.
      for (final type in [
        TrackEffectType.octaver,
        TrackEffectType.whammy,
        TrackEffectType.dualOctaver,
      ]) {
        for (final rate in [48000, 88200, 96000]) {
          expect(
            fxEntryCostNs(_fx(type), period: 32, sampleRate: 44100),
            greaterThan(fxEntryCostNs(_fx(type), period: 32, sampleRate: rate)),
            reason: '${type.name} $rate',
          );
        }
      }
    });

    test('an oversampled kind costs less a frame at 88.2 kHz and up', () {
      // It runs fewer times over there (#1547).
      for (final type in [
        TrackEffectType.overdrive,
        TrackEffectType.distortion,
      ]) {
        for (final period in [32, 64]) {
          expect(
            fxEntryCostNs(_fx(type), period: period),
            lessThan(
              fxEntryCostNs(_fx(type), period: period, sampleRate: 48000),
            ),
            reason: '${type.name} $period',
          );
        }
      }
    });

    test('outside the measured settings a charge only grows', () {
      final octaver = _fx(TrackEffectType.octaver);
      final delay = _fx(TrackEffectType.delay);
      // A 16-frame block still takes a hop quarter, and a block's own work.
      expect(
        fxEntryCostNs(octaver, period: 16, sampleRate: 48000),
        2 * fxEntryCostNs(octaver, period: 32, sampleRate: 48000),
      );
      expect(
        fxEntryCostNs(delay, period: 16),
        2 * fxEntryCostNs(delay, period: 32),
      );
      // Under 44.1 kHz the 48 kHz kernel runs more samples a frame.
      expect(
        fxEntryCostNs(octaver, sampleRate: 22050),
        2 * fxEntryCostNs(octaver, sampleRate: 44100),
      );
      expect(
        fxEntryCostNs(delay, sampleRate: 22050),
        fxEntryCostNs(delay, sampleRate: 44100),
      );
      // Between 32 and 64 frames, the 32-frame figure, the larger.
      expect(
        fxEntryCostNs(octaver, period: 48, sampleRate: 48000),
        fxEntryCostNs(octaver, period: 32, sampleRate: 48000),
      );
    });

    test("the budget is the share of a frame less the engine's own cost and "
        'the time set aside for notes (SEG-341)', () {
      final i32 = fxCostSetting(48000, 32);
      final i64 = fxCostSetting(48000, 64);
      expect(fxBaseNs(48000, period: 32), (kFxBaseUs[i32] * 1000 / 32).ceil());
      expect(fxBaseNs(48000), (kFxBaseUs[i64] * 1000 / 64).ceil());
      // Between the two, the line through them: 48 frames take the base's
      // fixed part over fewer frames than 64 do.
      final perFrame = (kFxBaseUs[i64] - kFxBaseUs[i32]) / 32;
      final fixed = kFxBaseUs[i32] - 32 * perFrame;
      expect(
        fxBaseNs(48000, period: 48),
        ((fixed + 48 * perFrame) * 1000 / 48).ceil(),
      );
      expect(fxBaseNs(48000, period: 48), greaterThan(fxBaseNs(48000)));
      // Per frame of a 64-frame block from 64 frames up.
      expect(fxBaseNs(96000, period: 256), fxBaseNs(96000));
      expect(
        fxBudgetNs(48000, period: 32),
        (kFxBudgetShare * 1e9 / 48000).floor() -
            fxBaseNs(48000, period: 32) -
            // 40 us of 32 frames, times the callback's factor.
            1250 * kFxSerialFactor,
      );
      // One instance of the heaviest kind fits with room to spare.
      for (final (:rate, :period) in kFxCostSettings) {
        final heaviest = TrackEffectType.values
            .map((t) => fxEntryCostNs(_fx(t), period: period, sampleRate: rate))
            .reduce((a, b) => a > b ? a : b);
        expect(heaviest, lessThan(fxBudgetNs(rate, period: period)));
      }
    });

    group('the time for notes (SEG-341)', () {
      int us(int nsPerFrame) => (nsPerFrame * 32 / 1000).round();

      test('is what the effects leave, over the callback factor', () {
        expect(us(notesRoomNs(0, sampleRate: 48000, period: 32)), 187);
        final budget = fxBudgetNs(48000, period: 32);
        final half = notesRoomNs(budget ~/ 2, sampleRate: 48000, period: 32);
        expect(us(half), 114);
      });

      test('is 40 us of a 667 us block at the limit and over it', () {
        final budget = fxBudgetNs(48000, period: 32);
        for (final load in [budget, budget + 1, 3 * budget]) {
          expect(
            notesRoomNs(load, sampleRate: 48000, period: 32),
            1250,
            reason: '$load',
          );
        }
      });

      test('is the same share of every block', () {
        for (final (:rate, :period) in kFxCostSettings) {
          final reserve = notesRoomNs(
            fxBudgetNs(rate, period: period),
            sampleRate: rate,
            period: period,
          );
          expect(reserve * rate / 1e9, closeTo(0.06, 0.0001));
        }
      });
    });
  });

  group('the EQ charges the sections that can run (SEG-129)', () {
    // Rows: 1, 4, 7 and 10 the bands' gains (0.5 is 0 dB), 14 the layout
    // (0.5 the one with cuts).
    BuiltInEffect eq(Map<int, double> rows) {
      final fx = _fx(TrackEffectType.eq);
      final params = [...fx.params];
      for (final MapEntry(key: row, value: v) in rows.entries) {
        params[row] = v;
      }
      return fx.copyWith(params: params);
    }

    final flat = eq(const {14: 0});
    final allOn = eq(const {1: 0.8, 4: 0.2, 7: 0.8, 10: 0.2, 14: 0.5});

    int charge(int at, int sections) {
      final (:base, :section, :match) = kFxEqCostNs[at];
      return sections == 0 ? base : base + match + section * (sections - 1);
    }

    test('the default EQ runs its two cuts; its bands are flat', () {
      expect(fxEqSectionsRunning(_fx(TrackEffectType.eq)), 2);
      expect(fxEqSectionsRunning(flat), 0);
      expect(fxEqSectionsRunning(allOn), 6);
    });

    test('a band runs from 0.1 dB off 0 dB, as the kernel switches it', () {
      // 0.05 dB and 0.1 dB on a bell's +-18 dB.
      expect(fxEqSectionsRunning(eq({14: 0, 4: 0.5 + 0.05 / 36})), 0);
      expect(fxEqSectionsRunning(eq({14: 0, 4: 0.5 + 0.1 / 36})), 1);
      expect(fxEqSectionsRunning(eq({14: 0, 1: 0, 10: 1})), 2);
    });

    test('every setting charges the sections that run, all six the most', () {
      for (var at = 0; at < kFxCostSettings.length; at++) {
        final (:rate, :period) = kFxCostSettings[at];
        int cost(TrackEffect fx, {Set<int> bound = const {}}) =>
            fxEntryCostNs(fx, period: period, sampleRate: rate, bound: bound);
        expect(cost(flat), charge(at, 0), reason: '$rate/$period');
        expect(cost(_fx(TrackEffectType.eq)), charge(at, 2));
        expect(cost(allOn), charge(at, 6));
        // At 48 kHz and up the first section's work hides in the others'
        // latency: one costs what none does.
        expect(charge(at, 1), greaterThanOrEqualTo(charge(at, 0)));
        for (var n = 2; n <= 6; n++) {
          expect(charge(at, n), greaterThan(charge(at, n - 1)));
        }
        // Switched off, it charges what it would running (#1723 decides
        // whether it is charged at all).
        expect(cost(allOn.copyWith(enabled: false)), charge(at, 6));
      }
    });

    test('below 48 kHz every rate charges the refinement', () {
      final at44 = fxCostSetting(44100, 32);
      // Between 44.1 and 48 kHz the nearest measured setting is 48 kHz's,
      // which does not refine; the kernel does.
      expect(
        fxEntryCostNs(allOn, period: 32, sampleRate: 47000),
        charge(at44, 6),
      );
      expect(
        fxEntryCostNs(flat, period: 32, sampleRate: 47000),
        charge(at44, 0),
      );
      // Under 44.1 kHz its kernel runs more samples a frame.
      expect(
        fxEntryCostNs(allOn, period: 32, sampleRate: 22050),
        2 * charge(at44, 6),
      );
      expect(
        fxEntryCostNs(allOn, period: 32, sampleRate: 48000),
        charge(fxCostSetting(48000, 32), 6),
      );
    });

    test('a row a control moves charges what it can turn on', () {
      int cost(TrackEffect fx, Set<int> bound) =>
          fxEntryCostNs(fx, period: 32, sampleRate: 48000, bound: bound);
      final at = fxCostSetting(48000, 32);
      // A bound gain runs its band, a bound layout both cuts.
      expect(cost(flat, const {4}), charge(at, 1));
      expect(cost(flat, const {14}), charge(at, 2));
      expect(cost(flat, const {1, 4, 7, 10, 14}), charge(at, 6));
      // A row that turns nothing on charges nothing more: a frequency, or
      // a gain already off 0 dB.
      expect(cost(flat, const {0, 5, 13}), charge(at, 0));
      expect(cost(allOn, const {1, 4, 7, 10, 14}), charge(at, 6));
    });
  });

  group('LooperRepository.fxCostNs', () {
    late MockAudioEngine engine;
    late LooperRepository repo;

    setUp(() {
      engine = MockAudioEngine();
      repo = LooperRepository(engine: engine)
        ..startEngine(const EngineConfig());
      addTearDown(repo.dispose);
    });

    test('sums the chains, and the room is what is left', () {
      final room = repo.fxRoomNs;
      expect(repo.fxCostNs, 0);
      expect(
        repo.setTrackEffects(
          channel: 0,
          effects: [
            _fx(TrackEffectType.octaver),
            BuiltInEffect(type: TrackEffectType.reverb, enabled: false),
          ],
        ),
        EngineResult.ok,
      );
      // The mock reports no block length: the bench's stands in.
      final frames = engine.snapshot().bufferFrames;
      final period = frames > 0 ? frames : kFxBenchPeriod;
      // The reverb is off and no control reaches it: it charges nothing
      // (#1723).
      final octaver = fxChainCostNs([
        _fx(TrackEffectType.octaver),
      ], period: period);
      expect(repo.fxCostNs, octaver);
      // A control that can switch it on reserves room for it.
      repo.setFxReach([
        FxControlReach(
          whenOn: {const FxSwitchKey.chain(FxAddress(stage: FxStage.track))},
        ),
      ]);
      expect(repo.fxCostNs, octaver);
      final reverb = BuiltInEffect(
        type: TrackEffectType.reverb,
        enabled: false,
        slotId: 'reverb',
      );
      repo
        ..setTrackEffects(
          channel: 0,
          effects: [_fx(TrackEffectType.octaver), reverb],
        )
        ..setFxReach([
          FxControlReach(
            whenOn: {
              const FxSwitchKey.slot(FxAddress(stage: FxStage.track), 'reverb'),
            },
          ),
        ]);
      final cost = fxChainCostNs([
        _fx(TrackEffectType.octaver),
        _fx(TrackEffectType.reverb),
      ], period: period);
      expect(repo.fxCostNs, cost);
      expect(repo.fxRoomNs, room - cost);
      // An edit is weighed by what it adds: on the output, on the callback
      // (kFxSerialFactor).
      expect(
        repo.fxGrowthNs({
          const FxAddress(stage: FxStage.output): [_fx(TrackEffectType.reverb)],
        }),
        (_cost(TrackEffectType.reverb) * kFxSerialFactor).ceil(),
      );
      expect(
        repo.fxGrowthNs({const FxAddress(stage: FxStage.track): const []}),
        -cost,
      );
    });
    test('an EQ is charged for the bands a control can turn on '
        '(SEG-129)', () {
      final fx = _fx(TrackEffectType.eq);
      final flat = fx.copyWith(slotId: 'eq', params: [...fx.params]..[14] = 0);
      expect(
        repo.setTrackEffects(channel: 0, effects: [flat]),
        EngineResult.ok,
      );
      final frames = engine.snapshot().bufferFrames;
      final period = frames > 0 ? frames : kFxBenchPeriod;
      final at = fxCostSetting(kFxBenchRate, period);
      final (:base, :section, :match) = kFxEqCostNs[at];
      expect(repo.fxCostNs, base);
      const track = FxAddress(stage: FxStage.track);
      // A pedal on the low-mid gain can take that band off 0 dB.
      repo.setFxReach([
        FxControlReach(moves: {const FxParamKey(track, 'eq', 4)}),
      ]);
      expect(repo.fxCostNs, base + match);
      // On the layout too: the two cuts as well.
      repo.setFxReach([
        FxControlReach(
          moves: {
            const FxParamKey(track, 'eq', 4),
            const FxParamKey(track, 'eq', 14),
          },
        ),
      ]);
      expect(repo.fxCostNs, base + match + 2 * section);
      // A control on another slot's row charges this one nothing.
      repo.setFxReach([
        FxControlReach(moves: {const FxParamKey(track, 'other', 4)}),
      ]);
      expect(repo.fxCostNs, base);
    });

    test("a binding on the Dub EQ's Mid Freq charges the band whose gain it "
        'moves (SEG-214)', () {
      final dub = fxModuleEntry(
        kFxModules.firstWhere((m) => m.name == 'Parametric EQ'),
        const FxPreset(
          family: 'Dub Rack',
          name: 'p',
          id: 'p',
          type: 0,
          params: {},
        ),
      ).copyWith(slotId: 'eq');
      // Its gain at 0 dB, so the band does not run by itself.
      final flat = dub.copyWith(params: [...dub.params]..[7] = 0.5);
      expect(
        repo.setTrackEffects(channel: 0, effects: [flat]),
        EngineResult.ok,
      );
      const track = FxAddress(stage: FxStage.track);
      final rest = repo.fxCostNs;
      repo.setFxReach([
        FxControlReach(moves: {const FxParamKey(track, 'eq', 7)}),
      ]);
      final gain = repo.fxCostNs;
      expect(gain, greaterThan(rest));
      repo.setFxReach([
        FxControlReach(moves: {const FxParamKey(track, 'eq', 15)}),
      ]);
      expect(repo.fxCostNs, gain);
    });

    test("a binding on a row an EQ's rack variant hides charges nothing "
        '(SEG-129)', () {
      // The Para EQ holds its low-mid band (rows 4..6) flat and hidden; a
      // binding saved on those rows when they were its bell is stale.
      final para = fxEntryWithFixedRows(
        BuiltInEffect(
          type: TrackEffectType.eq,
          module: 'Parametric EQ',
          variant: 'Dub Rack',
          slotId: 'eq',
        ),
      );
      expect(fxEntryControls(para).params, isNot(contains(4)));
      expect(
        repo.setTrackEffects(channel: 0, effects: [para]),
        EngineResult.ok,
      );
      final before = repo.fxCostNs;
      const track = FxAddress(stage: FxStage.track);
      repo.setFxReach([
        FxControlReach(moves: {const FxParamKey(track, 'eq', 4)}),
      ]);
      expect(repo.fxCostNs, before);
    });
  });

  test("the draining kinds are the engine's (le_fx_type_drains)", () {
    // The effects table in engine_fx.c: each entry `[LE_FX_NAME] = {...}`,
    // the draining ones flagged LE_FX_F_DRAINS.
    final source = File('../segno_engine/src/core/engine_fx.c')
        .readAsStringSync();
    final table = source.substring(
      source.indexOf('static const le_fx_vtable LE_FX[] = {'),
    );
    final body = table.substring(0, table.indexOf('\n};'));
    final draining = <String>{};
    final entries = RegExp(r'\[LE_FX_([A-Z_]+)\]').allMatches(body).toList();
    for (final (i, entry) in entries.indexed) {
      final end = i + 1 < entries.length ? entries[i + 1].start : body.length;
      if (!body.substring(entry.start, end).contains('LE_FX_F_DRAINS')) {
        continue;
      }
      final words = entry.group(1)!.toLowerCase().split('_');
      draining.add(
        words.first +
            words
                .skip(1)
                .map((w) => w[0].toUpperCase() + w.substring(1))
                .join(),
      );
    }
    expect(draining, isNotEmpty);
    expect({for (final kind in kFxDrainingKinds) kind.name}, draining);
  });

  group('tails still draining (#1733)', () {
    late MockAudioEngine engine;
    late StreamController<void> ticks;
    late LooperRepository repo;

    const one = FxAddress(stage: FxStage.track, index: 1);
    const two = FxAddress(stage: FxStage.track, index: 2);
    final drive = _cost(TrackEffectType.overdrive);
    final room = _cost(TrackEffectType.roomVerb);

    setUp(() async {
      engine = MockAudioEngine();
      ticks = StreamController<void>.broadcast(sync: true);
      repo = LooperRepository(engine: engine, ticker: ticks.stream)
        ..startEngine(const EngineConfig(sampleRate: 96000));
      final polling = repo.looperState.listen((_) {});
      addTearDown(() async {
        unawaited(polling.cancel());
        await repo.dispose();
        await ticks.close();
      });
      await pumpEventQueue();
    });

    List<TrackEffect> drives(int count) => [
      for (var i = 0; i < count; i++)
        BuiltInEffect(type: TrackEffectType.overdrive, slotId: 'd$i'),
    ];

    void poll() => ticks
      ..add(null)
      ..add(null)
      ..add(null);

    test('a held chain still charges the tails it drains', () {
      // Track 1 fills the budget; track 2's Room reverb then does not fit
      // and is held off (R2).
      repo.setTrackEffects(channel: 0, effects: drives(repo.fxRoomNs ~/ drive));
      final full = repo.fxCostNs;
      repo.setTrackEffects(
        channel: 2,
        effects: [BuiltInEffect(type: TrackEffectType.roomVerb, slotId: 'r')],
      );
      expect(repo.fxChainHeld(two), isTrue);
      // Held, its reverb drains on: it is charged until it is quiet.
      engine.fxDraining = FxDraining(const {(FxOwner.track, 2, 0): 1});
      poll();
      expect(repo.fxCostNs, full + room);
      engine.fxDraining = FxDraining.none;
      poll();
      expect(repo.fxCostNs, full);
    });

    test('a running chain of reverbs can still be held: held, it stops '
        'once its tails drain', () {
      repo.setTrackEffects(
        channel: 2,
        effects: [
          BuiltInEffect(type: TrackEffectType.roomVerb, slotId: 'r'),
          BuiltInEffect(type: TrackEffectType.echo, slotId: 'e'),
        ],
      );
      poll();
      repo.setTrackEffects(
        channel: 0,
        effects: drives(repo.fxRoomNs ~/ drive + 1),
      );
      expect(repo.fxChainHeld(two), isTrue);
      expect(repo.fxChainHeld(one), isFalse);
    });

    test('a reverb added and switched off between two polls still counts '
        'as draining', () {
      // Room for the reverb, and less than an Overdrive more.
      repo.setTrackEffects(
        channel: 0,
        effects: drives((repo.fxRoomNs - room) ~/ drive),
      );
      final full = repo.fxCostNs;
      repo
        ..setTrackEffects(
          channel: 1,
          effects: [
            BuiltInEffect(
              type: TrackEffectType.roomVerb,
              slotId: 'r',
              enabled: false,
            ),
          ],
        )
        ..setTrackEffects(
          channel: 1,
          effects: [BuiltInEffect(type: TrackEffectType.roomVerb, slotId: 'r')],
        )
        ..setTrackEffectEnabled(channel: 1, index: 0, enabled: false);
      expect(repo.fxCostNs, full + room);
    });

    test('a chain whose hold frees nothing is never held: its draining '
        'tail runs either way', () {
      // Track 3: an Echo switched off, still draining.
      repo.setTrackEffects(
        channel: 2,
        effects: [
          BuiltInEffect(
            type: TrackEffectType.echo,
            slotId: 'e',
            enabled: false,
          ),
        ],
      );
      engine.fxDraining = FxDraining(const {(FxOwner.track, 2, 0): 1});
      poll();
      // Track 2 nearly fills the budget, then track 1 goes over.
      repo
        ..setTrackEffects(channel: 1, effects: drives(repo.fxRoomNs ~/ drive))
        ..setTrackEffects(channel: 0, effects: drives(2));
      expect(repo.fxChainHeld(two), isFalse);
      expect(repo.fxChainHeld(one), isTrue);
      expect(repo.state.fxHoldNotice, isNot(contains(two)));
    });
  });

  group('what a control can turn on (#1723)', () {
    late MockAudioEngine engine;
    late LooperRepository repo;

    const track = FxAddress(stage: FxStage.track);
    const input = FxAddress(stage: FxStage.input);
    const rackA = FxRack(id: 'rack-a', name: 'A');
    const rackB = FxRack(id: 'rack-b', name: 'B');

    BuiltInEffect pedal(
      TrackEffectType type,
      String slotId, {
      FxRack? rack,
      bool enabled = true,
    }) =>
        BuiltInEffect(type: type, slotId: slotId, rack: rack, enabled: enabled);

    /// Rack A (a Overdrive) on, rack B (a Chorus and a Filter) off: the A/B
    /// pair of #1711 in one chain.
    List<TrackEffect> pair({bool aOn = true, bool bOn = false}) => [
      pedal(
        TrackEffectType.overdrive,
        'a1',
        rack: rackA.copyWith(bypassed: !aOn),
      ),
      pedal(TrackEffectType.chorus, 'b1', rack: rackB.copyWith(bypassed: !bOn)),
      pedal(TrackEffectType.filter, 'b2', rack: rackB.copyWith(bypassed: !bOn)),
    ];

    final a = _cost(TrackEffectType.overdrive);
    final b = _cost(TrackEffectType.chorus) + _cost(TrackEffectType.filter);

    setUp(() {
      engine = MockAudioEngine();
      repo = LooperRepository(engine: engine)
        ..startEngine(const EngineConfig(sampleRate: 96000, inputChannels: 2));
      addTearDown(repo.dispose);
    });

    test('an off effect no control reaches charges nothing', () {
      repo.setTrackEffects(
        channel: 0,
        effects: [pedal(TrackEffectType.overdrive, 'r', enabled: false)],
      );
      expect(repo.fxCostNs, 0);
      // Neither does an on effect in a rack, or a chain, that is off.
      repo.setTrackEffects(channel: 0, effects: pair(aOn: false));
      expect(repo.fxCostNs, 0);
      repo
        ..setTrackEffects(channel: 0, effects: pair(bOn: true))
        ..setTrackChainEnabled(channel: 0, enabled: false);
      expect(repo.fxCostNs, 0);
    });

    test('a control charges what it can make run, and nothing more', () {
      repo
        ..setTrackEffects(
          channel: 0,
          effects: [
            pedal(TrackEffectType.overdrive, 'r', enabled: false),
            pedal(
              TrackEffectType.chorus,
              'e',
              rack: rackB.copyWith(bypassed: true),
            ),
            pedal(TrackEffectType.filter, 'd', rack: rackB, enabled: false),
          ],
        )
        ..setFxReach([
          FxControlReach(whenOn: {const FxSwitchKey.slot(track, 'r')}),
          FxControlReach(whenOn: {const FxSwitchKey.rack(track, 'rack-b')}),
        ]);
      // The reverb's own switch and rack B are reached; the delay's own
      // switch is off and nothing reaches it, so its rack's control cannot
      // make it run.
      expect(
        repo.fxCostNs,
        _cost(TrackEffectType.overdrive) + _cost(TrackEffectType.chorus),
      );
      // A chain switched off charges what a control reaching it can bring
      // back.
      repo
        ..setTrackChainEnabled(channel: 0, enabled: false)
        ..setFxReach([
          FxControlReach(whenOn: {const FxSwitchKey.chain(track)}),
        ]);
      expect(repo.fxCostNs, 0);
      repo.setTrackEffects(channel: 0, effects: pair());
      expect(repo.fxCostNs, a);
    });

    test('the A/B pair one switch alternates charges its larger side, not '
        'the sum', () {
      repo.setMonitorEffects(input: 0, effects: pair());
      final alternates = FxControlReach(
        whenOn: {const FxSwitchKey.rack(input, 'rack-a')},
        whenOff: {const FxSwitchKey.rack(input, 'rack-b')},
      );
      repo.setFxReach([alternates]);
      expect(repo.fxCostNs, a > b ? a : b);
      // Bound to two switches instead, both can be on: the sum.
      repo.setFxReach([
        FxControlReach(whenOn: {const FxSwitchKey.rack(input, 'rack-a')}),
        FxControlReach(whenOn: {const FxSwitchKey.rack(input, 'rack-b')}),
      ]);
      expect(repo.fxCostNs, a + b);
      // A rack another control also reaches is not alternated either.
      repo.setFxReach([
        alternates,
        FxControlReach(whenOn: {const FxSwitchKey.rack(input, 'rack-b')}),
      ]);
      expect(repo.fxCostNs, a + b);
    });

    test('the A/B pair across two chains charges the larger side', () {
      repo
        ..setTrackEffects(
          channel: 0,
          effects: [pedal(TrackEffectType.overdrive, 'a1', rack: rackA)],
        )
        ..setTrackEffects(
          channel: 1,
          effects: [
            pedal(
              TrackEffectType.chorus,
              'b1',
              rack: rackB.copyWith(bypassed: true),
            ),
          ],
        )
        ..setFxReach([
          FxControlReach(
            whenOn: {const FxSwitchKey.rack(track, 'rack-a')},
            whenOff: {
              const FxSwitchKey.rack(
                FxAddress(stage: FxStage.track, index: 1),
                'rack-b',
              ),
            },
          ),
        ]);
      expect(repo.fxCostNs, a);
    });

    test('an A/B press across two chains is weighed as one: the side it '
        'switches on lands beside the side it switches off', () {
      const other = FxAddress(stage: FxStage.track, index: 1);
      List<TrackEffect> sideA({required bool on}) => [
        pedal(
          TrackEffectType.overdrive,
          'a1',
          rack: rackA.copyWith(bypassed: !on),
        ),
      ];
      List<TrackEffect> sideB({required bool on}) => [
        pedal(
          TrackEffectType.overdrive,
          'b1',
          rack: rackB.copyWith(bypassed: !on),
        ),
      ];
      repo
        ..setTrackEffects(channel: 0, effects: sideA(on: true))
        ..setTrackEffects(channel: 1, effects: sideB(on: false))
        ..setFxReach([
          FxControlReach(
            whenOn: {const FxSwitchKey.rack(track, 'rack-a')},
            whenOff: {const FxSwitchKey.rack(other, 'rack-b')},
          ),
        ]);
      // Less than one more Overdrive fits.
      repo.setTrackEffects(
        channel: 2,
        effects: [
          for (var i = 0; i < repo.fxRoomNs ~/ a; i++)
            BuiltInEffect(type: TrackEffectType.overdrive),
        ],
      );
      expect(repo.state.fxHeld, isEmpty);

      repo.fxPress(
        {
          other: (entries: sideB(on: true), on: true),
          track: (entries: sideA(on: false), on: true),
        },
        () => repo
          ..setTrackEffects(channel: 1, effects: sideB(on: true))
          ..setTrackEffects(channel: 0, effects: sideA(on: false)),
      );

      expect(repo.state.fxHeld, isEmpty);
      expect(repo.fxRoomNs, greaterThanOrEqualTo(0));
      // Landed one chain at a time, the first write would not fit.
      repo
        ..setTrackEffects(channel: 0, effects: sideA(on: true))
        ..setTrackEffects(channel: 1, effects: sideB(on: false));
      expect(repo.state.fxHeld, isNotEmpty);
    });

    test('the side a press turns off keeps charging what drains its tail: '
        'the delay, the echo and the reverbs run on after the switch', () {
      repo
        ..setMonitorEffects(
          input: 0,
          effects: [
            pedal(TrackEffectType.overdrive, 'a1', rack: rackA),
            pedal(TrackEffectType.roomVerb, 'a2', rack: rackA),
            pedal(
              TrackEffectType.chorus,
              'b1',
              rack: rackB.copyWith(bypassed: true),
            ),
            pedal(
              TrackEffectType.echo,
              'b2',
              rack: rackB.copyWith(bypassed: true),
            ),
          ],
        )
        ..setFxReach([
          FxControlReach(
            whenOn: {const FxSwitchKey.rack(input, 'rack-a')},
            whenOff: {const FxSwitchKey.rack(input, 'rack-b')},
          ),
        ]);
      final overdrive = _cost(TrackEffectType.overdrive);
      final room = _cost(TrackEffectType.roomVerb);
      final chorus = _cost(TrackEffectType.chorus);
      final echo = _cost(TrackEffectType.echo);
      // Rack A on with B's echo draining, or B on with A's reverb draining.
      final aSide = overdrive + room + echo;
      final bSide = chorus + echo + room;
      expect(repo.fxCostNs, aSide > bSide ? aSide : bSide);
      expect(repo.fxCostNs, lessThan(overdrive + room + chorus + echo));
      // Draining is charged only where an alternation could leave it so: an
      // effect off that no control reaches still charges nothing.
      expect(fxDrains(BuiltInEffect(type: TrackEffectType.roomVerb)), isTrue);
      expect(fxDrains(BuiltInEffect(type: TrackEffectType.overdrive)), isFalse);
    });

    test('both sides on from the screen charge both until the next press', () {
      repo
        ..setMonitorEffects(input: 0, effects: pair(bOn: true))
        ..setFxReach([
          FxControlReach(
            whenOn: {const FxSwitchKey.rack(input, 'rack-a')},
            whenOff: {const FxSwitchKey.rack(input, 'rack-b')},
          ),
        ]);
      expect(repo.fxCostNs, a + b);
    });

    test('switching an unreached effect on is weighed by what it adds', () {
      final off = pedal(TrackEffectType.overdrive, 'r', enabled: false);
      repo.setTrackEffects(channel: 0, effects: [off]);
      expect(
        repo.fxGrowthNs({
          track: [off.copyWith(enabled: true)],
        }),
        a,
      );
      repo
        ..setTrackEffects(channel: 0, effects: [off.copyWith(enabled: true)])
        ..setTrackChainEnabled(channel: 0, enabled: false);
      expect(repo.fxGrowthNs(const {}, chainSwitches: {track: true}), a);
    });

    test('a binding that would not fit is refused; one that fits, or adds '
        'nothing, is not', () {
      // Overdrives on until one more fits and two do not. Two more, off,
      // cost nothing until a control can turn them on.
      final count = repo.fxRoomNs ~/ a - 1;
      repo
        ..setTrackEffects(
          channel: 0,
          effects: [
            for (var i = 0; i < count; i++)
              pedal(TrackEffectType.overdrive, 'on$i'),
          ],
        )
        ..setTrackEffects(
          channel: 1,
          effects: [
            pedal(TrackEffectType.overdrive, 'x', enabled: false),
            pedal(TrackEffectType.overdrive, 'y', enabled: false),
          ],
        );
      const one = FxAddress(stage: FxStage.track, index: 1);
      final x = FxControlReach(whenOn: {const FxSwitchKey.slot(one, 'x')});
      final both = FxControlReach(
        whenOn: {
          const FxSwitchKey.slot(one, 'x'),
          const FxSwitchKey.slot(one, 'y'),
        },
      );
      expect(repo.fxRoomNs, lessThan(2 * a));
      expect(repo.fxRoomNs, greaterThanOrEqualTo(a));
      expect(repo.fxReachFits([x]), isTrue);
      expect(repo.fxReachFits([both]), isFalse);
      // Alternated, only one of them is ever on: it fits.
      expect(
        repo.fxReachFits([
          FxControlReach(
            whenOn: {const FxSwitchKey.slot(one, 'x')},
            whenOff: {const FxSwitchKey.slot(one, 'y')},
          ),
        ]),
        isTrue,
      );
      // A control that reaches what is on already adds nothing.
      expect(
        repo.fxReachFits([
          FxControlReach(whenOn: {const FxSwitchKey.slot(track, 'on0')}),
        ]),
        isTrue,
      );
    });
  });

  group('effects on more than one core (#1515)', () {
    // Ed's Rack, the plan's unit (section 7): 2,331 ns a frame at 96 kHz / 64
    // on the console's own table (#1508, #1724, #1755), 2,665 in the plan;
    // 2,325 with SEG-129's EQ, whose default runs only its two cuts.
    final rack = [
      for (final type in [
        TrackEffectType.dualOctaver,
        TrackEffectType.wah,
        TrackEffectType.compressor,
        TrackEffectType.overdrive,
        TrackEffectType.ampCab,
        TrackEffectType.chorus,
        TrackEffectType.roomVerb,
        TrackEffectType.modeDelay,
        TrackEffectType.eq,
      ])
        _fx(type),
    ];
    final rackNs = fxChainCostNs(rack);

    /// The racks, one per monitor input, that fit beside the callback with
    /// [workers] workers.
    int racksAdmitted(int workers) {
      var racks = 0;
      while (fxLoadNs(
            serial: 0,
            jobs: List.filled(racks + 1, rackNs),
            workers: workers,
          ) <=
          fxBudgetNs(96000)) {
        racks++;
      }
      return racks;
    }

    test("Ed's Rack charges what the console's table makes it", () {
      expect(rackNs, 2440);
      expect(fxBudgetNs(96000), 5271);
    });

    // Master charged the EQ 71 ns a frame at every setting, with every
    // section running. SEG-129's charges the sections that run: the default's
    // two cuts at 48 kHz and up cost less, so every rig of racks that fit
    // there fits still. At 44.1 kHz the match to the 48 kHz response costs
    // more than 71 with any section running, and a few rigs no longer fit.
    group("rigs of Ed's Racks against master's EQ figure (SEG-129)", () {
      final withoutEq = rack.where((fx) => fx.type != TrackEffectType.eq);
      final eq = rack.firstWhere((fx) => fx.type == TrackEffectType.eq);

      /// The rigs ('w<workers> i<inputs> t<tracks> o<outputs>') whose load
      /// with master's EQ figure fits [rate] / [period] and with this
      /// one's does not.
      List<String> lost(int rate, int period) {
        final base = fxChainCostNs(withoutEq, period: period, sampleRate: rate);
        final master = base + 71;
        final now = base + fxEntryCostNs(eq, period: period, sampleRate: rate);
        final budget = fxBudgetNs(rate, period: period);
        return [
          for (var w = 0; w <= 3; w++)
            for (var i = 0; i <= 4; i++)
              for (var t = 0; t <= 9; t++)
                for (var o = 0; o <= 3; o++)
                  if (i + t + o > 0)
                    if (fxLoadNs(
                          serial: o * master,
                          jobs: List.filled(i + t, master),
                          workers: w,
                          period: period,
                          trackJobs: t,
                        ) <=
                        budget)
                      if (fxLoadNs(
                            serial: o * now,
                            jobs: List.filled(i + t, now),
                            workers: w,
                            period: period,
                            trackJobs: t,
                          ) >
                          budget)
                        'w$w i$i t$t o$o',
        ];
      }

      test('at 48 kHz and up every rig that fit on master fits', () {
        for (final (:rate, :period) in kFxCostSettings) {
          if (rate < 48000) continue;
          expect(lost(rate, period), isEmpty, reason: '$rate/$period');
        }
      });

      test('at 44.1 kHz one rig is lost at 32 frames and eight at 64', () {
        expect(lost(44100, 32), ['w3 i1 t8 o0']);
        expect(lost(44100, 64), [
          'w0 i0 t4 o0',
          'w0 i1 t3 o0',
          'w0 i2 t2 o0',
          'w0 i3 t1 o0',
          'w0 i4 t0 o0',
          'w1 i1 t5 o0',
          'w2 i1 t1 o1',
          'w3 i0 t2 o1',
        ]);
      });

      test('with every band on, the rack is charged the EQ in full', () {
        final full = eq.copyWith(
          params: [...eq.params]
            ..[1] = 0.8
            ..[4] = 0.2
            ..[7] = 0.8
            ..[10] = 0.2,
        );
        final at = fxCostSetting(48000, 32);
        final (:base, :section, :match) = kFxEqCostNs[at];
        expect(fxEqSectionsRunning(full), 6);
        expect(
          fxChainCostNs([...withoutEq, full], period: 32, sampleRate: 48000),
          fxChainCostNs(withoutEq, period: 32, sampleRate: 48000) +
              base +
              match +
              5 * section,
        );
      });
    });

    test("at the owner's 48 kHz / 32, four of Ed's Racks fit the callback "
        'alone and ten fit the inputs with two workers (five and thirteen '
        'before SEG-341 set time aside for notes)', () {
      final ns = fxChainCostNs(rack, period: 32, sampleRate: 48000);
      final budget = fxBudgetNs(48000, period: 32);
      expect(ns, 2733);
      expect(budget, 11497);
      expect(4 * ns, lessThanOrEqualTo(budget));
      expect(5 * ns, greaterThan(budget));
      int load(int racks) => fxLoadNs(
        serial: 0,
        jobs: List.filled(racks, ns),
        workers: 2,
        period: 32,
      );
      expect(load(10), lessThanOrEqualTo(budget));
      expect(load(11), greaterThan(budget));
    });

    // In the app on the console (build 279, 48 kHz / 32, two workers, ten
    // minutes each with a take recorded and a screen change, nothing traced,
    // #1724): with a rack on each of the four inputs, racks on 7 and on 8
    // tracks ran with no dropout; three racks in series on output pair 0
    // dropped out once, and so did six tracks beside one there; two there
    // ran clean. SEG-341 set 40 us aside for notes, so the budget admits
    // less than ran clean without them: the owner approved this table.
    test("at 48 kHz / 32 with two workers, Ed's Racks fit as the owner "
        'approved for SEG-341', () {
      final ns = fxChainCostNs(rack, period: 32, sampleRate: 48000);
      expect(ns, 2733);
      final budget = fxBudgetNs(48000, period: 32);
      int load(int inputs, int tracks, {int outputs = 0}) => fxLoadNs(
        serial: outputs * ns,
        jobs: List.filled(inputs + tracks, ns),
        workers: 2,
        period: 32,
        trackJobs: tracks,
      );
      for (final (:inputs, :outputs, :tracks) in [
        (inputs: 0, outputs: 0, tracks: 7),
        (inputs: 2, outputs: 0, tracks: 6),
        (inputs: 4, outputs: 0, tracks: 4),
        (inputs: 0, outputs: 1, tracks: 2),
        (inputs: 2, outputs: 1, tracks: 0),
      ]) {
        final rig = '$inputs inputs, $outputs outputs, $tracks tracks';
        expect(
          load(inputs, tracks, outputs: outputs),
          lessThanOrEqualTo(budget),
          reason: rig,
        );
        expect(
          load(inputs, tracks + 1, outputs: outputs),
          greaterThan(budget),
          reason: '$rig and one more',
        );
      }
      // The rigs that dropped out are refused too.
      expect(load(4, 0, outputs: 3), greaterThan(budget));
      expect(load(4, 6, outputs: 1), greaterThan(budget));
      // On the output one fits, and not two.
      expect(load(0, 0, outputs: 2), greaterThan(budget));
    });

    test('a chain on the callback charges kFxSerialFactor times its cost, '
        'workers or not (#1724)', () {
      expect(kFxSerialFactor, 2.5);
      expect(fxLoadNs(serial: 1000, jobs: const []), 2500);
      expect(fxLoadNs(serial: 1000, jobs: [rackNs], workers: 2), 2500 + rackNs);
      expect(
        fxLoadNs(serial: 1001, jobs: [rackNs, rackNs], workers: 2) -
            fxLoadNs(serial: 0, jobs: [rackNs, rackNs], workers: 2),
        2503,
      );
    });

    // With no effects workers the mixer runs every track's chains on the
    // callback, frame by frame (#1746). On the console (build 274, 48 kHz /
    // 32, bench_rt_faults, 120 s each) Ed's Racks on 3 and 4 tracks ran
    // with no late period and no xrun, and their service matched the same
    // racks on the inputs; on 5 tracks, 6 to 9 late periods and no xrun in
    // three runs, inside #1724's bar of 42 in 200 s. #1729's 91 late
    // periods and 3 xruns on 3 tracks were on build 238, where a rack
    // charged 4640 ns and three filled 95 % of the budget; #1755 made the
    // racks cheaper.
    test("at 48 kHz / 32 with no workers, four of Ed's Racks on tracks fit "
        'and five do not: summed on the callback, with no job charge '
        '(#1746)', () {
      final ns = fxChainCostNs(rack, period: 32, sampleRate: 48000);
      final budget = fxBudgetNs(48000, period: 32);
      int load(int tracks, {int workers = 0}) => fxLoadNs(
        serial: 0,
        jobs: List.filled(tracks, ns),
        workers: workers,
        period: 32,
        trackJobs: tracks,
      );
      for (var tracks = 1; tracks <= 6; tracks++) {
        expect(load(tracks), tracks * ns);
      }
      expect(load(4), lessThanOrEqualTo(budget));
      expect(load(5), greaterThan(budget));
      // One track's chains with workers run on the callback too: one job
      // alone is not handed off.
      expect(load(1, workers: 2), ns);
    });

    test('with no workers the load is every chain summed', () {
      expect(fxLoadNs(serial: 500, jobs: [rackNs, rackNs]), 1250 + 2 * rackNs);
      // One job is run on the callback, workers or not: no handoff.
      expect(fxLoadNs(serial: 500, jobs: [rackNs], workers: 2), 1250 + rackNs);
      // A chain that charges nothing is still a job the engine releases a
      // round for: the handoff is paid.
      expect(
        fxLoadNs(serial: 0, jobs: [0, rackNs], workers: 2),
        81 + ((rackNs + 2 * rackNs) / 3).ceil(),
      );
    });

    group("a track's effects heard on its inputs (SEG-125)", () {
      // Two input racks and one track's rack, that track recording an input:
      // its job waits for the input's.
      int load({required int workers, int? throughPath}) => fxLoadNs(
        serial: 0,
        jobs: [rackNs, rackNs, rackNs],
        workers: workers,
        trackJobs: 1,
        throughPath: throughPath,
      );

      test('with workers, the path takes the place of the largest job', () {
        for (final workers in [1, 2, 3]) {
          final cores = workers + 1;
          int critical(int largest) =>
              (3 * rackNs + (cores - 1) * largest + cores - 1) ~/ cores;
          expect(
            load(workers: workers, throughPath: 2 * rackNs) -
                load(workers: workers),
            critical(2 * rackNs) - critical(rackNs),
            reason: '$workers',
          );
        }
      });

      test('a path no longer than the largest job changes nothing', () {
        for (final workers in [1, 2, 3]) {
          expect(
            load(workers: workers, throughPath: rackNs),
            load(workers: workers),
          );
        }
      });

      test('with no workers, the track jobs are added', () {
        expect(
          load(workers: 0, throughPath: 2 * rackNs) - load(workers: 0),
          kFxTrackJobNs,
        );
      });
    });

    test('with workers, the critical path and the handoff', () {
      // Two workers, three cores: (J + 2p) / 3 plus 81 ns of handoff.
      expect(
        fxLoadNs(serial: 1000, jobs: [rackNs, rackNs, rackNs], workers: 2),
        2500 + 81 + ((3 * rackNs + 2 * rackNs) / 3).ceil(),
      );
      // The largest job never splits: one big chain costs nearly all of it.
      final big = fxLoadNs(serial: 0, jobs: [6000, 100], workers: 2);
      expect(big, greaterThan(6000));
      // The handoff per worker count, at 64-frame blocks, over two jobs of
      // 12 ns: (24 + (C - 1) 12) / C on C cores.
      expect(fxLoadNs(serial: 0, jobs: [12, 12], workers: 1), 70 + 18);
      expect(fxLoadNs(serial: 0, jobs: [12, 12], workers: 2), 81 + 16);
      expect(fxLoadNs(serial: 0, jobs: [12, 12], workers: 3), 97 + 15);
    });

    // The plan's table admitted 2, 4, 6 and 7 at its 2,665 ns; the worst of
    // eight at 80 % admitted 2, 3, 4 and 5; #1724's table 2, 2, 3 and 4.
    test('admits 2, 3, 4 and 5 racks with 0 to 3 workers at 96 kHz', () {
      expect(racksAdmitted(0), 2);
      expect(racksAdmitted(1), 3);
      expect(racksAdmitted(2), 4);
      expect(racksAdmitted(3), 5);
    });

    group('LooperRepository', () {
      late MockAudioEngine engine;
      late LooperRepository repo;

      void putRacks(int count) {
        for (var input = 0; input < count; input++) {
          expect(
            repo.setMonitorEffects(input: input, effects: rack),
            EngineResult.ok,
          );
        }
      }

      setUp(() {
        engine = MockAudioEngine()..setFxWorkers(count: 2);
        repo = LooperRepository(
          engine: engine,
        )..startEngine(const EngineConfig(sampleRate: 96000, inputChannels: 8));
        addTearDown(repo.dispose);
      });

      test('four racks on the inputs fit two workers, five do not', () {
        putRacks(4);
        expect(repo.fxRoomNs, greaterThanOrEqualTo(0));
        expect(repo.state.fxHeld, isEmpty);
        // A fifth is weighed by what it adds to the critical path.
        final fifth = repo.fxGrowthNs({
          const FxAddress(stage: FxStage.input, index: 4): rack,
        });
        expect(fifth, greaterThan(repo.fxRoomNs));
        // Restored anyway, it comes up switched off (the owner's R2).
        putRacks(5);
        expect(
          repo.fxChainHeld(const FxAddress(stage: FxStage.input, index: 4)),
          isTrue,
        );
        expect(repo.fxRoomNs, greaterThanOrEqualTo(0));
      });

      test("a rack on a track, or on a track's lane, is a job as one on an "
          'input is (#1729); on an output it runs on the callback', () {
        putRacks(2);
        final onInput = repo.fxGrowthNs({
          const FxAddress(stage: FxStage.input, index: 2): rack,
        });
        final onTrack = repo.fxGrowthNs({
          const FxAddress(stage: FxStage.track): rack,
        });
        final onLane = repo.fxGrowthNs({
          const FxAddress(stage: FxStage.loop, index: 1): rack,
        });
        final onOutput = repo.fxGrowthNs({
          const FxAddress(stage: FxStage.output): rack,
        });
        // The callback records and sums a track's job (kFxTrackJobNs).
        expect(onTrack, onInput + kFxTrackJobNs);
        expect(onLane, onInput + kFxTrackJobNs);
        expect(onOutput, (rackNs * kFxSerialFactor).ceil());
        expect(onInput, lessThan(onOutput));
        // A track's lanes and its own chain are one job: a second rack on
        // the same track grows the job, not the number of jobs.
        expect(
          repo.setTrackEffects(channel: 0, effects: rack),
          EngineResult.ok,
        );
        final sameTrack = repo.fxGrowthNs({
          const FxAddress(stage: FxStage.loop): rack,
        });
        final otherTrack = repo.fxGrowthNs({
          const FxAddress(stage: FxStage.loop, index: 1): rack,
        });
        expect(sameTrack, greaterThan(otherTrack));
      });

      test('a rack on one track alone, with no input chain, is one job: it '
          'runs on the callback (#1729)', () {
        expect(
          repo.setTrackEffects(channel: 0, effects: rack),
          EngineResult.ok,
        );
        expect(repo.fxCostNs, rackNs);
        // A second track's rack makes two jobs, which the workers share.
        final second = repo.fxGrowthNs({
          const FxAddress(stage: FxStage.track, index: 1): rack,
        });
        expect(second, lessThan(rackNs));
      });

      test('a pedal a control reaches is never refused: on or off it is '
          'charged', () {
        putRacks(4);
        // A control reaches every pedal of input 1's rack.
        final ids = [for (final fx in repo.monitorEffects(0)) fx.slotId!];
        repo.setFxReach([
          FxControlReach(
            whenOn: {
              for (final id in ids)
                FxSwitchKey.slot(const FxAddress(stage: FxStage.input), id),
            },
          ),
        ]);
        final on = repo.monitorEffects(0);
        final off = [
          for (final fx in on) (fx as BuiltInEffect).copyWith(enabled: false),
        ];
        expect(
          repo.fxGrowthNs({const FxAddress(stage: FxStage.input): off}),
          0,
        );
        // Switched off, switching it back on grows nothing either.
        repo.setMonitorEffects(input: 0, effects: off);
        expect(repo.fxGrowthNs({const FxAddress(stage: FxStage.input): on}), 0);
      });

      test('without its workers the same rig comes up with what does not fit '
          'switched off', () {
        putRacks(6);
        repo.stopEngine();
        engine.setFxWorkers(count: 0);
        repo.startEngine(
          const EngineConfig(sampleRate: 96000, inputChannels: 8),
        );
        // Nothing is dropped: the chains stay, the ones the callback alone
        // cannot run are switched off, and the rest fit.
        expect(
          [for (final fx in repo.monitorEffects(5)) (fx as BuiltInEffect).type],
          [for (final fx in rack) fx.type],
        );
        expect(repo.state.fxHeld, hasLength(4));
        expect(repo.fxRoomNs, greaterThanOrEqualTo(0));
      });

      test("without workers, at 48 kHz / 32, Ed's Racks on four tracks run "
          'on the callback and a fifth is refused (#1746)', () {
        repo.stopEngine();
        engine.setFxWorkers(count: 0);
        repo.startEngine(
          const EngineConfig(
            sampleRate: 48000,
            bufferFrames: 32,
            inputChannels: 2,
          ),
        );
        final ns = fxChainCostNs(rack, period: 32, sampleRate: 48000);
        for (var track = 0; track < 4; track++) {
          // Each track's rack charges itself alone: no handoff, no job.
          expect(
            repo.fxGrowthNs({
              FxAddress(stage: FxStage.track, index: track): rack,
            }),
            ns,
          );
          expect(
            repo.setTrackEffects(channel: track, effects: rack),
            EngineResult.ok,
          );
        }
        expect(repo.fxCostNs, 4 * ns);
        expect(repo.state.fxHeld, isEmpty);
        expect(repo.fxRoomNs, greaterThanOrEqualTo(0));
        // A fifth, on a track or on a track's lane, does not fit.
        expect(
          repo.fxGrowthNs({
            const FxAddress(stage: FxStage.track, index: 4): rack,
          }),
          greaterThan(repo.fxRoomNs),
        );
        expect(
          repo.fxGrowthNs({
            const FxAddress(stage: FxStage.loop, index: 4, lane: 1): rack,
          }),
          greaterThan(repo.fxRoomNs),
        );
        // Restored anyway, it comes up switched off.
        expect(
          repo.setTrackEffects(channel: 4, effects: rack),
          EngineResult.ok,
        );
        expect(
          repo.fxChainHeld(const FxAddress(stage: FxStage.track, index: 4)),
          isTrue,
        );
        expect(repo.fxRoomNs, greaterThanOrEqualTo(0));
      });
    });
  });
}
