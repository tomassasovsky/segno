import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fx_catalogue/fx_catalogue.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:looper_repository/src/models/fx_chain_group.dart';
import 'package:segno_engine/segno_engine.dart' show FxRackEdge;

/// One module of the rack [rackId], or a standalone effect when [rackId] is
/// null. The slot id makes each entry addressable in an expectation.
BuiltInEffect _fx(
  String slot, {
  String? rackId,
  String rackName = 'Funk Wah',
  TrackEffectType type = TrackEffectType.delay,
  FxPlacement placement = FxPlacement.post,
  FxChannels channels = FxChannels.defaults,
  bool enabled = true,
}) => BuiltInEffect(
  type: type,
  slotId: slot,
  enabled: enabled,
  placement: placement,
  channels: channels,
  rack: rackId == null
      ? null
      : FxRack(id: rackId, name: rackName, art: 'guitar'),
);

List<String> _slots(List<TrackEffect> chain) => [
  for (final fx in chain) fx.slotId!,
];

void main() {
  test(
    'singleton channel write keeps simultaneous input and output choices',
    () {
      final group = fxChainGroups([_fx('single')]).single;
      const channels = FxChannels(
        input: FxChannelInput.monoSum,
        output: FxChannelOutput.mono,
        placement: 0.5,
        level: 0.25,
      );
      expect(fxGroupChannelWrites(group, channels), {0: channels});
    },
  );

  test("rack edges mark each rack's first and last entry and nothing "
      'else', () {
    final chain = [
      _fx('a'),
      _fx('b1', rackId: 'B'),
      _fx('b2', rackId: 'B'),
      _fx('b3', rackId: 'B'),
      _fx('c1', rackId: 'C'),
      _fx('d'),
      // Two racks back to back are two racks, not one.
      _fx('e1', rackId: 'E'),
      _fx('e2', rackId: 'E'),
    ];
    expect(fxRackEdges(chain), [
      FxRackEdge.none,
      FxRackEdge.first,
      FxRackEdge.none,
      FxRackEdge.last,
      FxRackEdge.only,
      FxRackEdge.none,
      FxRackEdge.first,
      FxRackEdge.last,
    ]);
    expect(fxRackEdges(const []), isEmpty);
  });

  test('removing a boundary module keeps the rack channel envelope', () {
    const channels = FxChannels(
      input: FxChannelInput.monoSum,
      output: FxChannelOutput.mono,
      placement: 0.5,
      level: 0.3,
    );
    final chain = fxSetGroupChannels(
      [
        _fx('a', rackId: 'rack'),
        _fx('b', rackId: 'rack'),
        _fx('c', rackId: 'rack'),
      ],
      0,
      3,
      channels,
    );
    for (final range in [(0, 1), (2, 3), (0, 2), (1, 3)]) {
      final kept = fxRemoveRange(chain, range.$1, range.$2);
      expect(fxChainGroups(kept).single.channels, channels);
      expect(kept.first.channels.input, FxChannelInput.monoSum);
      expect(kept.last.channels.level, 0.3);
    }
  });

  test('module reorder keeps rack channel processing at its boundaries', () {
    const channels = FxChannels(
      input: FxChannelInput.monoSum,
      output: FxChannelOutput.mono,
      placement: -0.5,
      level: 0.3,
    );
    final source = [
      _fx('before'),
      _fx('a', rackId: 'rack'),
      _fx('b', rackId: 'rack'),
      _fx('c', rackId: 'rack'),
      _fx('after'),
    ];
    final chain = fxSetGroupChannels(source, 1, 4, channels);
    for (final reordered in [
      fxOrderRackModules(chain, 'rack', ['c', 'a', 'b']),
      fxMoveWithinRack(chain, 'rack', 2, 0),
    ]) {
      expect(_slots(reordered), ['before', 'c', 'a', 'b', 'after']);
      expect(fxChainGroups(reordered)[1].channels, channels);
      expect(reordered[1].channels.input, FxChannelInput.monoSum);
      expect(reordered[1].channels.output, FxChannelOutput.stereo);
      expect(reordered[1].channels.level, 1);
      expect(reordered[2].channels, FxChannels.defaults);
      expect(reordered[3].channels.input, FxChannelInput.stereo);
      expect(reordered[3].channels.output, FxChannelOutput.mono);
      expect(reordered[3].channels.level, 0.3);
      expect(reordered.first, same(chain.first));
      expect(reordered.last, same(chain.last));
    }
  });

  group('fxChainGroups', () {
    test('an effect with no rack is a group of its own', () {
      final groups = fxChainGroups([_fx('a'), _fx('b')]);

      expect(groups, hasLength(2));
      expect(groups.every((g) => g.isRack), isFalse);
      expect(groups[1].start, 1);
    });

    test('consecutive modules sharing a rack id are one group', () {
      final groups = fxChainGroups([
        _fx('a', rackId: 'r1'),
        _fx('b', rackId: 'r1'),
        _fx('c', rackId: 'r1'),
      ]);

      expect(groups, hasLength(1));
      expect(groups.single.isRack, isTrue);
      expect(_slots(groups.single.entries), ['a', 'b', 'c']);
      expect(groups.single.end, 3);
    });

    test('two racks with the same NAME are two groups, because the id is '
        'what makes a rack', () {
      // The player can rename a rack to whatever another one is called; the
      // surfaces must still treat them as two instances.
      final groups = fxChainGroups([
        _fx('a', rackId: 'r1'),
        _fx('b', rackId: 'r2'),
      ]);

      expect(groups, hasLength(2));
      expect(groups.map((g) => g.rack!.id), ['r1', 'r2']);
    });

    test('a single effect between two racks does not join either', () {
      final groups = fxChainGroups([
        _fx('a', rackId: 'r1'),
        _fx('b'),
        _fx('c', rackId: 'r2'),
      ]);

      expect(groups.map((g) => g.rack?.id), ['r1', null, 'r2']);
      expect(groups.map((g) => g.start), [0, 1, 2]);
    });

    test('a rack is drawn bypassed only when every module is', () {
      final chain = [
        _fx('a', rackId: 'r1', enabled: false),
        _fx('b', rackId: 'r1', enabled: false),
      ];

      expect(fxChainGroups(chain).single.audible, isFalse);
      // Its own switch is still on: the modules are off on their own.
      expect(fxChainGroups(chain).single.isOn, isTrue);
      expect(
        fxChainGroups([chain.first, _fx('b', rackId: 'r1')]).single.audible,
        isTrue,
      );
    });
  });

  group('the rack switch (#1711)', () {
    List<TrackEffect> chain() => [
      _fx('a', rackId: 'r1'),
      _fx('b', rackId: 'r1', enabled: false),
      _fx('c', rackId: 'r2'),
      _fx('d'),
    ];

    test('a bypassed rack is off whatever its modules say', () {
      final off = fxWithRackEnabled(chain(), 'r1', enabled: false)!;

      final groups = fxChainGroups(off);
      expect(groups.map((g) => g.isOn), [false, true, true]);
      expect(groups.map((g) => g.audible), [false, true, true]);
      expect(off.map((fx) => fx.enabled), [true, false, true, true]);
      expect(off.map((fx) => fx.rack?.bypassed), [true, true, false, null]);
    });

    test('on restores the modules as they were', () {
      final off = fxWithRackEnabled(chain(), 'r1', enabled: false)!;

      expect(fxWithRackEnabled(off, 'r1', enabled: true), chain());
    });

    test('on and off touch only the rack switch, so a round trip is '
        'exact even with every module off', () {
      final silent = [
        _fx('a', rackId: 'r1', enabled: false),
        _fx('b', rackId: 'r1', enabled: false),
      ];

      final off = fxWithRackEnabled(silent, 'r1', enabled: false)!;
      expect(off.map((fx) => fx.enabled), [false, false]);
      expect(fxWithRackEnabled(off, 'r1', enabled: true), silent);
    });

    test('names no rack it does not hold', () {
      expect(fxWithRackEnabled(chain(), 'gone', enabled: false), isNull);
      // A standalone effect's slot id is not a rack id.
      expect(fxWithRackEnabled(chain(), 'd', enabled: false), isNull);
    });

    test('a rename keeps the switch', () {
      final off = fxWithRackEnabled(chain(), 'r1', enabled: false)!;

      expect(fxRenameRack(off, 'r1', 'Wah').first.rack?.bypassed, isTrue);
    });
  });

  group('fxSoleRack', () {
    test('is the rack a chain is end to end', () {
      expect(
        fxSoleRack([_fx('a', rackId: 'r1'), _fx('b', rackId: 'r1')])?.id,
        'r1',
      );
    });

    test('is null for none, several, or a standalone effect', () {
      expect(fxSoleRack(const []), isNull);
      expect(fxSoleRack([_fx('a')]), isNull);
      expect(
        fxSoleRack([_fx('a', rackId: 'r1'), _fx('b', rackId: 'r2')]),
        isNull,
      );
      expect(fxSoleRack([_fx('a', rackId: 'r1'), _fx('b')]), isNull);
    });
  });

  group('group channel handling', () {
    test('reads the input off the first module and the output side off the '
        'last', () {
      final groups = fxChainGroups([
        _fx(
          'a',
          rackId: 'r1',
          channels: const FxChannels(input: FxChannelInput.monoSum),
        ),
        _fx('b', rackId: 'r1'),
        _fx(
          'c',
          rackId: 'r1',
          channels: const FxChannels(
            output: FxChannelOutput.mono,
            placement: -0.5,
            level: 0.8,
          ),
        ),
      ]);

      expect(
        groups.single.channels,
        const FxChannels(
          input: FxChannelInput.monoSum,
          output: FxChannelOutput.mono,
          placement: -0.5,
          level: 0.8,
        ),
      );
    });

    test('fxSetGroupChannels writes the input to the first module and the '
        'output, balance and level to the last', () {
      final chain = [
        _fx('a', rackId: 'r1'),
        _fx('b', rackId: 'r1'),
        _fx('c', rackId: 'r1'),
      ];

      final written = fxSetGroupChannels(
        chain,
        0,
        3,
        const FxChannels(
          input: FxChannelInput.left,
          output: FxChannelOutput.mono,
          placement: 0.25,
          level: 0.5,
        ),
      );

      expect(written[0].channels.input, FxChannelInput.left);
      expect(written[0].channels.output, FxChannelOutput.stereo);
      expect(written[0].channels.level, 1);
      expect(written[2].channels.output, FxChannelOutput.mono);
      expect(written[2].channels.placement, 0.25);
      expect(written[2].channels.level, 0.5);
      expect(written[2].channels.input, FxChannelInput.stereo);
    });

    test('fxSetGroupChannels resets the modules in between, so a rack is '
        'transparent between its own pedals', () {
      // A middle module left carrying a level or a pan would attenuate and
      // shift the signal INSIDE the rack, which no accepted control offers.
      final chain = [
        _fx('a', rackId: 'r1'),
        _fx(
          'b',
          rackId: 'r1',
          channels: const FxChannels(
            output: FxChannelOutput.mono,
            placement: -1,
            level: 0.1,
          ),
        ),
        _fx('c', rackId: 'r1'),
      ];

      final written = fxSetGroupChannels(chain, 0, 3, FxChannels.defaults);

      expect(written[1].channels.isDefault, isTrue);
    });

    test('a one-entry group takes all four, which is the single effect', () {
      final written = fxSetGroupChannels(
        [_fx('a')],
        0,
        1,
        const FxChannels(input: FxChannelInput.right, level: 0.3),
      );

      expect(written.single.channels.input, FxChannelInput.right);
      expect(written.single.channels.level, 0.3);
    });

    test('fxGroupChannelWrites touches one entry for the input and one for '
        'the output side, and none when nothing changed', () {
      final chain = [
        _fx('a', rackId: 'r1'),
        _fx('b', rackId: 'r1'),
        _fx('c', rackId: 'r1'),
      ];
      final group = fxChainGroups(chain).single;

      expect(fxGroupChannelWrites(group, FxChannels.defaults), isEmpty);
      expect(
        fxGroupChannelWrites(
          group,
          const FxChannels(input: FxChannelInput.left),
        ).keys,
        [0],
      );
      expect(fxGroupChannelWrites(group, const FxChannels(level: 0.5)).keys, [
        2,
      ]);
    });

    test('applying fxGroupChannelWrites matches fxSetGroupChannels on a rack '
        'whose middle is at defaults', () {
      // The surface uses the targeted writes and preset recall uses the whole
      // rewrite; this is the proof that they are the same rule.
      final chain = [
        _fx('a', rackId: 'r1'),
        _fx('b', rackId: 'r1'),
        _fx('c', rackId: 'r1'),
      ];
      const channels = FxChannels(
        input: FxChannelInput.monoSum,
        output: FxChannelOutput.mono,
        placement: -0.25,
        level: 0.6,
      );

      final writes = fxGroupChannelWrites(
        fxChainGroups(chain).single,
        channels,
      );
      final applied = [
        for (var i = 0; i < chain.length; i++)
          if (writes[i] case final c?)
            chain[i].copyWith(channels: c)
          else
            chain[i],
      ];

      expect(applied, fxSetGroupChannels(chain, 0, 3, channels));
    });

    test('the group channels and the write are inverses', () {
      const channels = FxChannels(
        input: FxChannelInput.monoSum,
        output: FxChannelOutput.mono,
        placement: 0.75,
        level: 0.4,
      );
      final chain = [_fx('a', rackId: 'r1'), _fx('b', rackId: 'r1')];

      final written = fxSetGroupChannels(chain, 0, 2, channels);

      expect(fxChainGroups(written).single.channels, channels);
    });
  });

  group('fxOrderGroups', () {
    test('puts the groups in the order the ids name', () {
      final chain = [_fx('a', rackId: 'r1'), _fx('b', rackId: 'r1'), _fx('c')];

      expect(_slots(fxOrderGroups(chain, ['c', 'r1'])), ['c', 'a', 'b']);
    });

    test('refuses an order that does not name exactly the groups there', () {
      // A reorder draft is made on a chain a pedal can still change under it.
      // Committing a stale one would drop or duplicate whatever moved.
      final chain = [_fx('a'), _fx('b')];

      expect(fxOrderGroups(chain, ['a']), same(chain));
      expect(fxOrderGroups(chain, ['a', 'b', 'c']), same(chain));
      expect(fxOrderGroups(chain, ['a', 'a']), same(chain));
    });

    test('refuses an order that would carry a group across the stage '
        'boundary', () {
      final chain = [_fx('a', placement: FxPlacement.pre), _fx('b')];

      expect(fxOrderGroups(chain, ['b', 'a']), same(chain));
    });
  });

  group('fxOrderRackModules', () {
    test("puts one rack's modules in the order the slot ids name", () {
      final chain = [
        _fx('x'),
        _fx('a', rackId: 'r1'),
        _fx('b', rackId: 'r1'),
        _fx('c', rackId: 'r1'),
        _fx('z'),
      ];

      expect(_slots(fxOrderRackModules(chain, 'r1', ['c', 'a', 'b'])), [
        'x',
        'c',
        'a',
        'b',
        'z',
      ]);
    });

    test("refuses a list that does not name exactly that rack's modules", () {
      final chain = [_fx('a', rackId: 'r1'), _fx('b', rackId: 'r1')];

      expect(fxOrderRackModules(chain, 'r1', ['a']), same(chain));
      expect(fxOrderRackModules(chain, 'r1', ['a', 'z']), same(chain));
      expect(fxOrderRackModules(chain, 'r1', ['a', 'a']), same(chain));
      expect(fxOrderRackModules(chain, 'nope', ['a', 'b']), same(chain));
    });
  });

  group('fxGroupId', () {
    test('is the rack id for a rack and the slot id for a single effect', () {
      final groups = fxChainGroups([_fx('a', rackId: 'r1'), _fx('b')]);

      expect(groups.map(fxGroupId), ['r1', 'b']);
    });
  });

  group('fxRenameRack', () {
    test('renames every module of the rack and leaves its id alone', () {
      final chain = [_fx('a', rackId: 'r1'), _fx('b', rackId: 'r1')];

      final renamed = fxRenameRack(chain, 'r1', 'Verse');

      expect(renamed.map((fx) => fx.rack!.name), ['Verse', 'Verse']);
      expect(renamed.every((fx) => fx.rack!.id == 'r1'), isTrue);
      expect(renamed.every((fx) => fx.rack!.art == 'guitar'), isTrue);
    });

    test('leaves another rack and a standalone effect untouched', () {
      final chain = [
        _fx('a', rackId: 'r1'),
        _fx('b', rackId: 'r2', rackName: 'Chorus'),
        _fx('c'),
      ];

      final renamed = fxRenameRack(chain, 'r1', 'Verse');

      expect(renamed[1].rack!.name, 'Chorus');
      expect(renamed[2].rack, isNull);
    });
  });

  group('fxRemoveRange', () {
    test('removing a rack takes all of its modules', () {
      final chain = [
        _fx('a'),
        _fx('b', rackId: 'r1'),
        _fx('c', rackId: 'r1'),
        _fx('d'),
      ];

      expect(_slots(fxRemoveRange(chain, 1, 3)), ['a', 'd']);
    });

    test('removing one module keeps the rest of the rack', () {
      final chain = [
        _fx('a', rackId: 'r1'),
        _fx('b', rackId: 'r1'),
        _fx('c', rackId: 'r1'),
      ];

      final left = fxRemoveRange(chain, 1, 2);

      expect(_slots(left), ['a', 'c']);
      expect(fxChainGroups(left), hasLength(1));
    });

    test('an out-of-range span changes nothing', () {
      final chain = [_fx('a')];

      expect(fxRemoveRange(chain, 0, 9), same(chain));
      expect(fxRemoveRange(chain, 1, 1), same(chain));
    });
  });

  group('fxMoveGroup', () {
    test('moves a whole rack, modules and all', () {
      final chain = [_fx('a', rackId: 'r1'), _fx('b', rackId: 'r1'), _fx('c')];

      expect(_slots(fxMoveGroup(chain, 0, 1)), ['c', 'a', 'b']);
    });

    test('refuses to carry a group across the Pre/Post boundary', () {
      // The accepted design says reorder moves an effect within its stage and
      // the explicit switch is what moves it between them. A reorder that
      // silently re-staged an effect would change whether it is recorded.
      final chain = [_fx('a', placement: FxPlacement.pre), _fx('b')];

      expect(fxMoveGroup(chain, 0, 1), same(chain));
    });

    test('reorders freely inside one stage', () {
      final chain = [
        _fx('a', placement: FxPlacement.pre),
        _fx('b', placement: FxPlacement.pre),
        _fx('c'),
      ];

      expect(_slots(fxMoveGroup(chain, 1, 0)), ['b', 'a', 'c']);
    });

    test('an out-of-range or no-op move changes nothing', () {
      final chain = [_fx('a'), _fx('b')];

      expect(fxMoveGroup(chain, 0, 0), same(chain));
      expect(fxMoveGroup(chain, 0, 5), same(chain));
      expect(fxMoveGroup(chain, -1, 0), same(chain));
    });
  });

  group('fxMoveWithinRack', () {
    test('moves one module inside its rack', () {
      final chain = [
        _fx('a', rackId: 'r1'),
        _fx('b', rackId: 'r1'),
        _fx('c', rackId: 'r1'),
      ];

      expect(_slots(fxMoveWithinRack(chain, 'r1', 2, 0)), ['c', 'a', 'b']);
    });

    test('leaves the racks on either side where they were', () {
      final chain = [
        _fx('x', rackId: 'r0'),
        _fx('a', rackId: 'r1'),
        _fx('b', rackId: 'r1'),
        _fx('z', rackId: 'r2'),
      ];

      final moved = fxMoveWithinRack(chain, 'r1', 0, 1);

      expect(_slots(moved), ['x', 'b', 'a', 'z']);
    });

    test('an unknown rack changes nothing', () {
      final chain = [_fx('a', rackId: 'r1')];

      expect(fxMoveWithinRack(chain, 'nope', 0, 0), same(chain));
    });

    test("never splits a Dub Rack's parallel paths", () {
      // Doubler, Dub delay, Dub reverb, Ambience, Compressor, Parametric EQ,
      // Volume.
      final preset = FxPreset.tryParse(
        'Dub Rack',
        File('../fx_catalogue/assets/presets/Dub Rack/Dub FX 1.fxpreset')
            .readAsStringSync(),
      )!;
      final chain = [
        for (final (i, e) in fxRackEntries(preset).indexed)
          e.copyWith(
            slotId: '$i',
            rack: const FxRack(id: 'dub', name: 'Dub FX 1'),
          ),
      ];
      // The Compressor between the Dub reverb and the Ambience: refused.
      expect(fxMoveWithinRack(chain, 'dub', 4, 3), same(chain));
      expect(
        fxOrderRackModules(chain, 'dub', ['0', '1', '2', '4', '3', '5', '6']),
        same(chain),
      );
      // Within the paths, or around them, the modules move.
      expect(_slots(fxMoveWithinRack(chain, 'dub', 3, 0)), [
        '3',
        '0',
        '1',
        '2',
        '4',
        '5',
        '6',
      ]);
      expect(_slots(fxMoveWithinRack(chain, 'dub', 4, 0)), [
        '4',
        '0',
        '1',
        '2',
        '3',
        '5',
        '6',
      ]);
    });

    test('a Dub Rack added into a Dub Rack joins its paths', () {
      final preset = FxPreset.tryParse(
        'Dub Rack',
        File('../fx_catalogue/assets/presets/Dub Rack/Dub FX 1.fxpreset')
            .readAsStringSync(),
      )!;
      List<BuiltInEffect> rack(String prefix) => [
        for (final (i, e) in fxRackEntries(preset).indexed)
          e.copyWith(
            slotId: '$prefix$i',
            rack: const FxRack(id: 'dub', name: 'Dub FX 1'),
          ),
      ];
      final joined = fxKeepPathsTogether([...rack('a'), ...rack('b')]);
      expect(_slots(joined), [
        'a0', 'a1', 'a2', 'a3', 'b0', 'b1', 'b2', 'b3', //
        'a4', 'a5', 'a6', 'b4', 'b5', 'b6',
      ]);
      // The joined rack still reorders: its Compressor and EQ swap.
      expect(_slots(fxMoveWithinRack(joined, 'dub', 8, 9)).sublist(8), [
        'a5',
        'a4',
        'a6',
        'b4',
        'b5',
        'b6',
      ]);
    });

    test('a swap inside the paths of a Dub Rack leaves them one section', () {
      final preset = FxPreset.tryParse(
        'Dub Rack',
        File('../fx_catalogue/assets/presets/Dub Rack/Dub FX 1.fxpreset')
            .readAsStringSync(),
      )!;
      final chain = [
        for (final (i, e) in fxRackEntries(preset).indexed)
          e.copyWith(
            slotId: '$i',
            rack: const FxRack(id: 'dub', name: 'Dub FX 1'),
          ),
      ];
      final next = fxSwapEntry(chain, '1', _fx('n'));
      expect(_slots(next), ['0', '2', '3', 'n', '4', '5', '6']);
      expect(next.every((fx) => fx.rack?.id == 'dub'), isTrue);
    });
  });

  group('fxSetGroupPlacement', () {
    test('moves every module of the rack, never half of it', () {
      // Half a rack on either side of the loop player is not a state any
      // accepted surface can draw, let alone one the player asked for.
      final chain = [_fx('a', rackId: 'r1'), _fx('b', rackId: 'r1')];

      final moved = fxSetGroupPlacement(chain, 0, 2, FxPlacement.pre);

      expect(moved.every((fx) => fx.placement == FxPlacement.pre), isTrue);
    });

    test('lands the moved rack at the END of its new stage, not where it '
        'stood', () {
      // The accepted design's own words. A switch that dropped an instance
      // into the middle of the other stage would be reordering it as well as
      // re-staging it, and reorder is a separate, cancellable surface.
      final chain = [
        _fx('a', placement: FxPlacement.pre),
        _fx('b', placement: FxPlacement.pre),
        _fx('c'),
      ];

      final moved = fxSetGroupPlacement(chain, 0, 1, FxPlacement.post);

      expect(_slots(moved), ['b', 'c', 'a']);
      expect(fxPreCount(moved), 1);
    });

    test(
      're-partitions the chain so the moved rack lands at its stage end',
      () {
        final chain = [
          _fx('a', placement: FxPlacement.pre),
          _fx('b', rackId: 'r1'),
          _fx('c', rackId: 'r1'),
          _fx('d'),
        ];

        final moved = fxSetGroupPlacement(chain, 1, 3, FxPlacement.pre);

        expect(_slots(moved), ['a', 'b', 'c', 'd']);
        expect(fxPreCount(moved), 3);
      },
    );
  });

  group('persistence', () {
    test('a rack survives encode and decode', () {
      final chain = [_fx('a', rackId: 'r1'), _fx('b', rackId: 'r1'), _fx('c')];

      final back = decodeTrackEffects(encodeTrackEffects(chain));

      expect(back[0].rack, back[1].rack);
      expect(back[0].rack!.id, 'r1');
      expect(back[0].rack!.name, 'Funk Wah');
      expect(back[0].rack!.art, 'guitar');
      expect(back[2].rack, isNull);
      expect(fxChainGroups(back), hasLength(2));
    });

    test('a saved hidden level is dropped, the rest of its channels stays', () {
      final chain = [
        _fx('a', rackId: 'r1'),
        _fx(
          'b',
          rackId: 'r1',
          channels: const FxChannels(
            output: FxChannelOutput.mono,
            placement: 0.25,
            level: 3.98,
          ),
        ),
      ];

      final back = decodeTrackEffects(encodeTrackEffects(chain));

      expect(
        fxChainGroups(back).single.channels,
        const FxChannels(output: FxChannelOutput.mono, placement: 0.25),
      );
    });

    test('an entry with no rack encodes no rack key at all', () {
      expect(encodeTrackEffects([_fx('a')]), isNot(contains('rack')));
    });

    test('renaming a rack does not change the chain fingerprint', () {
      // The fingerprint is sound identity. A rename that moved it would
      // invalidate the wet cache and re-render every take the rack is
      // printed into, for a change nobody can hear.
      final chain = [_fx('a', rackId: 'r1')];

      expect(
        fxChainFingerprint(fxRenameRack(chain, 'r1', 'Verse')),
        fxChainFingerprint(chain),
      );
    });
  });

  group('fxRackFromPreset', () {
    test('finds the rack whose every module came from the preset', () {
      final chain = [
        _fx('single'),
        _fx('a1', rackId: 'A').copyWith(presetId: 'p'),
        _fx('a2', rackId: 'A').copyWith(presetId: 'p'),
        // A rack with one module from elsewhere is not that preset's rack.
        _fx('b1', rackId: 'B').copyWith(presetId: 'p'),
        _fx('b2', rackId: 'B'),
      ];

      expect(fxRackFromPreset(chain, 'p')!.rack!.id, 'A');
      expect(fxRackFromPreset(chain.sublist(3), 'p'), isNull);
      expect(fxRackFromPreset(chain, 'other'), isNull);
    });
  });

  group('one line of pedals', () {
    List<String?> racks(List<TrackEffect> chain) => [
      for (final fx in chain) fx.rack?.id,
    ];
    // a [B: b1 b2 b3] c
    final chain = [
      _fx('a'),
      _fx('b1', rackId: 'B'),
      _fx('b2', rackId: 'B'),
      _fx('b3', rackId: 'B'),
      _fx('c'),
    ];

    for (final (label, at, slots, rackIds) in [
      (
        'inside a rack joins it',
        2,
        'a b1 n b2 b3 c',
        [null, 'B', 'B', 'B', 'B', null],
      ),
      (
        'at a rack edge stays single',
        1,
        'a n b1 b2 b3 c',
        [null, null, 'B', 'B', 'B', null],
      ),
      (
        'at the end stays single',
        5,
        'a b1 b2 b3 c n',
        [null, 'B', 'B', 'B', null, null],
      ),
    ]) {
      test('an insert $label', () {
        final next = fxInsertAt(chain, at, [_fx('n')]);
        expect(_slots(next).join(' '), slots);
        expect(racks(next), rackIds);
      });
    }

    test('an insert at either end of a chain that is one rack joins it', () {
      final rack = chain.sublist(1, 4);
      expect(racks(fxInsertAt(rack, 0, [_fx('n')])), ['B', 'B', 'B', 'B']);
      expect(racks(fxInsertAt(rack, 3, [_fx('n')])), ['B', 'B', 'B', 'B']);
    });

    test('an insert takes the placement of the entry before it', () {
      final split = [_fx('p', placement: FxPlacement.pre), _fx('q')];
      expect(fxInsertAt(split, 1, [_fx('n')])[1].placement, FxPlacement.pre);
      expect(fxInsertAt(split, 0, [_fx('n')])[0].placement, FxPlacement.pre);
      expect(fxInsertAt(split, 2, [_fx('n')])[2].placement, FxPlacement.post);
    });

    for (final (label, slot, to, slots, rackIds) in [
      (
        'into a rack joins it',
        'a',
        2,
        'b1 b2 a b3 c',
        ['B', 'B', 'B', 'B', null],
      ),
      (
        'to the edge of its rack stays in it',
        'b1',
        3,
        'a b2 b3 b1 c',
        [null, 'B', 'B', 'B', null],
      ),
      (
        'away from its rack leaves it',
        'b1',
        4,
        'a b2 b3 c b1',
        [null, 'B', 'B', null, null],
      ),
      (
        'beside a rack stays single',
        'c',
        1,
        'a c b1 b2 b3',
        [null, null, 'B', 'B', 'B'],
      ),
    ]) {
      test('a move $label', () {
        final next = fxMoveEntry(chain, slot, to);
        expect(_slots(next).join(' '), slots);
        expect(racks(next), rackIds);
      });
    }

    test('the only module of a rack takes the rack along', () {
      final one = [_fx('a'), _fx('b', rackId: 'B'), _fx('c')];
      expect(racks(fxMoveEntry(one, 'b', 2)), [null, null, 'B']);
    });

    test('a move nowhere, or of an entry that is gone, is the same chain', () {
      expect(fxMoveEntry(chain, 'b2', 2), same(chain));
      expect(fxMoveEntry(chain, 'gone', 0), same(chain));
      expect(fxMoveEntry(chain, 'a', 5), same(chain));
    });

    test('a move across the loop player takes the side it lands on', () {
      final split = [_fx('p', placement: FxPlacement.pre), _fx('q'), _fx('r')];
      expect(fxMoveEntry(split, 'p', 2)[2].placement, FxPlacement.post);
      expect(fxMoveEntry(split, 'r', 0)[0].placement, FxPlacement.pre);
      // On the boundary it keeps its own.
      expect(fxMoveEntry(split, 'r', 1)[1].placement, FxPlacement.post);
    });

    test('a rack keeps its channel handling as modules come and go', () {
      const channels = FxChannels(
        input: FxChannelInput.monoSum,
        output: FxChannelOutput.mono,
        placement: 0.5,
        level: 0.25,
      );
      final set = fxSetGroupChannels(chain, 1, 4, channels);
      FxChannels ofRack(List<TrackEffect> chain) =>
          fxChainGroups(chain).firstWhere((g) => g.isRack).channels;

      final left = fxMoveEntry(set, 'b3', 4);
      expect(ofRack(left), channels);
      expect(left.last.channels, FxChannels.defaults);
      expect(ofRack(fxMoveEntry(set, 'a', 2)), channels);
      expect(ofRack(fxInsertAt(set, 2, [_fx('n')])), channels);
    });

    test('a swap takes the place, rack, side and channels', () {
      const channels = FxChannels(level: 0.5);
      final from = [
        _fx('a'),
        _fx('b', rackId: 'B', placement: FxPlacement.pre, channels: channels),
      ];
      final next = fxSwapEntry(from, 'b', _fx('n'));
      expect(_slots(next), ['a', 'n']);
      expect(next.last.rack?.id, 'B');
      expect(next.last.placement, FxPlacement.pre);
      expect(next.last.channels, channels);
      expect(fxSwapEntry(from, 'gone', _fx('n')), same(from));
    });

    test('a swap in a silent rack sounds, and nothing else does', () {
      for (final bypassed in [true, false]) {
        final rack = FxRack(id: 'R', name: 'R', bypassed: bypassed);
        BuiltInEffect one(String slot, {bool on = true}) => BuiltInEffect(
          type: TrackEffectType.delay,
          slotId: slot,
          enabled: on,
          rack: rack,
        );
        // Silent by its switch, or by those of its modules.
        final from = fxSetGroupChannels(
          [one('a', on: bypassed), one('b', on: false), one('c', on: false)],
          0,
          3,
          const FxChannels(level: 4),
        );
        final next = fxSwapEntry(from, 'c', _fx('n'));
        expect(
          [
            for (final fx in next)
              if (fx.effectiveEnabled) fx.slotId,
          ],
          ['n'],
        );
        expect(fxChainGroups(next).single.channels.level, 1);
        expect(fxRestored(from, next, after: next), from);
      }
    });

    test('an undo puts the order back and keeps what was set since', () {
      final moved = fxMoveEntry(chain, 'b1', 4);
      final since = [
        for (final fx in moved)
          if (fx.slotId == 'b1' && fx is BuiltInEffect)
            fx.copyWith(enabled: false)
          else if (fx.slotId != 'c')
            fx,
      ];
      final back = fxRestored(chain, since, after: moved);
      expect(_slots(back), _slots(chain));
      expect(racks(back), racks(chain));
      expect(back[1].enabled, isFalse);
    });

    test('an undo keeps the switch and level a rack was given since', () {
      final moved = fxMoveEntry(chain, 'b1', 3);
      final group = fxChainGroups(moved).firstWhere((g) => g.isRack);
      const channels = FxChannels(level: 0.25);
      final since = [
        for (final fx in fxSetGroupChannels(
          moved,
          group.start,
          group.end,
          channels,
        ))
          if (fx.rack case final rack?)
            fx.inRack(rack.copyWith(bypassed: true))
          else
            fx,
      ];
      final back = fxRestored(chain, since, after: moved);
      expect(_slots(back), _slots(chain));
      final rack = fxChainGroups(back).firstWhere((g) => g.isRack);
      expect(rack.entries.map((fx) => fx.rack!.bypassed), everyElement(isTrue));
      expect(rack.channels, channels);
    });
  });

  group('a silent rack and an entry from outside it', () {
    // a [B, off, level 4: b1 on, b2 off, b3 on] c
    const loud = FxChannels(level: 4);
    const off = FxRack(id: 'B', name: 'Off', bypassed: true);
    final chain = [
      _fx('a'),
      _fx('b1').inRack(off),
      _fx('b2').copyWith(enabled: false).inRack(off),
      _fx('b3', channels: loud).inRack(off),
      _fx('c'),
    ];
    List<String> lit(List<TrackEffect> chain) => [
      for (final fx in chain)
        if (fx.effectiveEnabled) fx.slotId!,
    ];
    FxChainGroup rackOf(List<TrackEffect> chain) =>
        fxChainGroups(chain).firstWhere((g) => g.isRack);

    for (final (label, slot, to) in [
      ('into it', 'c', 2),
      ('out of it, off', 'b1', 4),
      ('within it', 'b1', 2),
      ('beside it', 'c', 1),
    ]) {
      test('a move $label changes what no pedal does', () {
        final next = fxMoveEntry(chain, slot, to);
        expect(lit(next), unorderedEquals(['a', 'c']));
      });
    }

    test('the rack that takes an entry in is on, without its level', () {
      final rack = rackOf(fxMoveEntry(chain, 'c', 2));
      expect(rack.length, 4);
      expect(rack.isOn, isTrue);
      expect(rack.entries.map((fx) => fx.rack!.bypassed), everyElement(false));
      expect(rack.channels, FxChannels.defaults);
    });

    test('an entry that leaves it takes neither its switch nor its level', () {
      final next = fxMoveEntry(chain, 'b3', 4);
      expect(next.last.rack, isNull);
      expect(next.last.enabled, isFalse);
      expect(next.last.channels, FxChannels.defaults);
      expect(rackOf(next).isOn, isFalse);
      expect(rackOf(next).channels, loud);
    });

    test('so does one whose every pedal is off by its own switch', () {
      final quiet = [
        for (final fx in chain)
          if (fx.rack != null)
            fx.copyWith(enabled: false).inRack(off.copyWith(bypassed: false))
          else
            fx,
      ];
      final next = fxMoveEntry(quiet, 'c', 2);
      expect(lit(next), ['a', 'c']);
      expect(rackOf(next).channels, FxChannels.defaults);
    });

    test('an insert inside it sounds, alone', () {
      final next = fxInsertAt(chain, 2, [_fx('n')]);
      expect(lit(next), ['a', 'n', 'c']);
      expect(rackOf(next).channels, FxChannels.defaults);
    });

    test('an insert at its end stays out when it is the whole chain', () {
      final next = fxInsertAt(chain.sublist(1, 4), 3, [_fx('n')]);
      expect(lit(next), ['n']);
      expect(next.last.rack, isNull);
      expect(rackOf(next).isOn, isFalse);
      expect(rackOf(next).channels, loud);
    });

    test('an undo puts back the switches and the level', () {
      final moved = fxMoveEntry(chain, 'c', 2);
      expect(fxRestored(chain, moved, after: moved), chain);
      final left = fxMoveEntry(chain, 'b1', 4);
      expect(fxRestored(chain, left, after: left), chain);
    });
  });

  group('a chain under one name', () {
    test('becomes one rack, keeping the identity of its first', () {
      final named = fxNamed(
        [_fx('a'), _fx('b', rackId: 'B'), _fx('c', rackId: 'C')],
        'Warm room',
        art: 'mine',
      );
      expect(_slots(named), ['a', 'b', 'c']);
      final rack = fxSoleRack(named)!;
      expect((rack.id, rack.name, rack.art), ('B', 'Warm room', 'mine'));
    });

    test('keeps the level and the switch of a rack', () {
      final off = [
        for (final fx in [
          _fx('a', rackId: 'A'),
          _fx('b', rackId: 'A', channels: const FxChannels(level: 0.5)),
        ])
          fx.inRack(fx.rack!.copyWith(bypassed: true)),
      ];
      final named = fxNamed(off, 'Warm room');
      expect(fxSoleRack(named)!.bypassed, isTrue);
      expect(named.map((fx) => fx.channels.level), [1, 0.5]);
    });

    test('keeps a rack that was off silent among others', () {
      final chain = [
        _fx('a'),
        _fx(
          'b',
          rackId: 'B',
        ).inRack(const FxRack(id: 'B', name: 'Off', bypassed: true)),
        _fx('c', channels: const FxChannels(level: 0.5)),
      ];
      final named = fxNamed(chain, 'Warm room');
      expect(fxSoleRack(named)!.name, 'Warm room');
      expect(named.map((fx) => fx.effectiveEnabled), [true, false, true]);
      expect(named.map((fx) => fx.channels.level), [1, 1, 0.5]);
    });

    test('with a level one rack cannot hold stays as it is', () {
      const quiet = FxChannels(level: 0.5);
      for (final chain in [
        [_fx('a', channels: quiet), _fx('b')],
        [_fx('a'), _fx('b', channels: quiet, enabled: false)],
      ]) {
        expect(fxNamed(chain, 'Warm room'), same(chain));
      }
    });

    test('on both sides of the loop player stays as it is', () {
      final chain = [_fx('a', placement: FxPlacement.pre), _fx('b')];
      expect(fxNamed(chain, 'Warm room'), same(chain));
      expect(fxNamed(const [], 'Warm room'), isEmpty);
    });
  });
}
