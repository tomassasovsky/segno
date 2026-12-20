import 'package:controller_repository/controller_repository.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/external_controls.dart';
import 'package:segno/control/binding/external_expression.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/binding/fx_assignment_names.dart';
import 'package:segno/control/binding/fx_assignments.dart';
import 'package:segno/control/control.dart';
import 'package:segno/l10n/l10n.dart';

const _track = FxAddress(stage: FxStage.track);
const _other = FxAddress(stage: FxStage.track, index: 1);

MidiMapping _knob(String id, int number, ControlValueTarget target) =>
    MidiMapping(
      id: id,
      source: MidiSource(
        device: 'knobs',
        kind: ControllerSourceKind.midiCc,
        number: number,
      ),
      behavior: MidiBehavior.continuous,
      controls: [
        MidiParameterControl(key: target.canonicalString(), low: 0, high: 1),
      ],
    );

/// [state] with each store cleaned by its own removal API, the way
/// `ControlCubit.removeFxAssignments` cleans them.
ControlState _cleaned(ControlState state, FxAddress address, Set<String> ids) {
  bool names(Object? target) => fxTargetNamesEffect(target, address, ids);
  return state.copyWith(
    midiMappings: state.midiMappings.withoutControls(
      (key) => fxMidiKeyNamesEffect(key, address, ids),
    ),
    pedalSetup: state.pedalSetup
        .copyWith(external: state.pedalSetup.external.withoutTargets(names))
        .withoutFxTargets(names),
  );
}

/// [setup] with each built-in pedal in [targets] controlling its targets in
/// FX mode: an effect switched on, a parameter set to 1 (0 when off).
PedalSetup _pedals(
  Map<PedalBindingKey, List<Object>> targets, {
  PedalSetup setup = const PedalSetup(),
}) {
  var next = setup;
  for (final MapEntry(:key, value: list) in targets.entries) {
    next = next.withFxControls(
      key,
      ExternalControls(
        activations: [
          for (final target in list)
            if (target is FxBindingTarget) ExternalActivation(target: target),
        ],
        parameters: [
          for (final target in list)
            if (target is ControlValueTarget)
              ExternalParameter(target: target, active: 1, inactive: 0),
        ],
      ),
    );
  }
  return next;
}

PedalBindingKey _key(PedalButton button, [int bank = 0]) => PedalBindingKey(
  button: button,
  bank: PedalBindingKey.isBankKeyed(button) ? bank : null,
);

