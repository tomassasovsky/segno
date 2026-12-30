import 'package:controller_repository/src/midi_mapping.dart';
import 'package:controller_repository/src/midi_mapping_engine.dart';
import 'package:controller_repository/src/midi_protocol.dart';
import 'package:controller_source/controller_source.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  MidiSource source({
    ControllerSourceKind kind = ControllerSourceKind.midiNote,
    MidiProtocol protocol = MidiProtocol.standard,
  }) => MidiSource(
    device: 'device-a',
    kind: kind,
    number: 21,
    channel: 2,
    protocol: protocol,
  );

  MidiControlEvent event(MidiSource source, int value, {int? delta}) =>
      MidiControlEvent(
        source: source,
        value: value,
        maximum: 127,
        delta: delta,
      );

  MidiMapping mapping(
    String id,
    MidiSource source,
    MidiBehavior behavior,
    List<MidiControl> controls,
  ) => MidiMapping(
    id: id,
    source: source,
    behavior: behavior,
    controls: controls,
  );

  test('ordinary supersession preserves toggle latch and source contact', () {
    final note = source();
    final engine = MidiMappingEngine(read: (_) => .4, step: (_) => .01)
      ..setMappings(
        MidiMappingSet(
          mappings: [
            mapping('m', note, MidiBehavior.toggle, [
              MidiParameterControl(key: 'decay', low: .2, high: .8),
            ]),
          ],
        ),
      );
    final press = engine.prepare(event(note, 127)).single;
    engine
      ..settle(press, {0})
      ..supersedeParameterClaims({'decay'});
    expect(engine.prepare(event(note, 127)), isEmpty);
    expect(engine.prepare(event(note, 0)), isEmpty);
    final fresh = engine.prepare(event(note, 127)).single;
    expect((fresh.operations.single as MidiParameterWrite).value, .2);
  });

  test('ordinary supersession forgets held cleanup only for its target', () {
    final note = source();
    final engine = MidiMappingEngine(read: (_) => .4, step: (_) => .01)
      ..setMappings(
        MidiMappingSet(
          mappings: [
            mapping('m', note, MidiBehavior.momentary, [
              MidiParameterControl(key: 'decay', low: 0, high: .75),
              MidiParameterControl(key: 'sibling', low: .2, high: .8),
            ]),
          ],
        ),
      );
    final press = engine.prepare(event(note, 127)).single;
    engine
      ..settle(press, {0, 1})
      ..supersedeParameterClaims({'decay'});
    expect(engine.prepare(event(note, 127)), isEmpty);
    final release = engine.prepare(event(note, 0)).single;
    expect(release.operations.map((op) => op.key), ['sibling']);
    engine.settle(release, {1});
    expect(engine.retryCleanup(), isEmpty);
    final fresh = engine.prepare(event(note, 127)).single;
    expect(fresh.operations.map((op) => op.key), ['decay', 'sibling']);
  });

  test(
    'superseded prepared effects cannot recreate a claim on late settle',
    () {
      final note = source();
      final engine = MidiMappingEngine(read: (_) => .4, step: (_) => .01)
        ..setMappings(
          MidiMappingSet(
            mappings: [
              mapping('m', note, MidiBehavior.momentary, [
                MidiParameterControl(key: 'decay', low: 0, high: .75),
              ]),
            ],
          ),
        );
      final press = engine.prepare(event(note, 127)).single;
      engine
        ..supersedeParameterClaims({'decay'})
        ..settle(press, {0});
      expect(engine.prepare(event(note, 0)), isEmpty);
      expect(engine.retire(), isEmpty);
    },
  );

  test(
    'target replacement forgets cleanup but preserves other rows and contact',
    () {
      final note = source();
      final engine = MidiMappingEngine(read: (_) => .5, step: (_) => .01)
        ..setMappings(
          MidiMappingSet(
            mappings: [
              mapping('m', note, MidiBehavior.momentary, [
                MidiParameterControl(key: 'pair', low: .2, high: .8),
                MidiParameterControl(key: 'track', low: .3, high: .7),
              ]),
            ],
          ),
        );
      final press = engine.prepare(event(note, 127)).single;
      engine
        ..settle(press, {0, 1})
        ..invalidateTargets({'pair'});
      expect(engine.prepare(event(note, 127)), isEmpty);
      final release = engine.prepare(event(note, 0)).single;
      expect(release.operations.map((op) => op.key), ['track']);
      engine.settle(release, {1});
      expect(engine.retryCleanup(), isEmpty);
      final fresh = engine.prepare(event(note, 127)).single;
      expect(fresh.operations.map((op) => op.key), ['pair', 'track']);
    },
  );

  test('target replacement forgets retired and refused cleanup', () {
    final note = source();
    final engine = MidiMappingEngine(read: (_) => .5, step: (_) => .01)
      ..setMappings(
        MidiMappingSet(
          mappings: [
            mapping('m', note, MidiBehavior.momentary, [
              MidiParameterControl(key: 'pair', low: .2, high: .8),
            ]),
          ],
        ),
      );
    final press = engine.prepare(event(note, 127)).single;
    engine.settle(press, {0});
    expect(engine.retire(), hasLength(1));
    engine.invalidateTargets({'pair'});
    expect(engine.retryCleanup(), isEmpty);
  });

  test('a toggle whose owner turned it off asks for on again, unless its '
      'mapping has other controls', () {
    var asksOn = false;
    for (final (low, high) in [(0.0, 1.0), (1.0, 0.0)]) {
      for (final others in [0, 1]) {
        asksOn = false;
        final note = source();
        final engine =
            MidiMappingEngine(
              read: (_) => .5,
              step: (_) => .01,
              asksOn: (key) => asksOn && key == 'chain',
            )..setMappings(
              MidiMappingSet(
                mappings: [
                  mapping('m', note, MidiBehavior.toggle, [
                    MidiParameterControl(key: 'chain', low: low, high: high),
                    for (var i = 0; i < others; i++)
                      MidiParameterControl(
                        key: 'other$i',
                        low: high,
                        high: low,
                      ),
                  ]),
                ],
              ),
            );
        double press({bool accepted = true}) {
          final proposal = engine.prepare(event(note, 127)).single;
          engine
            ..settle(proposal, accepted ? {0, 1} : {})
            ..prepare(event(note, 0));
          return (proposal.operations.first as MidiParameterWrite).value;
        }

        while (press() < .5) {}
        asksOn = true;
        if (others == 0) {
          expect(press(accepted: false), 1);
          expect(press(), 1);
          asksOn = false;
        }
        expect(press(), 0);
      }
    }
  });

  test('refused press never creates a held action or release', () {
    final note = source();
    final engine = MidiMappingEngine(read: (_) => 0.5, step: (_) => 0.01)
      ..setMappings(
        MidiMappingSet(
          mappings: [
            mapping('m', note, MidiBehavior.momentary, [
              MidiActionControl(key: 'undo'),
            ]),
          ],
        ),
      );
    final press = engine.prepare(event(note, 100)).single;
    expect(press.operations.single, isA<MidiActionRun>());
    engine.settle(press, {});
    expect(engine.prepare(event(note, 0)), isEmpty);
    expect(engine.retryCleanup(), isEmpty);
  });

  test('accepted hold survives refused release and retries by generation', () {
    final note = source();
    final engine = MidiMappingEngine(read: (_) => 0.5, step: (_) => 0.01)
      ..setMappings(
        MidiMappingSet(
          mappings: [
            mapping('m', note, MidiBehavior.momentary, [
              MidiActionControl(key: 'undo'),
              MidiParameterControl(key: 'gain', low: 0.2, high: 0.8),
            ]),
          ],
        ),
      );
    final press = engine.prepare(event(note, 100)).single;
    engine.settle(press, {0, 1});
    final release = engine.prepare(event(note, 0)).single;
    expect(release.operations, [
      isA<MidiActionEnd>(),
      isA<MidiParameterWrite>(),
    ]);
    engine.settle(release, {0});
    final retry = engine.retryCleanup().single;
    expect(retry.operations.single, isA<MidiParameterWrite>());
    final write = retry.operations.single as MidiParameterWrite;
    expect((write.held, write.cleanup, write.value), (false, true, 0.2));
    engine.settle(retry, {1});
    expect(engine.retryCleanup(), isEmpty);
  });

  test(
    'release proposes cleanup even when target read becomes unavailable',
    () {
      final note = source();
      var available = true;
      final engine =
          MidiMappingEngine(
            read: (_) => available ? 0.5 : null,
            step: (_) => 0.01,
          )..setMappings(
            MidiMappingSet(
              mappings: [
                mapping('m', note, MidiBehavior.momentary, [
                  MidiParameterControl(key: 'gain', low: 0.2, high: 0.8),
                ]),
              ],
            ),
          );
      final press = engine.prepare(event(note, 100)).single;
      engine.settle(press, {0});
      available = false;
      final release = engine.prepare(event(note, 0)).single;
      expect((release.operations.single as MidiParameterWrite).held, false);
      engine.settle(release, {});
      expect(engine.retryCleanup(), hasLength(1));
    },
  );

  test(
    'refused repress retains old cleanup, accepted repress supersedes it',
    () {
      final note = source();
      final engine = MidiMappingEngine(read: (_) => 0.5, step: (_) => 0.01)
        ..setMappings(
          MidiMappingSet(
            mappings: [
              mapping('m', note, MidiBehavior.momentary, [
                MidiParameterControl(key: 'gain', low: 0.2, high: 0.8),
              ]),
            ],
          ),
        );
      final first = engine.prepare(event(note, 100)).single;
      engine.settle(first, {0});
      final release = engine.prepare(event(note, 0)).single;
      engine.settle(release, {});
      final refusedRepress = engine.prepare(event(note, 100)).single;
      engine.settle(refusedRepress, {});
      final retry = engine.retryCleanup().single;
      expect((retry.operations.single as MidiParameterWrite).value, 0.2);
      final secondRelease = engine.prepare(event(note, 0)).single;
      engine.settle(secondRelease, {});
      final acceptedRepress = engine.prepare(event(note, 100)).single;
      engine.settle(acceptedRepress, {0});
      expect(engine.retryCleanup(), isEmpty);
    },
  );

  test('same-ID replacement preserves old refused cleanup separately', () {
    final note = source();
    final original = mapping('m', note, MidiBehavior.momentary, [
      MidiParameterControl(key: 'gain', low: 0.2, high: 0.8),
    ]);
    final engine = MidiMappingEngine(read: (_) => 0.5, step: (_) => 0.01)
      ..setMappings(MidiMappingSet(mappings: [original]));
    final press = engine.prepare(event(note, 100)).single;
    engine.settle(press, {0});
    final changed = original.copyWith(
      controls: [MidiParameterControl(key: 'gain', low: 0.1, high: 0.9)],
    );
    final retirement = engine
        .setMappings(MidiMappingSet(mappings: [changed]))
        .single;
    expect(retirement.operations.single, isA<MidiParameterWrite>());
    engine.settle(retirement, {});
    final newPress = engine.prepare(event(note, 100)).single;
    expect(newPress.generation, isNot(retirement.generation));
    engine.settle(newPress, {0});
    final retry = engine.retryCleanup().single;
    expect(retry.generation, retirement.generation);
    engine.settle(retry, {0});
    expect(engine.retryCleanup(), isEmpty);
    expect(engine.retire(mappingId: 'm'), hasLength(1));
  });

  test('toggle and sibling admission advance independently', () {
    final note = source();
    final engine = MidiMappingEngine(read: (_) => 0.5, step: (_) => 0.01)
      ..setMappings(
        MidiMappingSet(
          mappings: [
            mapping('m', note, MidiBehavior.toggle, [
              MidiParameterControl(key: 'a', low: 0, high: 1),
              MidiParameterControl(key: 'b', low: 0, high: 1),
            ]),
          ],
        ),
      );
    final first = engine.prepare(event(note, 100)).single;
    engine.settle(first, {0});
    expect(engine.prepare(event(note, 0)), isEmpty);
    final second = engine.prepare(event(note, 100)).single;
    expect(
      second.operations.whereType<MidiParameterWrite>().map((op) => op.value),
      [0, 1],
    );
  });

  test('continuous pickup and relative steps commit only after admission', () {
    final cc = source(kind: ControllerSourceKind.midiCc);
    var current = 0.5;
    final engine = MidiMappingEngine(read: (_) => current, step: (_) => 0.1)
      ..setMappings(
        MidiMappingSet(
          mappings: [
            mapping('m', cc, MidiBehavior.continuous, [
              MidiParameterControl(key: 'gain', low: 0, high: 1),
            ]),
          ],
        ),
      );
    expect(engine.prepare(event(cc, 0)), isEmpty);
    final pickup = engine.prepare(event(cc, 64)).single;
    engine.settle(pickup, {});
    current = 0.9;
    expect(engine.prepare(event(cc, 65)), isEmpty);
    final cross = engine.prepare(event(cc, 120)).single;
    engine.settle(cross, {0});
    expect(engine.prepare(event(cc, 119)), hasLength(1));

    final relative = source(
      kind: ControllerSourceKind.midiCc,
      protocol: MidiProtocol.relative,
    );
    engine.setMappings(
      MidiMappingSet(
        mappings: [
          mapping('r', relative, MidiBehavior.continuous, [
            MidiParameterControl(key: 'gain', low: 1, high: 0),
          ]),
        ],
      ),
    );
    final step = engine.prepare(event(relative, 1, delta: 1)).single;
    expect((step.operations.single as MidiParameterWrite).value, 0.8);
  });
}
