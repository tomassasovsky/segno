import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/external_controls.dart';
import 'package:segno/control/control.dart';
import 'package:segno/control/model/foot_fx.dart';
import 'package:segno/looper/model/interaction_mode.dart';

const _input = FxAddress(stage: FxStage.input, index: 1);
const _master = FxChainTarget(FxAddress(stage: FxStage.output));
const _gain = FxParamTarget(address: _input, slotId: 'eq', param: 4);
final _reverb = [BuiltInEffect(type: TrackEffectType.reverb)];

List<TrackEffect>? _chainAt(FxAddress address) =>
    address == _input ? _reverb : null;

FootFxProjection _project(ControlState state) =>
    projectFootFx(state, chainAt: _chainAt);

PedalBindingKey _key(PedalButton button, {int bank = 0}) => PedalBindingKey(
  button: button,
  bank: PedalBindingKey.isBankKeyed(button) ? bank : null,
);

/// The FX face projection (SEG-197, O6).
void main() {
  test('a pedal with no controls is inert and cannot act', () {
    final pedals = _project(const ControlState(mode: InteractionMode.fx));
    for (final button in [
      PedalButton.recPlay,
      PedalButton.stop,
      PedalButton.undo,
      PedalButton.clear,
      ...PedalBindingKey.trackButtons,
    ]) {
      expect(pedals[button].role, FootFxRole.inert, reason: '$button');
      expect(pedals[button].available, isFalse, reason: '$button');
      expect(pedals[button].control, isNull, reason: '$button');
    }
    expect(pedals[PedalButton.mode].role, FootFxRole.exit);
    expect(pedals[PedalButton.bank].role, FootFxRole.bank);
    expect(pedals[PedalButton.bank].lit, isFalse);
  });

  test('a pedal with one control names it, reads its chain and lights as '
      'its LED does', () {
    final pedals = _project(
      ControlState(
        mode: InteractionMode.fx,
        pedalSetup: const PedalSetup().withFxControls(
          _key(PedalButton.clear),
          ExternalControls(
            activations: const [
              ExternalActivation(
                target: FxChainTarget(_input),
                condition: ExternalCondition.held,
              ),
            ],
          ),
        ),
        fxSwitches: const {PedalButton.clear: (lit: true, stale: false)},
      ),
    );
    expect(
      pedals[PedalButton.clear],
      FootFxPedal(
        button: PedalButton.clear,
        role: FootFxRole.controls,
        control: const FxChainTarget(_input),
        entries: _reverb,
        momentary: true,
        lit: true,
      ),
    );
  });

  test('a pedal with several controls names the first effect and counts '
      'the rest; a parameter alone is named when there is no effect', () {
    final pedals = _project(
      ControlState(
        mode: InteractionMode.fx,
        pedalSetup: const PedalSetup()
            .withFxControls(
              _key(PedalButton.track1),
              ExternalControls(
                activations: const [
                  ExternalActivation(target: _master),
                  ExternalActivation(target: FxChainTarget(_input)),
                ],
                parameters: [
                  ExternalParameter(target: _gain, active: 1, inactive: 0),
                ],
              ),
            )
            .withFxControls(
              _key(PedalButton.track2),
              ExternalControls(
                parameters: [
                  ExternalParameter(target: _gain, active: 1, inactive: 0),
                ],
              ),
            ),
        fxSwitches: const {PedalButton.track1: (lit: false, stale: true)},
      ),
    );
    final first = pedals[PedalButton.track1];
    expect(first.role, FootFxRole.controls);
    expect(first.control, _master);
    expect(first.more, 2);
    expect(first.entries, isNull);
    expect(first.momentary, isFalse);
    expect(first.stale, isTrue);
    final second = pedals[PedalButton.track2];
    expect(second.control, _gain);
    expect(second.more, 0);
    expect(second.entries, _reverb);
  });

  test('the bank in force picks the lists, and BANK lights on bank B', () {
    final setup = PedalSetup.fresh;
    final a = _project(
      ControlState(mode: InteractionMode.fx, pedalSetup: setup),
    );
    final b = _project(
      ControlState(mode: InteractionMode.fx, pedalSetup: setup, activeBank: 1),
    );
    expect(
      a[PedalButton.track1].control,
      const FxChainTarget(FxAddress(stage: FxStage.track)),
    );
    expect(
      b[PedalButton.track1].control,
      const FxChainTarget(FxAddress(stage: FxStage.track, index: 4)),
    );
    expect(b[PedalButton.bank].lit, isTrue);
    // The default gives the four action pedals nothing in FX mode.
    expect(a[PedalButton.stop].role, FootFxRole.inert);
  });
}
