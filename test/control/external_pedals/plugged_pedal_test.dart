import 'package:flutter_test/flutter_test.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/external_expression.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/binding/pedal_setup.dart';
import 'package:segno/control/view/external_pedals/plugged_pedal.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';

void main() {
  const tip = PedalCtrlInput(PedalCtrlJack.ctrl2, PedalCtrlContact.tip);
  const empty = PedalState(status: PedalLinkStatus.connected);
  PedalState plugged(PedalCtrlKind kind, {int value = 0}) => PedalState(
    status: PedalLinkStatus.connected,
    ctrl: {tip: PedalCtrlReading(kind: kind, value: value)},
  );

  test('a pedal on a jack nothing was set up for is new', () {
    for (final kind in [PedalCtrlKind.expression, PedalCtrlKind.switchPedal]) {
      expect(
        pluggedPedal(empty, plugged(kind), ExternalPedalSetup()),
        PedalCtrlJack.ctrl2,
      );
    }
  });

  test('it is new once: later readings are the same pedal', () {
    expect(
      pluggedPedal(
        plugged(PedalCtrlKind.expression),
        plugged(PedalCtrlKind.expression, value: 90),
        ExternalPedalSetup(),
      ),
      isNull,
    );
  });

  test('a pedal the jack knows just works', () {
    final expression = ExternalPedalSetup().withJack(
      PedalCtrlJack.ctrl2,
      ExternalJackSetup(
        type: ExternalJackType.expression,
        expression: ExternalExpressionSetup(
          calibration: ExpressionCalibration(heel: 0, toe: 255),
        ),
      ),
    );
    expect(
      pluggedPedal(empty, plugged(PedalCtrlKind.expression), expression),
      isNull,
    );
    // Another kind of pedal on the same jack is new.
    expect(
      pluggedPedal(empty, plugged(PedalCtrlKind.switchPedal), expression),
      PedalCtrlJack.ctrl2,
    );
    final footswitch = ExternalPedalSetup().withJack(
      PedalCtrlJack.ctrl2,
      const ExternalJackSetup(
        single: ExternalSwitchSetup(
          gestures: ControlGesturePair(
            press: CommandAction(ControlCommand.tapTempo),
          ),
        ),
      ),
    );
    expect(
      pluggedPedal(empty, plugged(PedalCtrlKind.switchPedal), footswitch),
      isNull,
    );
  });

  test('nothing is plugged in while the board is not connected', () {
    expect(
      pluggedKind(
        PedalState(
          ctrl: {
            tip: const PedalCtrlReading(
              kind: PedalCtrlKind.expression,
              value: 3,
            ),
          },
        ),
        PedalCtrlJack.ctrl2,
      ),
      isNull,
    );
  });
}
