import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:segno_engine/segno_engine.dart' as engine;

import 'package:segno_engine/segno_engine.dart' show kTrackEffectParams;

void main() {
  group('domain ↔ engine parity', () {
    test('mirrors every engine effect type with an identical code set', () {
      expect(
        TrackEffectType.values.map((t) => t.code).toList(),
        engine.TrackEffectType.values.map((t) => t.code).toList(),
      );
    });

    test('sources label, param descriptors, and defaults from the engine '
        '(no drift)', () {
      for (final type in TrackEffectType.values) {
        final eng = engine.TrackEffectType.fromCode(type.code);
        expect(type.label, eng.label, reason: 'label for ${type.name}');
        expect(
          type.defaultParams,
          eng.defaultParams,
          reason: 'defaultParams for ${type.name}',
        );
        expect(type.params.length, eng.params.length);
        for (var i = 0; i < type.params.length; i++) {
          final d = type.params[i];
          final e = eng.params[i];
          final reason = '${type.name}[$i]';
          expect(d.key, e.key, reason: reason);
          // The unit and curve are distinct enums; parity is by name.
          expect(d.unit.name, e.unit.name, reason: reason);
          expect(d.curve.name, e.curve.name, reason: reason);
          expect(d.steps, e.steps, reason: reason);
          expect(d.atMin, e.atMin, reason: reason);
          expect(d.atMax, e.atMax, reason: reason);
          expect(d.defaultValue, e.defaultValue, reason: reason);
          expect(d.off.name, e.off.name, reason: reason);
          for (final v in [0.0, 0.3, 0.5, 1.0]) {
            expect(d.valueAt(v), e.valueAt(v), reason: '$reason at $v');
          }
        }
      }
    });

    test('the domain enums mirror every engine value by name', () {
      expect(
        FxParamUnit.values.map((u) => u.name),
        engine.FxParamUnit.values.map((u) => u.name),
      );
      expect(
        FxParamCurve.values.map((c) => c.name),
        engine.FxParamCurve.values.map((c) => c.name),
      );
    });

    test('FxParamInfo value equality covers every field', () {
      const a = FxParamInfo(
        key: 'shift',
        unit: FxParamUnit.semitones,
        steps: 49,
        atMin: -24,
        atMax: 24,
        defaultValue: 0.25,
      );
      const b = FxParamInfo(
        key: 'shift',
        unit: FxParamUnit.semitones,
        steps: 49,
        atMin: -24,
        atMax: 24,
        defaultValue: 0.25,
      );
      const continuous = FxParamInfo(
        key: 'shift',
        unit: FxParamUnit.semitones,
        atMin: -24,
        atMax: 24,
        defaultValue: 0.25,
      );

      expect(a, b);
      expect(a, isNot(continuous));
      expect(a, TrackEffectType.octaver.params.first);
    });

    test('valueAt and positionOf follow the engine mapping', () {
      final shift = TrackEffectType.octaver.params.first;
      expect(shift.isStepped, isTrue);
      expect(shift.positionOf(0.5), 24);
      expect(shift.valueAt(0.26), closeTo(-11.52, 1e-9));
      final cutoff = TrackEffectType.filter.params.first;
      expect(cutoff.curve, FxParamCurve.exponential);
      expect(cutoff.valueAt(0.5), closeTo(600, 1e-9));
      expect(() => cutoff.positionOf(0.5), throwsStateError);
    });
  });

  group('encode / decode', () {
    test('round-trips type order and pads params to the engine width', () {
      final chain = [
        BuiltInEffect(type: TrackEffectType.filter),
        // A 3-value chain (the 4th param is omitted) must round-trip padded
        // with the type's own default for the trailing slot.
        BuiltInEffect(
          type: TrackEffectType.delay,
          params: const [0.3, 0.42, 0.5],
        ),
      ];

      final decoded = decodeTrackEffects(encodeTrackEffects(chain));

      expect(decoded.map((e) => (e as BuiltInEffect).type), [
        TrackEffectType.filter,
        TrackEffectType.delay,
      ]);
      expect(
        (decoded[0] as BuiltInEffect).params,
        TrackEffectType.filter.defaultParams,
      );
      expect((decoded[1] as BuiltInEffect).params, [
        0.3,
        0.42,
        0.5,
        for (var i = 3; i < kTrackEffectParams; i++) 0,
      ]);
    });

    test('reads a chain written by the engine serializer (wire-format '
        'compat)', () {
      final engineEncoded = engine.encodeTrackEffects([
        engine.BuiltInEffect(type: engine.TrackEffectType.reverb),
        engine.BuiltInEffect(type: engine.TrackEffectType.octaver),
      ]);

      final decoded = decodeTrackEffects(engineEncoded);

      expect(decoded.map((e) => (e as BuiltInEffect).type), [
        TrackEffectType.reverb,
        TrackEffectType.octaver,
      ]);
    });

    test('malformed input decodes to an empty chain', () {
      expect(decodeTrackEffects(null), isEmpty);
      expect(decodeTrackEffects(''), isEmpty);
      expect(decodeTrackEffects('not json'), isEmpty);
    });
  });

  group('TrackEffect', () {
    test('defaults params to the type defaults', () {
      expect(
        BuiltInEffect(type: TrackEffectType.drive).params,
        TrackEffectType.drive.defaultParams,
      );
    });

    test('value equality is by type and params', () {
      expect(
        BuiltInEffect(type: TrackEffectType.drive),
        BuiltInEffect(type: TrackEffectType.drive),
      );
      expect(
        BuiltInEffect(type: TrackEffectType.drive),
        isNot(BuiltInEffect(type: TrackEffectType.filter)),
      );
    });

    test('copyWith to another type starts at its defaults', () {
      final fx = BuiltInEffect(
        type: TrackEffectType.delay,
        params: const [0.1, 0.2, 0.3, 0.4],
      );

      final swapped = fx.copyWith(type: TrackEffectType.echo);

      expect(swapped.type, TrackEffectType.echo);
      expect(swapped.params, TrackEffectType.echo.defaultParams);
      expect(fx.copyWith(params: const [0.4]).params.first, 0.4);
    });
  });

  group('PluginEffect (domain)', () {
    const ref = PluginRef(
      format: PluginFormat.clap,
      id: 'com.acme.reverb',
      version: 0x00010200,
    );

    test('value equality, copyWith, and typeCode', () {
      expect(const PluginEffect(ref: ref), const PluginEffect(ref: ref));
      expect(const PluginEffect(ref: ref).typeCode, 8);
      const other = PluginRef(format: PluginFormat.vst3, id: 'x');
      expect(const PluginEffect(ref: ref).copyWith(ref: other).ref, other);
      expect(
        const PluginEffect(ref: ref),
        isNot(const PluginEffect(ref: other)),
      );
    });

    test('loading is a distinct, copyable, equality-bearing flag (F5)', () {
      const base = PluginEffect(ref: ref);
      expect(base.loading, isFalse);
      final loading = base.copyWith(loading: true);
      expect(loading.loading, isTrue);
      expect(loading, isNot(base));
      // Clearing it (a resolved bind) restores equality.
      expect(loading.copyWith(loading: false), base);
    });

    test('PluginRef equality includes format, id, and version', () {
      expect(
        ref,
        const PluginRef(
          format: PluginFormat.clap,
          id: 'com.acme.reverb',
          version: 0x00010200,
        ),
      );
      expect(
        ref,
        isNot(
          const PluginRef(
            format: PluginFormat.vst3,
            id: 'com.acme.reverb',
            version: 0x00010200,
          ),
        ),
      );
      expect(
        ref,
        isNot(
          const PluginRef(
            format: PluginFormat.clap,
            id: 'other',
            version: 0x00010200,
          ),
        ),
      );
      expect(
        ref,
        isNot(
          const PluginRef(format: PluginFormat.clap, id: 'com.acme.reverb'),
        ),
      );
    });

    test('a domain plugin chain round-trips through the engine serializer', () {
      // Exercises the repo boundary mappers (_trackEffectToEngine /
      // _trackEffectFromEngine plugin arms + the format/version mapping) — a
      // format or version swap must survive encode -> decode unchanged.
      final chain = <TrackEffect>[
        BuiltInEffect(type: TrackEffectType.drive),
        const PluginEffect(ref: ref),
        const PluginEffect(
          ref: PluginRef(format: PluginFormat.vst3, id: 'TUID-HEX'),
        ),
      ];

      final decoded = decodeTrackEffects(encodeTrackEffects(chain));

      expect(decoded, chain);
      expect(decoded[1], isA<PluginEffect>());
      expect((decoded[1] as PluginEffect).ref.format, PluginFormat.clap);
      expect((decoded[2] as PluginEffect).ref.format, PluginFormat.vst3);
    });

    test('opaque state survives the engine-serializer round-trip', () {
      final chain = <TrackEffect>[
        const PluginEffect(ref: ref, state: 'YmxvYg=='),
      ];
      final decoded = decodeTrackEffects(encodeTrackEffects(chain));
      expect(decoded, chain);
      expect((decoded.single as PluginEffect).state, 'YmxvYg==');
    });

    test('paramValues survive the engine-serializer round-trip', () {
      final chain = <TrackEffect>[
        const PluginEffect(ref: ref, paramValues: {100: 0.25, 300: 0.9}),
      ];

      final decoded = decodeTrackEffects(encodeTrackEffects(chain));

      expect(decoded, chain);
      expect((decoded.single as PluginEffect).paramValues, {
        100: 0.25,
        300: 0.9,
      });
    });

    test(
      'paramValues and params participate in/are excluded from equality',
      () {
        const base = PluginEffect(ref: ref);
        // paramValues is persisted state — it counts toward equality.
        expect(
          const PluginEffect(ref: ref, paramValues: {100: 0.5}),
          isNot(base),
        );
        // params is transient metadata — Equatable props include it, so a card
        // can rebuild when it arrives, but it never persists.
        const withMeta = PluginEffect(
          ref: ref,
          params: [
            PluginParamInfo(
              id: 100,
              name: 'Gain',
              unit: 'dB',
              min: 0,
              max: 1,
              def: 0.5,
              stepCount: 0,
              flags: 0x01,
            ),
          ],
        );
        expect(encodeTrackEffects([withMeta]), encodeTrackEffects([base]));
      },
    );
  });

  group('enabled + slotId (R16/A9)', () {
    const ref = PluginRef(format: PluginFormat.clap, id: 'com.acme.reverb');

    test('default enabled=true, slotId=null on both subtypes', () {
      expect(BuiltInEffect(type: TrackEffectType.drive).enabled, isTrue);
      expect(BuiltInEffect(type: TrackEffectType.drive).slotId, isNull);
      expect(const PluginEffect(ref: ref).enabled, isTrue);
      expect(const PluginEffect(ref: ref).slotId, isNull);
    });

    test('copyWith threads both fields and preserves them by default', () {
      final builtIn = BuiltInEffect(
        type: TrackEffectType.delay,
        enabled: false,
        slotId: 's-1',
      );
      final tweaked = builtIn.copyWith(params: const [0.1, 0.2, 0.3, 0.4]);
      expect(tweaked.enabled, isFalse);
      expect(tweaked.slotId, 's-1');
      expect(builtIn.copyWith(enabled: true).enabled, isTrue);
      expect(builtIn.copyWith(slotId: 's-2').slotId, 's-2');

      const plugin = PluginEffect(ref: ref, enabled: false, slotId: 'p-1');
      final relinked = plugin.copyWith(name: 'Acme');
      expect(relinked.enabled, isFalse);
      expect(relinked.slotId, 'p-1');
    });

    test('equality includes both fields — two otherwise-identical effects '
        'with different ids are different entries (A9)', () {
      expect(
        BuiltInEffect(type: TrackEffectType.drive, slotId: 'a'),
        isNot(BuiltInEffect(type: TrackEffectType.drive, slotId: 'b')),
      );
      expect(
        BuiltInEffect(type: TrackEffectType.drive, enabled: false),
        isNot(BuiltInEffect(type: TrackEffectType.drive)),
      );
      expect(
        const PluginEffect(ref: ref, slotId: 'a'),
        isNot(const PluginEffect(ref: ref, slotId: 'b')),
      );
      expect(
        const PluginEffect(ref: ref, enabled: false),
        isNot(const PluginEffect(ref: ref)),
      );
    });

    test('both fields survive the boundary mappers in BOTH arms (the '
        'engine-serializer round-trip) [R16]', () {
      final chain = <TrackEffect>[
        BuiltInEffect(
          type: TrackEffectType.delay,
          enabled: false,
          slotId: 'built-in-1',
        ),
        const PluginEffect(ref: ref, enabled: false, slotId: 'plugin-1'),
      ];

      final decoded = decodeTrackEffects(encodeTrackEffects(chain));

      expect(decoded, chain);
      expect(decoded[0].enabled, isFalse);
      expect(decoded[0].slotId, 'built-in-1');
      expect(decoded[1].enabled, isFalse);
      expect(decoded[1].slotId, 'plugin-1');
    });

    test('legacy entries decode enabled=true with a null slotId', () {
      // A pre-FX-v3 wire chain: no enabled / slotId keys anywhere.
      final decoded = decodeTrackEffects(
        '[{"type":3,"params":[0.3,0.4,0.5,0]},'
        '{"type":8,"plugin":{"format":1,"id":"p","version":0}}]',
      );
      expect(decoded, hasLength(2));
      expect(decoded.every((e) => e.enabled), isTrue);
      expect(decoded.every((e) => e.slotId == null), isTrue);
    });

    test('default-valued fields are omitted from the wire (legacy-stable '
        'encoding)', () {
      final encoded = encodeTrackEffects([
        BuiltInEffect(type: TrackEffectType.drive),
      ]);
      expect(encoded, isNot(contains('enabled')));
      expect(encoded, isNot(contains('slotId')));
      expect(encoded, isNot(contains('placement')));
    });
  });

  group('placement (slice 3e)', () {
    const ref = PluginRef(format: PluginFormat.clap, id: 'com.acme.reverb');

    test('defaults to post on both subtypes and threads through copyWith', () {
      final builtIn = BuiltInEffect(type: TrackEffectType.drive);
      expect(builtIn.placement, FxPlacement.post);
      expect(const PluginEffect(ref: ref).placement, FxPlacement.post);
      expect(
        builtIn.copyWith(placement: FxPlacement.pre).placement,
        FxPlacement.pre,
      );
      // Preserved when copyWith names other fields.
      expect(
        builtIn
            .copyWith(placement: FxPlacement.pre)
            .copyWith(enabled: false)
            .placement,
        FxPlacement.pre,
      );
    });

    test('survives the boundary mappers in BOTH arms', () {
      // The engine mirror is a separate enum: a mapper that drops the field
      // would round-trip every entry as post and the bug would only show as
      // a Pre chain that stopped being recorded into the loop.
      final chain = <TrackEffect>[
        BuiltInEffect(
          type: TrackEffectType.delay,
          slotId: 'built-in-1',
          placement: FxPlacement.pre,
        ),
        const PluginEffect(
          ref: ref,
          slotId: 'plugin-1',
          placement: FxPlacement.pre,
        ),
      ];
      final decoded = decodeTrackEffects(encodeTrackEffects(chain));
      expect(decoded, chain);
      expect(decoded.map((e) => e.placement), [
        FxPlacement.pre,
        FxPlacement.pre,
      ]);
    });

    test('is part of entry equality', () {
      expect(
        BuiltInEffect(type: TrackEffectType.drive, placement: FxPlacement.pre),
        isNot(BuiltInEffect(type: TrackEffectType.drive)),
      );
      expect(
        const PluginEffect(ref: ref, placement: FxPlacement.pre),
        isNot(const PluginEffect(ref: ref)),
      );
    });

    test('partitionByPlacement is stable, and the identity on an already '
        'ordered chain', () {
      BuiltInEffect at(TrackEffectType type, FxPlacement placement) =>
          BuiltInEffect(type: type, placement: placement);
      final mixed = [
        at(TrackEffectType.drive, FxPlacement.post),
        at(TrackEffectType.filter, FxPlacement.pre),
        at(TrackEffectType.delay, FxPlacement.post),
        at(TrackEffectType.echo, FxPlacement.pre),
      ];
      final ordered = partitionByPlacement(mixed);
      expect(ordered.map((e) => (e as BuiltInEffect).type), [
        // Relative order preserved within each stage: reorder moves an entry
        // within its own stage, so re-partitioning must never permute one.
        TrackEffectType.filter,
        TrackEffectType.echo,
        TrackEffectType.drive,
        TrackEffectType.delay,
      ]);
      expect(partitionByPlacement(ordered), ordered);
      expect(fxPreCount(ordered), 2);
    });
  });

  group('fxChainFingerprint', () {
    const ref = PluginRef(format: PluginFormat.clap, id: 'p');

    test('an empty chain hashes to the FNV offset basis', () {
      expect(
        fxChainFingerprint(const <TrackEffect>[]),
        engine.FxFingerprint.offset,
      );
    });

    test('is deterministic for the same chain', () {
      final a = [BuiltInEffect(type: TrackEffectType.drive)];
      final b = [BuiltInEffect(type: TrackEffectType.drive)];
      expect(fxChainFingerprint(a), fxChainFingerprint(b));
    });

    test('is order-sensitive', () {
      final ab = [
        BuiltInEffect(type: TrackEffectType.drive),
        BuiltInEffect(type: TrackEffectType.reverb),
      ];
      expect(
        fxChainFingerprint(ab),
        isNot(fxChainFingerprint(ab.reversed.toList())),
      );
    });

    test('reflects a parameter change', () {
      final a = [
        BuiltInEffect(
          type: TrackEffectType.delay,
          params: const [0.3, 0, 0, 0],
        ),
      ];
      final b = [
        BuiltInEffect(
          type: TrackEffectType.delay,
          params: const [0.9, 0, 0, 0],
        ),
      ];
      expect(fxChainFingerprint(a), isNot(fxChainFingerprint(b)));
    });

    test('the per-slot enabled bit changes the hash (R16)', () {
      final enabled = [BuiltInEffect(type: TrackEffectType.drive)];
      final disabled = [
        BuiltInEffect(type: TrackEffectType.drive, enabled: false),
      ];
      expect(fxChainFingerprint(enabled), isNot(fxChainFingerprint(disabled)));
      // A plugin's enabled bit folds too.
      const pRef = PluginRef(format: PluginFormat.clap, id: 'p');
      expect(
        fxChainFingerprint(const [PluginEffect(ref: pRef)]),
        isNot(
          fxChainFingerprint(const [PluginEffect(ref: pRef, enabled: false)]),
        ),
      );
    });

    test('the chain-enabled flag changes the hash — but only for a NON-empty '
        'chain (D-FPEMPTY)', () {
      final chain = [BuiltInEffect(type: TrackEffectType.drive)];
      expect(
        fxChainFingerprint(chain),
        isNot(fxChainFingerprint(chain, chainEnabled: false)),
      );
      // Empty chains hash to the offset basis regardless of the flag: a
      // chain-disabled empty chain and an enabled empty chain are both dry.
      expect(
        fxChainFingerprint(const <TrackEffect>[], chainEnabled: false),
        engine.FxFingerprint.offset,
      );
    });

    test('slotId does NOT fold — sound identity, not entry identity (A9)', () {
      expect(
        fxChainFingerprint([
          BuiltInEffect(type: TrackEffectType.drive, slotId: 'a'),
        ]),
        fxChainFingerprint([
          BuiltInEffect(type: TrackEffectType.drive, slotId: 'b'),
        ]),
      );
    });

    test('a plugin entry folds in its type only (not host-owned params)', () {
      // Two plugins with different paramValues fingerprint the same — the
      // engine stores no plugin params in a_fx_param, so the fingerprint must
      // not either (it would never match the engine otherwise).
      final a = [
        const PluginEffect(ref: ref, paramValues: {1: 0.2}),
      ];
      final b = [
        const PluginEffect(ref: ref, paramValues: {1: 0.8}),
      ];
      expect(fxChainFingerprint(a), fxChainFingerprint(b));
      // But a plugin differs from a built-in.
      final builtIn = [BuiltInEffect(type: TrackEffectType.drive)];
      expect(fxChainFingerprint(a), isNot(fxChainFingerprint(builtIn)));
    });
  });

  group('shape', () {
    test('a built-in effect keeps its shape over a settings change, which '
        'equality still sees', () {
      final drive = BuiltInEffect(type: TrackEffectType.drive, slotId: 'a');
      final swept = drive.copyWith(params: [0.9, 0.1, 0.2, 0.3]);
      expect(swept, isNot(drive));
      expect(swept.shape, drive.shape);
      for (final changed in [
        drive.copyWith(type: TrackEffectType.reverb),
        drive.copyWith(enabled: false),
        drive.copyWith(slotId: 'b'),
        drive.copyWith(placement: FxPlacement.pre),
        drive.copyWith(channels: drive.channels.copyWith(level: 0.5)),
        drive.copyWith(
          rack: const FxRack(id: 'r', name: 'Rack'),
        ),
        drive.copyWith(module: 'Drive'),
        drive.copyWith(presetId: 'p'),
        drive.copyWith(variant: 'v'),
        drive.copyWith(source: const {'Drive': 0.5}),
      ]) {
        expect(changed.shape, isNot(drive.shape), reason: '$changed');
      }
    });

    test('a plugin keeps its shape over its values, metadata and state', () {
      const plugin = PluginEffect(
        ref: PluginRef(format: PluginFormat.clap, id: 'fx'),
      );
      final swept = plugin.copyWith(
        paramValues: const {0: 0.5},
        params: const [
          PluginParamInfo(
            id: 0,
            name: 'Gain',
            unit: 'dB',
            min: -12,
            max: 12,
            def: 0,
            stepCount: 0,
            flags: 0,
          ),
        ],
        state: 'AQ==',
      );
      expect(swept, isNot(plugin));
      expect(swept.shape, plugin.shape);
      for (final changed in [
        plugin.copyWith(
          ref: const PluginRef(format: PluginFormat.clap, id: 'other'),
        ),
        plugin.copyWith(name: 'Fx'),
        plugin.copyWith(unavailable: true),
        plugin.copyWith(unsupported: true),
        plugin.copyWith(versionChanged: true),
        plugin.copyWith(loading: true),
        plugin.copyWith(enabled: false),
        plugin.copyWith(slotId: 'b'),
        plugin.copyWith(placement: FxPlacement.pre),
        plugin.copyWith(channels: plugin.channels.copyWith(level: 0.5)),
        plugin.copyWith(
          rack: const FxRack(id: 'r', name: 'Rack'),
        ),
        plugin.copyWith(module: 'Fx'),
      ]) {
        expect(changed.shape, isNot(plugin.shape), reason: '$changed');
      }
    });
  });
}
