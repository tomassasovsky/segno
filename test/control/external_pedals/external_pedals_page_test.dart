import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/external_expression.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/binding/pedal_setup.dart';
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

  ExternalJackSetup expressionJack({ExpressionCalibration? calibration}) =>
      ExternalJackSetup(
        type: ExternalJackType.expression,
        expression: ExternalExpressionSetup(
          calibration: calibration,
          mappings: [ExpressionMapping(target: const MasterGainTarget())],
        ),
      );

  /// Rocks CTRL 1 from heel to toe and rests there until "is set" shows.
  Future<void> rockToToe(WidgetTester tester) async {
    h.reading(PedalCtrlJack.ctrl1, kind: PedalCtrlKind.expression, value: 12);
    await tester.pump();
    h.reading(PedalCtrlJack.ctrl1, kind: PedalCtrlKind.expression, value: 230);
    await tester.pump();
    await tester.pump(TravelFlow.rest);
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
  }

  /// Steps on CTRL 2's [contact] and lets it straight back up.
  Future<void> step(WidgetTester tester, PedalCtrlContact contact) async {
    for (final value in [255, 0]) {
      h.reading(
        PedalCtrlJack.ctrl2,
        kind: PedalCtrlKind.switchPedal,
        value: value,
        contact: contact,
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
  }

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

    testWidgets('a While held Press with a Hold turns Save off and says why', (
      tester,
    ) async {
      await openPedals(
        tester,
        ctrl1: const ExternalJackSetup(
          single: ExternalSwitchSetup(
            gestures: ControlGesturePair(
              press: InstrumentNoteAction(
                instrument: 'keys',
                notes: [60],
                hold: InstrumentHold.held,
              ),
              hold: CommandAction(ControlCommand.undo),
            ),
          ),
        ),
      );
      expect(find.byKey(const Key('ext_held_conflict')), findsOneWidget);
      await tester.tap(find.byKey(const Key('ext_save')));
      await tester.pumpAndSettle();
      expect(find.byType(ExternalPedalsPage), findsOneWidget);
      h.end();
    });

    testWidgets('Rock takes the travel though the reading wanders at rest', (
      tester,
    ) async {
      await openPedals(tester, ctrl1: expressionJack());
      await tester.tap(find.byKey(const Key('ext_teach_ctrl1')));
      await tester.pumpAndSettle();
      h.reading(PedalCtrlJack.ctrl1, kind: PedalCtrlKind.expression, value: 12);
      await tester.pump();
      h.reading(
        PedalCtrlJack.ctrl1,
        kind: PedalCtrlKind.expression,
        value: 230,
      );
      await tester.pump();
      // A pot at rest wanders a step either way.
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 200));
        h.reading(
          PedalCtrlJack.ctrl1,
          kind: PedalCtrlKind.expression,
          value: i.isEven ? 229 : 231,
        );
        await tester.pump();
      }
      expect(find.text('Got it'), findsOneWidget);
      await tester.tap(find.byKey(const Key('board_setup_sheet_cancel')));
      await tester.pumpAndSettle();
      h.end();
    });

    testWidgets('the jack moves nothing until the Rock sheet closes', (
      tester,
    ) async {
      await openPedals(
        tester,
        ctrl1: expressionJack(
          calibration: ExpressionCalibration(heel: 0, toe: 255),
        ),
      );
      await tester.tap(find.byKey(const Key('ext_teach_ctrl1')));
      await tester.pumpAndSettle();
      await rockToToe(tester);
      expect(find.text('CTRL 1 is set'), findsOneWidget);
      clearInteractions(h.looper);
      for (final value in [90, 140, 200]) {
        h.reading(
          PedalCtrlJack.ctrl1,
          kind: PedalCtrlKind.expression,
          value: value,
        );
        await tester.pump();
      }
      verifyNever(() => h.looper.setMasterGain(any()));
      await tester.tap(find.byKey(const Key('ext_set_done')));
      await tester.pumpAndSettle();
      h.end();
    });

    testWidgets('Change on "is set" starts Rock again and saves nothing', (
      tester,
    ) async {
      await openPedals(tester, ctrl1: expressionJack());
      await tester.tap(find.byKey(const Key('ext_teach_ctrl1')));
      await tester.pumpAndSettle();
      await rockToToe(tester);
      await tester.tap(find.byKey(const Key('ext_found_change')));
      await tester.pumpAndSettle();
      expect(find.text('Rock it heel to toe'), findsOneWidget);
      expect(find.text('Got it'), findsNothing);
      expect(saved(PedalCtrlJack.ctrl1).expression.calibration, isNull);
      h.end();
    });

    testWidgets('another value starts on its own whole range', (tester) async {
      await openPedals(
        tester,
        ctrl1: ExternalJackSetup(
          type: ExternalJackType.expression,
          expression: ExternalExpressionSetup(
            mappings: [
              ExpressionMapping(
                target: const MasterGainTarget(),
                heel: 0.2,
                toe: 0.75,
              ),
            ],
          ),
        ),
      );
      await tester.tap(
        find.byKey(
          Key('ext_value_${const MasterGainTarget().canonicalString()}'),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('external_change_control')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('expression_kind_output')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('expression_destination_click')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(
          Key(
            'expression_target_${const ClickVolumeTarget().canonicalString()}',
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('ext_save')));
      await tester.pumpAndSettle();
      final mapping = saved(PedalCtrlJack.ctrl1).expression.mappings.single;
      expect(mapping.target, const ClickVolumeTarget());
      expect((mapping.heel, mapping.toe), (0, 1));
      h.end();
    });

    testWidgets('Change on "is set" starts Learn again and saves nothing', (
      tester,
    ) async {
      await openPedals(tester);
      await tester.tap(find.byKey(const Key('ext_learn_ctrl2')));
      await tester.pumpAndSettle();
      await step(tester, PedalCtrlContact.tip);
      await step(tester, PedalCtrlContact.ring);
      await tester.tap(find.byKey(const Key('ext_pair_0')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('ext_found_change')));
      await tester.pumpAndSettle();
      expect(find.text('Step on the left one'), findsOneWidget);
      expect(
        saved(PedalCtrlJack.ctrl2).type,
        isNot(ExternalJackType.dualSwitch),
      );
      h.end();
    });

    testWidgets('one switch found on the ring asks again', (tester) async {
      await openPedals(tester);
      await tester.tap(find.byKey(const Key('ext_learn_ctrl2')));
      await tester.pumpAndSettle();
      await step(tester, PedalCtrlContact.ring);
      await tester.tap(find.byKey(const Key('ext_learn_one_switch')));
      await tester.pumpAndSettle();
      expect(find.text('Step on the left one'), findsOneWidget);
      expect(find.textContaining('That switch is on the ring'), findsOneWidget);
      h.end();
    });

    testWidgets('an unplug during Learn is not a switch opening', (
      tester,
    ) async {
      await openPedals(tester);
      await tester.tap(find.byKey(const Key('ext_learn_ctrl2')));
      await tester.pumpAndSettle();
      // The left switch goes down and stays: latching.
      h.reading(
        PedalCtrlJack.ctrl2,
        kind: PedalCtrlKind.switchPedal,
        value: 255,
      );
      await tester.pump();
      h.reading(PedalCtrlJack.ctrl2, kind: PedalCtrlKind.none, value: 0);
      await tester.pump(const Duration(seconds: 1));
      h.reading(
        PedalCtrlJack.ctrl2,
        kind: PedalCtrlKind.switchPedal,
        value: 255,
        contact: PedalCtrlContact.ring,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('ext_pair_0')));
      await tester.pumpAndSettle();
      expect(find.text('Two latching switches on CTRL 2'), findsOneWidget);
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

    testWidgets('a track pedal takes a Hold, and so does Clear', (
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
      // As on the Pedals page, Clear's and Rec/Play's Holds show what is
      // stored and can be changed.
      await tester.tap(find.byKey(const Key('custom_pedal_clear')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('custom_detail_hold')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pedal_choice_group_transport')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pedal_choice_command:tap-tempo')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('custom_pedal_recPlay')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('custom_detail_hold')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('pedal_choice_picker')), findsOneWidget);
      await tester.tap(find.byKey(const Key('pedal_choice_none')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('custom_save')));
      await tester.pumpAndSettle();
      expect(
        h.control.state.pedalSetup.customFor(PedalButton.clear, bank: 0).hold,
        const CommandAction(ControlCommand.tapTempo),
      );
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
