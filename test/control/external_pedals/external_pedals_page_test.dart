import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/common/board_parts.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/external_controls.dart';
import 'package:segno/control/binding/external_expression.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/binding/pedal_colours.dart';
import 'package:segno/control/binding/pedal_led_map.dart';
import 'package:segno/control/binding/pedal_setup.dart';
import 'package:segno/control/cubit/control_cubit.dart';
import 'package:segno/control/view/custom_setup/custom_setup_page.dart';
import 'package:segno/control/view/external_pedals/external_pedal_drawings.dart';
import 'package:segno/control/view/external_pedals/external_pedals_page.dart';
import 'package:segno/control/view/external_pedals/external_setup_flows.dart';
import 'package:segno/control/view/pedal_setup/external_control_target_list.dart';

import '../../helpers/row_edges.dart';
import '../../helpers/text_fit.dart';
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
  // The sheets are measured in the faces the console draws.
  setUpAll(loadBundledFonts);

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
      home: _Opener((context) => openExternalPedals(jack: focus)),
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

    // The usual wiring is read however the pedal was parked.
    for (final (parked, start) in [
      ('at the toe', 255),
      ('in the middle', 100),
      ('at the heel', 4),
    ]) {
      testWidgets('Rock on a pedal parked $parked waits for the toe after a '
          'pause at the heel', (tester) async {
        await openPedals(tester, ctrl1: expressionJack());
        void read(int value) => h.reading(
          PedalCtrlJack.ctrl1,
          kind: PedalCtrlKind.expression,
          value: value,
        );
        double? position() => tester
            .widget<ExpressionPedalDrawing>(
              find.descendant(
                of: find.byType(TravelFlow),
                matching: find.byType(ExpressionPedalDrawing),
              ),
            )
            .position;

        read(start);
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('ext_teach_ctrl1')));
        await tester.pumpAndSettle();
        await tester.pump(TravelFlow.rest * 2);
        const heelFirst = 'Heel down, then rock it to the toe';
        expect(find.text(heelFirst), findsOneWidget);
        expect(position(), start / 255);

        for (final value in [start ~/ 2, 0]) {
          read(value);
          await tester.pumpAndSettle();
          expect(find.text(heelFirst), findsOneWidget);
          expect(position(), value / 255);
        }
        await tester.pump(TravelFlow.rest * 2);
        expect(find.text('Got it'), findsNothing);
        expect(find.text(heelFirst), findsOneWidget);

        read(120);
        await tester.pumpAndSettle();
        expect(find.text('Keep going, all the way to the toe'), findsOneWidget);
        read(255);
        await tester.pump();
        await tester.pump(TravelFlow.rest);
        expect(find.text('Got it'), findsOneWidget);
        expect(position(), 1);
        await tester.pump(const Duration(milliseconds: 600));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('ext_set_done')));
        await tester.pumpAndSettle();
        expect(
          saved(PedalCtrlJack.ctrl1).expression.calibration,
          ExpressionCalibration(heel: 0, toe: 255),
        );
        h.end();
      });
    }

    testWidgets("Done then Back keeps the pedal, and not the other jack's "
        'draft', (tester) async {
      await openPedals(tester, ctrl1: expressionJack());
      await tester.tap(find.byKey(const Key('ext_type_ctrl2_dualSwitch')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('ext_teach_ctrl1')));
      await tester.pumpAndSettle();
      await rockToToe(tester);
      expect(saved(PedalCtrlJack.ctrl1).expression.calibration, isNull);
      await tester.tap(find.byKey(const Key('ext_set_done')));
      await tester.pumpAndSettle();
      final travel = ExpressionCalibration(heel: 12, toe: 230);
      expect(saved(PedalCtrlJack.ctrl1).expression.calibration, travel);
      // The other jack is still a draft on the page.
      expect(find.byKey(const Key('ext_learn_ctrl2')), findsOneWidget);
      expect(
        find.byKey(const Key('ext_hardware_ctrl2_latching')),
        findsOneWidget,
      );
      expect(
        saved(PedalCtrlJack.ctrl2).type,
        isNot(ExternalJackType.dualSwitch),
      );
      await tester.tap(find.byKey(const Key('board_header_leading')));
      await tester.pumpAndSettle();
      // Back asks about it, and Don't save drops that draft alone.
      await tester.tap(find.byKey(const Key('leave_discard')));
      await tester.pumpAndSettle();
      expect(find.byType(ExternalPedalsPage), findsNothing);
      expect(saved(PedalCtrlJack.ctrl1).expression.calibration, travel);
      expect(
        saved(PedalCtrlJack.ctrl2).type,
        isNot(ExternalJackType.dualSwitch),
      );
      h.end();
    });

    testWidgets('a Done that is refused stays a draft and says why', (
      tester,
    ) async {
      // Its value reaches an effect once the jack is an expression one.
      await openPedals(
        tester,
        ctrl1: ExternalJackSetup(
          expression: ExternalExpressionSetup(
            mappings: [
              ExpressionMapping(
                target: const FxParamTarget(
                  address: FxAddress(stage: FxStage.track),
                  slotId: 'drive-1',
                  param: 0,
                ),
              ),
            ],
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('ext_type_ctrl1_expression')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('ext_teach_ctrl1')));
      await tester.pumpAndSettle();
      await rockToToe(tester);
      when(() => h.looper.fxReachFits(any())).thenReturn(false);
      await tester.tap(find.byKey(const Key('ext_set_done')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('ext_save_error')), findsOneWidget);
      expect(saved(PedalCtrlJack.ctrl1).expression.calibration, isNull);
      // The page kept it: Save takes it once it fits.
      when(() => h.looper.fxReachFits(any())).thenReturn(true);
      await tester.tap(find.byKey(const Key('ext_save')));
      await tester.pumpAndSettle();
      expect(
        saved(PedalCtrlJack.ctrl1).expression.calibration,
        ExpressionCalibration(heel: 12, toe: 230),
      );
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

    testWidgets('values of effects that are gone say which track each was on', (
      tester,
    ) async {
      await openPedals(
        tester,
        ctrl1: ExternalJackSetup(
          type: ExternalJackType.expression,
          expression: ExternalExpressionSetup(
            mappings: [
              for (final track in [0, 1])
                ExpressionMapping(
                  target: FxParamTarget(
                    address: FxAddress(stage: FxStage.track, index: track),
                    slotId: 'gone-$track',
                    param: 0,
                  ),
                ),
            ],
          ),
        ),
      );
      expect(find.text('TRACK 1'), findsOneWidget);
      expect(find.text('TRACK 2'), findsOneWidget);
      expect(find.text('Its effect was removed'), findsNWidgets(2));
      expect(find.textContaining('Missing'), findsNothing);
      expect(find.textContaining('gone-'), findsNothing);
      h.end();
    });

    for (final (where, opensRow) in [
      ('on its row', false),
      ('in its dialog', true),
    ]) {
      testWidgets('another value in place of a removed effect, chosen $where, '
          'keeps the range', (tester) async {
        const gone = FxParamTarget(
          address: FxAddress(stage: FxStage.track),
          slotId: 'gone',
          param: 0,
        );
        final row = 'ext_value_${gone.canonicalString()}';
        await openPedals(
          tester,
          ctrl1: ExternalJackSetup(
            type: ExternalJackType.expression,
            expression: ExternalExpressionSetup(
              mappings: [
                ExpressionMapping(target: gone, heel: 0.2, toe: 0.75),
                ExpressionMapping(target: const MasterGainTarget()),
              ],
            ),
          ),
        );
        if (opensRow) {
          await tester.tap(find.byKey(Key(row)));
          await tester.pumpAndSettle();
          await tester.tap(find.byKey(const Key('external_change_control')));
        } else {
          await tester.tap(find.byKey(Key('${row}_choose')));
        }
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('expression_kind_output')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('expression_destination_click')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(
            Key(
              'expression_target_'
              '${const ClickVolumeTarget().canonicalString()}',
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          saved(PedalCtrlJack.ctrl1).expression.mappings.first.target,
          gone,
        );
        await tester.tap(find.byKey(const Key('ext_save')));
        await tester.pumpAndSettle();
        expect(saved(PedalCtrlJack.ctrl1).expression.mappings, [
          ExpressionMapping(
            target: const ClickVolumeTarget(),
            heel: 0.2,
            toe: 0.75,
          ),
          ExpressionMapping(target: const MasterGainTarget()),
        ]);
        h.end();
      });
    }

    testWidgets("a removed effect's range stays at or under a fader's unity", (
      tester,
    ) async {
      const gone = FxParamTarget(
        address: FxAddress(stage: FxStage.track),
        slotId: 'gone',
        param: 0,
      );
      const fader = TrackVolumeTarget(0);
      await openPedals(
        tester,
        ctrl1: ExternalJackSetup(
          type: ExternalJackType.expression,
          expression: ExternalExpressionSetup(
            mappings: [ExpressionMapping(target: gone, heel: 0.92, toe: 1)],
          ),
        ),
      );
      await tester.tap(
        find.byKey(Key('ext_value_${gone.canonicalString()}_choose')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('expression_kind_recordedTrack')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('expression_destination_track:0')));
      await tester.pumpAndSettle();
      await tester.tap(
        find.byKey(Key('expression_target_${fader.canonicalString()}')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('ext_save')));
      await tester.pumpAndSettle();
      final kept = saved(PedalCtrlJack.ctrl1).expression.mappings.single;
      expect(
        (kept.target, kept.heel, kept.toe),
        (fader, 0.92 * fader.mappingTop, fader.mappingTop),
      );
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

  group('the pedal just plugged in', () {
    testWidgets('teach starts Rock on an expression pedal, and the jack '
        'becomes one', (tester) async {
      await h.pump(
        tester,
        home: _Opener(
          (_) => openExternalPedals(jack: PedalCtrlJack.ctrl1, teach: true),
        ),
      );
      h.reading(PedalCtrlJack.ctrl1, kind: PedalCtrlKind.expression, value: 12);
      await tester.pump();
      await tester.tap(find.byKey(const Key('open')));
      await tester.pumpAndSettle();
      expect(find.byType(TravelFlow), findsOneWidget);
      await rockToToe(tester);
      await tester.tap(find.byKey(const Key('ext_set_done')));
      await tester.pumpAndSettle();
      expect(saved(PedalCtrlJack.ctrl1).type, ExternalJackType.expression);
      h.end();
    });

    testWidgets('teach starts Learn on a footswitch', (tester) async {
      await h.pump(
        tester,
        home: _Opener(
          (_) => openExternalPedals(jack: PedalCtrlJack.ctrl2, teach: true),
        ),
      );
      await step(tester, PedalCtrlContact.tip);
      await tester.tap(find.byKey(const Key('open')));
      await tester.pumpAndSettle();
      expect(find.byType(SwitchLearnFlow), findsOneWidget);
      h.end();
    });
  });

  testWidgets('a removed effect lines up with the rows around it', (
    tester,
  ) async {
    const track = FxAddress(stage: FxStage.track);
    const goneSweep = FxParamTarget(address: track, slotId: 'gone', param: 0);
    const goneSwitch = FxSlotTarget(address: track, slotId: 'gone');
    const kept = FxSlotTarget(address: track, slotId: 'drive-1');
    await openPedals(
      tester,
      ctrl1: ExternalJackSetup(
        type: ExternalJackType.expression,
        expression: ExternalExpressionSetup(
          mappings: [
            ExpressionMapping(target: const TrackVolumeTarget(1)),
            ExpressionMapping(target: goneSweep),
          ],
        ),
      ),
      ctrl2: ExternalJackSetup(
        type: ExternalJackType.dualSwitch,
        dualFirst: ExternalSwitchSetup(
          controls: ExternalControls(
            activations: const [
              ExternalActivation(target: goneSwitch),
              ExternalActivation(target: kept),
            ],
          ),
        ),
      ),
    );
    RowEdges edges(PedalCtrlJack jack, String text) => rowEdges(
      tester,
      text: find
          .descendant(
            of: find.byKey(Key('ext_jack_${jack.name}')),
            matching: find.text(text),
          )
          .first,
      chevrons: find.byWidgetPredicate(
        (w) => w is BoardGlyphView && w.glyph == BoardGlyph.chevron,
      ),
    );
    for (final (removed, others) in [
      (
        edges(PedalCtrlJack.ctrl1, 'TRACK 1'),
        [edges(PedalCtrlJack.ctrl1, 'TRACK 2 · Volume')],
      ),
      (
        edges(PedalCtrlJack.ctrl2, 'TRACK 1'),
        [
          for (final row in ['Tip', 'Ring', 'Overdrive'])
            edges(PedalCtrlJack.ctrl2, row),
        ],
      ),
    ]) {
      expect(removed.dot, isNotNull);
      for (final other in others) {
        expect(removed.dot, other.dot);
        expect(removed.text, other.text);
        expect(removed.chevron.left, other.chevron.left);
      }
    }
    for (final (jack, id) in [
      (PedalCtrlJack.ctrl1, 'ext_value_${goneSweep.canonicalString()}'),
      (PedalCtrlJack.ctrl2, 'ext_control_$goneSwitch'),
    ]) {
      final row = tester.getRect(find.byKey(Key(id)));
      final button = tester.getRect(find.byKey(Key('${id}_choose')));
      expect(button.center.dy, row.center.dy);
      expect(edges(jack, 'TRACK 1').chevron.center.dy, row.center.dy);
    }
    h.end();
  });

  testWidgets("a switch's removed effect gives way to another effect, under "
      'the same condition', (tester) async {
    const gone = FxSlotTarget(
      address: FxAddress(stage: FxStage.track),
      slotId: 'gone',
    );
    const other = FxSlotTarget(
      address: FxAddress(stage: FxStage.track),
      slotId: 'drive-1',
    );
    await openPedals(
      tester,
      ctrl1: ExternalJackSetup(
        single: ExternalSwitchSetup(
          controls: ExternalControls(
            activations: const [
              ExternalActivation(
                target: gone,
                condition: ExternalCondition.off,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(Key('ext_control_${gone}_choose')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('expression_kind_recordedTrack')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('expression_destination_track:0')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(Key('external_pick_${externalControlKey(other)}')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('ext_save')));
    await tester.pumpAndSettle();
    expect(saved(PedalCtrlJack.ctrl1).single.controls.activations, const [
      ExternalActivation(target: other, condition: ExternalCondition.off),
    ]);
    h.end();
  });

  testWidgets("a switch's value on a removed effect gives way to another "
      'value, with its two values', (tester) async {
    const gone = FxParamTarget(
      address: FxAddress(stage: FxStage.track),
      slotId: 'gone',
      param: 0,
    );
    await openPedals(
      tester,
      ctrl1: ExternalJackSetup(
        single: ExternalSwitchSetup(
          controls: ExternalControls(
            parameters: [
              ExternalParameter(target: gone, active: 0.6, inactive: 0.1),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(Key('ext_control_${gone}_choose')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('expression_kind_output')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('expression_destination_click')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(
        Key('expression_target_${const ClickVolumeTarget().canonicalString()}'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('ext_save')));
    await tester.pumpAndSettle();
    expect(saved(PedalCtrlJack.ctrl1).single.controls.parameters, [
      ExternalParameter(
        target: const ClickVolumeTarget(),
        active: 0.6,
        inactive: 0.1,
      ),
    ]);
    h.end();
  });

  testWidgets('a value kept on a switch shows, and Remove takes it off', (
    tester,
  ) async {
    await openPedals(
      tester,
      ctrl1: ExternalJackSetup(
        single: ExternalSwitchSetup(
          controls: ExternalControls(
            parameters: [
              ExternalParameter(
                target: const MasterGainTarget(),
                active: 1,
                inactive: 0,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.tap(
      find.byKey(Key('ext_control_${const MasterGainTarget()}')),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('external_change_control')), findsNothing);
    await tester.tap(find.byKey(const Key('external_remove_control')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('ext_save')));
    await tester.pumpAndSettle();
    expect(saved(PedalCtrlJack.ctrl1).single.controls.isEmpty, isTrue);
    h.end();
  });

  for (final (name, open, edit, save) in [
    ('External pedals', openExternalPedals, 'ext_type_ctrl2_dualSwitch', 'ext'),
    ('Custom setup', openCustomSetup, 'custom_pedal_track1', 'custom'),
  ]) {
    testWidgets('Save on $name keeps the lights and colours chosen since it '
        'opened', (tester) async {
      await h.pump(tester, home: _Opener((_) => open()));
      await tester.tap(find.byKey(const Key('open')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key(edit)));
      await tester.pumpAndSettle();
      if (save == 'custom') {
        await tester.tap(find.byKey(const Key('custom_detail_hold')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('pedal_choice_group_transport')));
        await tester.pumpAndSettle();
        await tester.tap(
          find.byKey(const Key('pedal_choice_command:tap-tempo')),
        );
        await tester.pumpAndSettle();
      }
      final before = h.control.state.pedalSetup;
      h.control
        ..changePedalLights(
          (lights) => lights.withColour(PedalLight.playing, ledAmber),
        )
        ..changePedalColours(
          (colours) => colours.withSet(PedalColourSet.allWhite),
        );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key('${save}_save')));
      await tester.pumpAndSettle();
      final now = h.control.state.pedalSetup;
      expect(now.leds.of(PedalLight.playing), ledAmber);
      expect(now.colours.set, PedalColourSet.allWhite);
      expect(
        now.copyWith(leds: before.leds, colours: before.colours),
        isNot(before),
      );
      h.end();
    });
  }

  group('CustomSetupPage', () {
    Future<void> openCustom(WidgetTester tester) async {
      await h.pump(tester, home: _Opener((_) => openCustomSetup()));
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

    testWidgets("Back asks about changes: Cancel stays, Don't save drops them "
        'and Save saves them', (tester) async {
      Future<void> tap(String key) async {
        await tester.tap(find.byKey(Key(key)));
        await tester.pumpAndSettle();
      }

      Future<void> change() async {
        await tap('custom_pedal_track1');
        await tap('custom_detail_hold');
        await tap('pedal_choice_group_transport');
        await tap('pedal_choice_command:tap-tempo');
        await tap('board_header_leading');
      }

      await openCustom(tester);
      final before = h.control.state.pedalSetup;
      await change();
      expect(find.byKey(const Key('leave_sheet')), findsOneWidget);
      await tap('leave_cancel');
      expect(find.byType(CustomSetupPage), findsOneWidget);
      await tap('board_header_leading');
      await tap('leave_discard');
      expect(find.byType(CustomSetupPage), findsNothing);
      expect(h.control.state.pedalSetup, before);

      await tap('open');
      await change();
      await tap('leave_save');
      expect(find.byType(CustomSetupPage), findsNothing);
      expect(
        h.control.state.pedalSetup.customFor(PedalButton.track1, bank: 0).hold,
        const CommandAction(ControlCommand.tapTempo),
      );
      h.end();
    });

    testWidgets('a While held Press with a Hold turns Save off and says why, '
        'and nothing is saved', (tester) async {
      await openCustom(tester);
      await h.control.setPedalSetup(
        const PedalSetup().withCustom(
          PedalButton.track1,
          bank: 0,
          pair: const ControlGesturePair(
            press: InstrumentNoteAction(
              instrument: 'a',
              notes: [60],
              hold: InstrumentHold.held,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('custom_pedal_track1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('custom_detail_hold')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pedal_choice_group_transport')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('pedal_choice_command:tap-tempo')));
      await tester.pumpAndSettle();
      expect(
        find.text('Track 1: While held needs Hold set to None.'),
        findsOneWidget,
      );
      await tester.tap(find.byKey(const Key('custom_save')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('custom_save')), findsOneWidget);
      expect(
        h.control.state.pedalSetup.customFor(PedalButton.track1, bank: 0).hold,
        isNull,
      );
      h.end();
    });

    testWidgets('a press on the floor picks the pedal, runs nothing and '
        'blinks its light until the page closes', (tester) async {
      await openCustom(tester);
      h.connect();
      final mode = h.control.state.mode;
      h.transport.press(PedalButton.track3, down: true);
      await tester.pump();
      await tester.pump();
      expect(find.text('Picked from the floor'), findsOneWidget);
      expect(find.text('Track 3 · Bank A'), findsOneWidget);
      bool lit() => h.pedal.lastFrame!.isLit(PedalButton.track3);
      expect(lit(), isTrue);
      // The lit half is a held pedal's light, brighter than any glow.
      expect(
        h.pedal.lastFrame!.colorFor(PedalButton.track3),
        PedalColor.defaultColor,
      );
      await tester.pump(ControlCubit.floorPickBlinkTime);
      expect(lit(), isFalse);
      await tester.pump(ControlCubit.floorPickBlinkTime);
      expect(lit(), isTrue);
      h.transport
        ..press(PedalButton.track3, down: false)
        ..press(PedalButton.mode, down: true)
        ..press(PedalButton.mode, down: false);
      await tester.pump(const Duration(milliseconds: 50));
      expect(h.control.state.mode, mode);
      expect(find.byKey(const Key('custom_detail_title')), findsOneWidget);

      await tester.tap(find.byKey(const Key('custom_pedal_track1')));
      await tester.pumpAndSettle();
      expect(find.text('Custom setup'), findsOneWidget);

      await tester.tap(find.byKey(const Key('custom_cancel')));
      await tester.pumpAndSettle();
      h.transport
        ..press(PedalButton.mode, down: true)
        ..press(PedalButton.mode, down: false);
      await tester.pumpAndSettle();
      expect(h.control.state.mode, isNot(mode));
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