void main() {
  group('fxAssignmentsTo', () {
    test('counts the replaced rack itself with its effects, in one count, '
        'and a cleaning removes both (#1711)', () {
      const rack = FxRackTarget(address: _track, rackId: 'r1');
      const otherRack = FxRackTarget(address: _track, rackId: 'r2');
      final state = ControlState(
        pedalSetup: _pedals(
          {
            _key(PedalButton.track1): [rack],
            _key(PedalButton.track2): [
              const FxSlotTarget(address: _track, slotId: 'a'),
            ],
            _key(PedalButton.track3): [otherRack],
          },
          setup: PedalSetup(
            external: ExternalPedalSetup(
              jacks: {
                PedalCtrlJack.ctrl1: ExternalJackSetup(
                  single: ExternalSwitchSetup(
                    controls: ExternalControls(
                      activations: const [ExternalActivation(target: rack)],
                    ),
                  ),
                ),
              },
            ),
          ),
        ),
      );

      expect(fxAssignmentsTo(state, _track, {'a'}), 1);
      expect(fxAssignmentsTo(state, _track, {'a'}, rackIds: {'r1'}), 3);

      bool names(Object? target) =>
          fxTargetNamesEffect(target, _track, {'a'}, rackIds: {'r1'});
      final cleaned = state.copyWith(
        pedalSetup: state.pedalSetup
            .copyWith(external: state.pedalSetup.external.withoutTargets(names))
            .withoutFxTargets(names),
      );
      expect(fxAssignmentsTo(cleaned, _track, {'a'}, rackIds: {'r1'}), 0);
      // The other rack keeps its pedal.
      expect(cleaned.pedalSetup.fxControls.keys, [_key(PedalButton.track3)]);
    });

    test('is zero when nothing points at the effects', () {
      expect(fxAssignmentsTo(const ControlState(), _track, {'a', 'b'}), 0);
    });

    test('counts every MIDI, console pedal and external pedal assignment to '
        'the effects, and nothing else', () {
      const slotA = FxSlotTarget(address: _track, slotId: 'a');
      const paramB = FxParamTarget(address: _track, slotId: 'b', param: 1);
      final state = ControlState(
        midiMappings: MidiMappingSet(
          mappings: [
            _knob('one', 1, paramB),
            // Another chain's effect with the same slot id.
            _knob(
              'two',
              2,
              const FxParamTarget(address: _other, slotId: 'b', param: 1),
            ),
          ],
        ),
        pedalSetup: _pedals(
          {
            _key(PedalButton.track1): [slotA],
            // A whole-chain control names the chain, not an effect.
            _key(PedalButton.track2): [const FxChainTarget(_track)],
            // Bank B counts as well.
            _key(PedalButton.track3, 1): [paramB],
          },
          setup: PedalSetup(
            external: ExternalPedalSetup(
              jacks: {
                PedalCtrlJack.ctrl1: ExternalJackSetup(
                  type: ExternalJackType.dualSwitch,
                  // Stored on a dual jack but not in use: still an assignment.
                  single: ExternalSwitchSetup(
                    controls: ExternalControls(
                      activations: const [ExternalActivation(target: slotA)],
                    ),
                  ),
                  dualSecond: ExternalSwitchSetup(
                    controls: ExternalControls(
                      activations: const [ExternalActivation(target: slotA)],
                      parameters: [
                        ExternalParameter(
                          target: paramB,
                          active: 1,
                          inactive: 0,
                        ),
                      ],
                    ),
                  ),
                ),
                PedalCtrlJack.ctrl2: ExternalJackSetup(
                  type: ExternalJackType.expression,
                  expression: ExternalExpressionSetup(
                    mappings: [ExpressionMapping(target: paramB)],
                  ),
                ),
              },
            ),
          ),
        ),
      );

      // MIDI 1, console pedals 2, external switches 3, expression 1.
      expect(fxAssignmentsTo(state, _track, {'a', 'b'}), 7);
      expect(fxAssignmentsTo(state, _track, {'a'}), 3);
      expect(fxAssignmentsTo(state, _other, {'b'}), 1);

      // Removing them leaves none, and leaves everything else alone.
      final after = _cleaned(state, _track, {'a', 'b'});
      expect(fxAssignmentsTo(after, _track, {'a', 'b'}), 0);
      expect(after.midiMappings.mappings.map((m) => m.id), ['two']);
      expect(fxAssignmentsTo(after, _other, {'b'}), 1);
      expect(after.pedalSetup.fxControls.keys, [_key(PedalButton.track2)]);
    });

    test("a pedal's controls on other effects stay when the effects go", () {
      const slotA = FxSlotTarget(address: _track, slotId: 'a');
      const elsewhere = FxChainTarget(_other);
      final state = ControlState(
        pedalSetup: _pedals({
          _key(PedalButton.track1): [slotA, elsewhere],
        }),
      );

      expect(fxAssignmentsTo(state, _track, {'a'}), 1);
      expect(
        _cleaned(state, _track, {'a'}).pedalSetup.fxControls,
        _pedals({
          _key(PedalButton.track1): [elsewhere],
        }).fxControls,
      );
    });
  });

  group('fxReachOf (#1723)', () {
    const input = FxAddress(stage: FxStage.input);
    const rackA = FxRackTarget(address: input, rackId: 'a');
    const rackB = FxRackTarget(address: input, rackId: 'b');

    MidiMapping button(
      MidiBehavior behavior,
      List<MidiControl> controls, {
      bool enabled = true,
    }) => MidiMapping(
      id: 'm',
      source: MidiSource(
        device: 'buttons',
        kind: ControllerSourceKind.midiCc,
        number: 20,
      ),
      behavior: behavior,
      controls: controls,
      enabled: enabled,
    );

    MidiParameterControl power(
      FxBindingTarget target,
      double low,
      double high,
    ) => MidiParameterControl(
      key: target.canonicalString(),
      low: low,
      high: high,
    );

    /// The reach of [state] beside the Track-stage chains every state
    /// reaches.
    List<FxControlReach> reach(ControlState state) => [
      for (final control in fxReachOf(state))
        if (!control.whenOn.any((key) => key.address.stage == FxStage.track))
          control,
    ];

    test('every Track-stage chain is reached, whatever is bound', () {
      final keys = fxReachOf(const ControlState()).expand((c) => c.whenOn);
      expect(keys, {
        for (var channel = 0; channel < 8; channel++)
          FxSwitchKey.chain(FxAddress(stage: FxStage.track, index: channel)),
      });
    });

    test("a built-in pedal's controls reach in both banks, as a momentary "
        'switch, and the default lists add nothing (SEG-197)', () {
      expect(
        FxReach(fxReachOf(ControlState(pedalSetup: PedalSetup.fresh))),
        FxReach(fxReachOf(const ControlState())),
      );
      final state = ControlState(
        pedalSetup:
            _pedals({
              _key(PedalButton.track1): [rackA],
            }).withFxControls(
              _key(PedalButton.track1, 1),
              ExternalControls(
                activations: const [
                  ExternalActivation(
                    target: rackB,
                    condition: ExternalCondition.held,
                  ),
                ],
              ),
            ),
      );
      expect(reach(state), [
        FxControlReach(whenOn: {rackA.switchKey}),
        const FxControlReach(),
        const FxControlReach(),
        FxControlReach(whenOn: {rackB.switchKey}),
      ]);
    });

    test('a MIDI button with opposite ranges alternates; a knob, or a '
        'disabled mapping, does not', () {
      ControlState with_(MidiMapping mapping) =>
          ControlState(midiMappings: MidiMappingSet(mappings: [mapping]));
      final controls = [power(rackA, 0, 1), power(rackB, 1, 0)];
      expect(reach(with_(button(MidiBehavior.toggle, controls))), [
        FxControlReach(whenOn: {rackA.switchKey}, whenOff: {rackB.switchKey}),
      ]);
      expect(reach(with_(button(MidiBehavior.continuous, controls))), [
        FxControlReach(whenOn: {rackA.switchKey, rackB.switchKey}),
      ]);
      expect(
        reach(with_(button(MidiBehavior.toggle, controls, enabled: false))),
        isEmpty,
      );
      // A control held off at both ends turns nothing on.
      expect(reach(with_(button(MidiBehavior.toggle, [power(rackA, 0, 0)]))), [
        const FxControlReach(),
      ]);
    });

    test('an external switch alternates On with Off and Held with Released, '
        "under its jack's type only", () {
      final controls = ExternalControls(
        activations: const [
          ExternalActivation(target: rackA),
          ExternalActivation(target: rackB, condition: ExternalCondition.off),
        ],
      );
      ControlState jack(ExternalJackSetup setup) => ControlState(
        pedalSetup: PedalSetup(
          external: ExternalPedalSetup(jacks: {PedalCtrlJack.ctrl1: setup}),
        ),
      );
      expect(
        reach(
          jack(
            ExternalJackSetup(single: ExternalSwitchSetup(controls: controls)),
          ),
        ),
        [
          FxControlReach(whenOn: {rackA.switchKey}, whenOff: {rackB.switchKey}),
          const FxControlReach(),
        ],
      );
      // A latching switch reports no contact: its Held rows reach nothing.
      final held = ExternalControls(
        activations: const [
          ExternalActivation(target: rackA, condition: ExternalCondition.held),
        ],
      );
      expect(
        reach(
          jack(
            ExternalJackSetup(
              single: ExternalSwitchSetup(
                hardware: ExternalSwitchHardware.latching,
                controls: held,
              ),
            ),
          ),
        ),
        [const FxControlReach()],
      );
      expect(
        reach(
          jack(ExternalJackSetup(single: ExternalSwitchSetup(controls: held))),
        ),
        [
          const FxControlReach(),
          FxControlReach(whenOn: {rackA.switchKey}),
        ],
      );
      // Kept for the dual type, but a single switch is plugged in.
      expect(
        reach(
          jack(
            ExternalJackSetup(
              dualFirst: ExternalSwitchSetup(controls: controls),
            ),
          ),
        ),
        [const FxControlReach(), const FxControlReach()],
      );
      // The A/B pair it makes charges its larger side.
      final pair = FxReach(
        fxReachOf(
          jack(
            ExternalJackSetup(single: ExternalSwitchSetup(controls: controls)),
          ),
        ),
      );
      expect(pair.alternations, [
        FxControlReach(whenOn: {rackA.switchKey}, whenOff: {rackB.switchKey}),
      ]);
    });
  });

  group('fxReachOf moves (SEG-129)', () {
    const input = FxAddress(stage: FxStage.input);
    const gain = FxParamTarget(address: input, slotId: 'eq', param: 4);
    const layout = FxParamTarget(address: input, slotId: 'eq', param: 14);
    const rack = FxRackTarget(address: input, rackId: 'a');
    const gainKey = FxParamKey(input, 'eq', 4);
    const layoutKey = FxParamKey(input, 'eq', 14);

    Set<FxParamKey> moved(ControlState state) => {
      for (final control in fxReachOf(state)) ...control.moves,
    };

    ControlState jack(ExternalJackSetup setup) => ControlState(
      pedalSetup: PedalSetup(
        external: ExternalPedalSetup(jacks: {PedalCtrlJack.ctrl1: setup}),
      ),
    );

    test('a MIDI control on a setting moves it, beside what it switches', () {
      final state = ControlState(
        midiMappings: MidiMappingSet(
          mappings: [
            MidiMapping(
              id: 'm',
              source: MidiSource(
                device: 'knobs',
                kind: ControllerSourceKind.midiCc,
                number: 21,
              ),
              behavior: MidiBehavior.continuous,
              controls: [
                MidiParameterControl(
                  key: gain.canonicalString(),
                  low: 0,
                  high: 1,
                ),
                MidiParameterControl(
                  key: rack.canonicalString(),
                  low: 0,
                  high: 1,
                ),
              ],
            ),
          ],
        ),
      );
      final midi = fxReachOf(state).where((c) => c.moves.isNotEmpty).single;
      expect(midi.moves, {gainKey});
      expect(midi.whenOn, contains(rack.switchKey));
    });

    test("an external switch's parameter rows and an expression pedal's "
        'mappings move their settings', () {
      final switched = jack(
        ExternalJackSetup(
          single: ExternalSwitchSetup(
            controls: ExternalControls(
              parameters: [
                ExternalParameter(target: layout, active: 1, inactive: 0.5),
              ],
            ),
          ),
        ),
      );
      expect(moved(switched), {layoutKey});
      final pedal = jack(
        ExternalJackSetup(
          type: ExternalJackType.expression,
          expression: ExternalExpressionSetup(
            mappings: [ExpressionMapping(target: gain)],
          ),
        ),
      );
      expect(moved(pedal), {gainKey});
      // Kept for an expression pedal, but a switch is plugged in.
      final unplugged = jack(
        ExternalJackSetup(
          expression: ExternalExpressionSetup(
            mappings: [ExpressionMapping(target: gain)],
          ),
        ),
      );
      expect(moved(unplugged), isEmpty);
      expect(moved(const ControlState()), isEmpty);
    });
  });

  group('fxAssignmentNames (#1757)', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final es = lookupAppLocalizations(const Locale('es'));
    const slotA = FxSlotTarget(address: _track, slotId: 'a');
    const paramA = FxParamTarget(address: _track, slotId: 'a', param: 1);
    const slotElsewhere = FxSlotTarget(address: _other, slotId: 'a');

    ExternalSwitchSetup onSwitch(FxBindingTarget target) => ExternalSwitchSetup(
      controls: ExternalControls(
        activations: [ExternalActivation(target: target)],
      ),
    );

    MidiMapping midi(
      int number,
      FxBindingTarget target, {
      int? channel,
      bool enabled = true,
    }) => MidiMapping(
      id: 'cc$number',
      source: MidiSource(
        device: 'buttons',
        kind: ControllerSourceKind.midiCc,
        number: number,
        channel: channel,
      ),
      behavior: MidiBehavior.toggle,
      controls: [
        MidiParameterControl(key: target.canonicalString(), low: 0, high: 1),
      ],
      enabled: enabled,
    );

    test('is empty when nothing acts on the effect', () {
      expect(fxAssignmentNames(en, const ControlState(), _track), isEmpty);
    });

    test('names the console pedals, the CTRL jacks and the MIDI controls '
        'as the assignment screens do, in that order', () {
      final state = ControlState(
        midiMappings: MidiMappingSet(mappings: [midi(20, slotA, channel: 0)]),
        pedalSetup: _pedals(
          {
            // Bank B's third pedal is track 7.
            _key(PedalButton.track3, 1): [slotA],
            _key(PedalButton.track1): [slotElsewhere, slotA],
          },
          setup: PedalSetup(
            external: ExternalPedalSetup(
              jacks: {
                PedalCtrlJack.ctrl1: ExternalJackSetup(
                  type: ExternalJackType.dualSwitch,
                  dualSecond: onSwitch(slotA),
                ),
                PedalCtrlJack.ctrl2: ExternalJackSetup(
                  type: ExternalJackType.expression,
                  expression: ExternalExpressionSetup(
                    mappings: [ExpressionMapping(target: paramA)],
                  ),
                ),
              },
            ),
          ),
        ),
      );
      expect(fxAssignmentNames(en, state, _track)['a'], [
        'Track 1',
        'Track 7',
        'CTRL 1 · Button 2',
        'CTRL 2',
        'CC 20 · Ch 1',
      ]);
      expect(fxAssignmentNames(es, state, _track)['a'], [
        es.controlTrackSwitchName(1),
        es.controlTrackSwitchName(7),
        'CTRL 1 · ${es.externalButton(2)}',
        'CTRL 2',
        es.midiSourceOnChannel(es.midiSourceCc(20), 1),
      ]);
      expect(fxAssignmentNames(en, state, _other), {
        'a': ['Track 1'],
      });
    });

    test('names only what acts: the jack type plugged in and the mappings '
        'switched on', () {
      final state = ControlState(
        midiMappings: MidiMappingSet(
          mappings: [midi(21, slotA, enabled: false)],
        ),
        pedalSetup: PedalSetup(
          external: ExternalPedalSetup(
            jacks: {
              // Stored on the single switch, but a dual pedal is plugged in.
              PedalCtrlJack.ctrl1: ExternalJackSetup(
                type: ExternalJackType.dualSwitch,
                single: onSwitch(slotA),
              ),
            },
          ),
        ),
      );
      expect(fxAssignmentNames(en, state, _track), isEmpty);
      // Each of them is still an assignment the effect's removal takes out.
      expect(fxAssignmentsTo(state, _track, {'a'}), 2);
    });

    test('names a control once, whatever of the effect it drives', () {
      final state = ControlState(
        pedalSetup: PedalSetup(
          external: ExternalPedalSetup(
            jacks: {
              PedalCtrlJack.ctrl1: ExternalJackSetup(
                single: ExternalSwitchSetup(
                  controls: ExternalControls(
                    activations: const [ExternalActivation(target: slotA)],
                    parameters: [
                      ExternalParameter(target: paramA, active: 1, inactive: 0),
                    ],
                  ),
                ),
              ),
            },
          ),
        ),
      );
      expect(fxAssignmentNames(en, state, _track)['a'], ['CTRL 1']);
    });

    test('names no MIDI control while MIDI control is off', () {
      final state = ControlState(
        midiMappings: MidiMappingSet(mappings: [midi(20, slotA)]),
        midiControlEnabled: false,
      );
      expect(fxAssignmentNames(en, state, _track), isEmpty);
    });

    test('two controls with one name are two controls', () {
      final state = ControlState(
        midiMappings: MidiMappingSet(
          mappings: [
            midi(20, slotA),
            MidiMapping(
              id: 'other device',
              source: MidiSource(
                device: 'pads',
                kind: ControllerSourceKind.midiCc,
                number: 20,
              ),
              behavior: MidiBehavior.toggle,
              controls: [
                MidiParameterControl(
                  key: slotA.canonicalString(),
                  low: 0,
                  high: 1,
                ),
              ],
            ),
          ],
        ),
      );
      expect(fxAssignmentNames(en, state, _track), {
        'a': ['CC 20 · Omni', 'CC 20 · Omni'],
      });
    });

    test('names no latching switch for its Held and Released rows, which '
        'never act', () {
      ControlState onSwitch(ExternalSwitchHardware hardware) => ControlState(
        pedalSetup: PedalSetup(
          external: ExternalPedalSetup(
            jacks: {
              PedalCtrlJack.ctrl1: ExternalJackSetup(
                single: ExternalSwitchSetup(
                  hardware: hardware,
                  controls: ExternalControls(
                    activations: const [
                      ExternalActivation(
                        target: slotA,
                        condition: ExternalCondition.held,
                      ),
                    ],
                  ),
                ),
              ),
            },
          ),
        ),
      );
      expect(
        fxAssignmentNames(
          en,
          onSwitch(ExternalSwitchHardware.latching),
          _track,
        ),
        isEmpty,
      );
      expect(
        fxAssignmentNames(
          en,
          onSwitch(ExternalSwitchHardware.momentary),
          _track,
        ),
        {
          'a': ['CTRL 1'],
        },
      );
    });

    test('names what is assigned to a rack itself by the rack id (#1760)', () {
      const rack = FxRackTarget(address: _track, rackId: 'R');
      final state = ControlState(
        pedalSetup: _pedals(
          {
            _key(PedalButton.track2): [rack],
            _key(PedalButton.track3): [slotA],
          },
          setup: PedalSetup(
            external: ExternalPedalSetup(
              jacks: {
                PedalCtrlJack.ctrl2: ExternalJackSetup(single: onSwitch(rack)),
              },
            ),
          ),
        ),
      );
      expect(fxAssignmentNames(en, state, _track), {
        'R': ['Track 2', 'CTRL 2'],
        'a': ['Track 3'],
      });
      expect(fxAssignmentNames(en, state, _other), isEmpty);
    });

    test("a pedal's controls on a rack and on an effect in it are named on "
        'each (#1760)', () {
      const rack = FxRackTarget(address: _track, rackId: 'R');
      final state = ControlState(
        pedalSetup: _pedals({
          _key(PedalButton.track2): [rack, slotA],
        }),
      );
      expect(fxAssignmentNames(en, state, _track), {
        'R': ['Track 2'],
        'a': ['Track 2'],
      });
    });

    test("a rack's card gathers what acts on its effects with what is "
        'assigned to the rack (#1760)', () {
      const rack = FxRackTarget(address: _track, rackId: 'R');
      const inRack = FxRack(id: 'R', name: 'Funk Wah');
      final chain = [
        BuiltInEffect(type: TrackEffectType.drive, slotId: 'a', rack: inRack),
        BuiltInEffect(type: TrackEffectType.echo, slotId: 'b'),
      ];
      final state = ControlState(
        pedalSetup: _pedals({
          _key(PedalButton.track1): [slotA],
          _key(PedalButton.track2): [rack, slotA],
          _key(PedalButton.track3): [
            const FxSlotTarget(address: _track, slotId: 'b'),
          ],
        }),
      );
      expect(fxAssignmentNames(en, state, _track, chain: chain), {
        'R': ['Track 1', 'Track 2'],
        'b': ['Track 3'],
      });
    });
  });
}
