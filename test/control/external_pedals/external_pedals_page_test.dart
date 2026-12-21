import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/external_expression.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/view/custom_setup/custom_setup_page.dart';
import 'package:segno/control/view/external_pedals/external_pedals_page.dart';
import 'package:segno/control/view/external_pedals/external_setup_flows.dart';

import 'external_harness.dart';

/// Opens [open] from a page with one button, as the app does.
class _Opener extends StatelessWidget {
  const new(this.open);

  final Future<void> Function(BuildContext context) open;

  @override
  Widget build(BuildContext context) => Center(
    child: GestureDetector(
      key: const Key('open'),
      behavior: HitTestBehavior.opaque,
      onTap: () => open(context),
      child: const SizedBox.square(dimension: 80),
    ),
  );
}

void main() {
  final h = ExternalHarness()..register();

  Future<void> openPedals(
    WidgetTester tester, {
    ExternalJackSetup? ctrl1,
    ExternalJackSetup? ctrl2,
    PedalCtrlJack? focus,
  }) async {
    await h.pump(
      tester,
      jack: ctrl1,
      ctrl2: ctrl2,
      home: _Opener((context) => showExternalPedals(context, jack: focus)),
    );
    await tester.tap(find.byKey(const Key('open')));
    await tester.pumpAndSettle();
  }

  ExternalJackSetup saved(PedalCtrlJack jack) =>
      h.control.state.pedalSetup.external.forJack(jack);

  group('ExternalPedalsPage', () {
    testWidgets('saves a new type, and Cancel keeps the old one', (
      tester,
    ) async {
      await openPedals(tester);
      expect(find.byType(ExternalPedalsPage), findsOneWidget);
      await tester.tap(find.byKey(const Key('ext_type_ctrl2_dualSwitch')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('ext_cancel')));
      await tester.pumpAndSettle();
      expect(
        saved(PedalCtrlJack.ctrl2).type,
        isNot(ExternalJackType.dualSwitch),
      );

      await tester.tap(find.byKey(const Key('open')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('ext_type_ctrl2_dualSwitch')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('ext_hardware_ctrl2_latching')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('ext_save')));
      await tester.pumpAndSettle();
      final jack = saved(PedalCtrlJack.ctrl2);
      expect(jack.type, ExternalJackType.dualSwitch);
      expect(jack.switchAt(0)!.hardware, ExternalSwitchHardware.latching);
      expect(jack.switchAt(1)!.hardware, ExternalSwitchHardware.latching);
      expect(find.byType(ExternalPedalsPage), findsNothing);
      h.end();
    });

    testWidgets('Learn names the left switch and gives the pair to it', (
      tester,
    ) async {
      await openPedals(
        tester,
        ctrl2: const ExternalJackSetup(type: ExternalJackType.dualSwitch),
      );
      await tester.tap(find.byKey(const Key('ext_learn_ctrl2')));
      await tester.pumpAndSettle();
      expect(find.text('Step on the left one'), findsOneWidget);

      // The ring is stepped on first and comes straight back: momentary.
      h.reading(
        PedalCtrlJack.ctrl2,
        kind: PedalCtrlKind.switchPedal,
        value: 255,
        contact: PedalCtrlContact.ring,
      );
      await tester.pumpAndSettle();
      expect(find.text('Now step on the right one'), findsOneWidget);
      h.reading(
        PedalCtrlJack.ctrl2,
        kind: PedalCtrlKind.switchPedal,
        value: 0,
        contact: PedalCtrlContact.ring,
      );
      await tester.pump(const Duration(milliseconds: 100));
      h.reading(
        PedalCtrlJack.ctrl2,
        kind: PedalCtrlKind.switchPedal,
        value: 255,
      );
      await tester.pumpAndSettle();
      expect(find.text('What should they do?'), findsOneWidget);

      await tester.tap(find.byKey(const Key('ext_pair_0')));
      await tester.pumpAndSettle();
      expect(find.text('CTRL 2 is set'), findsOneWidget);
      expect(find.text('Two momentary switches on CTRL 2'), findsOneWidget);
      await tester.tap(find.byKey(const Key('ext_set_done')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('ext_save')));
      await tester.pumpAndSettle();

      final jack = saved(PedalCtrlJack.ctrl2);
      // LEFT is the ring: index 1.
      expect(
        jack.switchAt(1)!.gestures.press,
        const CommandAction(ControlCommand.nextBank),
      );
      expect(
        jack.switchAt(0)!.gestures.press,
        const CommandAction(ControlCommand.tapTempo),
      );
      expect(jack.switchAt(0)!.hardware, ExternalSwitchHardware.momentary);
      h.end();
    });

    testWidgets('Rock takes the travel once the pedal rests at the toe', (
      tester,
    ) async {
      await openPedals(
        tester,
        ctrl1: ExternalJackSetup(
          type: ExternalJackType.expression,
          expression: ExternalExpressionSetup(
            mappings: [ExpressionMapping(target: const MasterGainTarget())],
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('ext_teach_ctrl1')));
      await tester.pumpAndSettle();
      expect(find.text('Rock it heel to toe'), findsOneWidget);

      h.reading(PedalCtrlJack.ctrl1, kind: PedalCtrlKind.expression, value: 12);
      await tester.pump();
      h.reading(
        PedalCtrlJack.ctrl1,
        kind: PedalCtrlKind.expression,
        value: 230,
      );
      await tester.pump();
      expect(find.text('Keep going, all the way to the toe'), findsOneWidget);
      await tester.pump(TravelFlow.rest);
      expect(find.text('Got it'), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(find.text('CTRL 1 is set'), findsOneWidget);
      await tester.tap(find.byKey(const Key('ext_set_done')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('ext_save')));
      await tester.pumpAndSettle();
      expect(
        saved(PedalCtrlJack.ctrl1).expression.calibration,
        ExpressionCalibration(heel: 12, toe: 230),
      );
      h.end();
    });
  });

  group('CustomSetupPage', () {
    Future<void> openCustom(WidgetTester tester) async {
      await h.pump(tester, home: const _Opener(showCustomSetup));
      await tester.tap(find.byKey(const Key('open')));
      await tester.pumpAndSettle();
    }

    testWidgets('picks a pedal and shows it per bank', (tester) async {
      await openCustom(tester);
      await tester.tap(find.byKey(const Key('custom_pedal_track2')));
      await tester.pumpAndSettle();
      expect(find.text('Track 2 · Bank A'), findsOneWidget);
      await tester.tap(find.byKey(const Key('custom_bank_1')));
      await tester.pumpAndSettle();
      expect(find.text('Track 2 · Bank B'), findsOneWidget);
      h.end();
    });

    testWidgets('a track pedal takes a Hold; Clear keeps its own', (
      tester,
    ) async {
      await openCustom(tester);
      await tester.tap(find.byKey(const Key('custom_pedal_track1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('custom_detail_hold')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pedal_choice_group_transport')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pedal_choice_command:tap-tempo')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('custom_save')));
      await tester.pumpAndSettle();
      expect(
        h.control.state.pedalSetup.customFor(PedalButton.track1, bank: 0).hold,
        const CommandAction(ControlCommand.tapTempo),
      );

      await tester.tap(find.byKey(const Key('open')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('custom_pedal_clear')));
      await tester.pumpAndSettle();
      expect(find.textContaining('· fixed'), findsNWidgets(3));
      await tester.tap(find.byKey(const Key('custom_detail_hold')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('pedal_choice_picker')), findsNothing);
      h.end();
    });

    testWidgets('the chooser searches every group, and None clears', (
      tester,
    ) async {
      await openCustom(tester);
      await tester.tap(find.byKey(const Key('custom_pedal_track1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('custom_detail_hold')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pedal_choice_group_transport')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('pedal_choice_mode:tuner')), findsNothing);
      await tester.tap(find.byKey(const Key('pedal_choice_search')));
      await tester.pumpAndSettle();
      final sheet = find.byKey(const Key('console_rename_sheet'));
      for (final letter in 'tuner'.split('')) {
        await tester.tap(
          find.descendant(of: sheet, matching: find.text(letter)).last,
        );
        await tester.pump();
      }
      await tester.tap(find.descendant(of: sheet, matching: find.text('Save')));
      await tester.pumpAndSettle();
      // Tuner mode is found though its group is not the open one.
      expect(find.byKey(const Key('pedal_choice_mode:tuner')), findsOneWidget);
      expect(find.byKey(const Key('pedal_choice_mode:fx')), findsNothing);
      await tester.tap(find.byKey(const Key('pedal_choice_mode:tuner')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('custom_detail_hold')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pedal_choice_none')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('pedal_choice_picker')), findsNothing);
      h.end();
    });
  });
}
