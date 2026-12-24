@Tags(['screenshots'])
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/app/segno_navigator.dart';
import 'package:segno/control/binding/control_action.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/binding/external_controls.dart';
import 'package:segno/control/binding/external_expression.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/binding/fx_binding_target.dart';
import 'package:segno/control/binding/pedal_setup.dart';
import 'package:segno/control/view/external_pedals/external_pedal_parts.dart';

import '../control/external_pedals/external_harness.dart';
import '../helpers/helpers.dart';

class _Opener extends StatelessWidget {
  const new(this.open);

  final Future<void> Function(BuildContext context) open;

  @override
  Widget build(BuildContext context) => GestureDetector(
    key: const Key('open'),
    behavior: HitTestBehavior.opaque,
    onTap: () => open(context),
  );
}

/// The External pedals and Custom setup boards (SEG-238 part 11c), at the
/// console's size, and the frames of their sheets opening and closing.
void main() {
  setUpAll(() async {
    if (rendersScreenshots) await loadScreenshotFonts();
  });

  final h = ExternalHarness()..register();

  final ctrl1 = ExternalJackSetup(
    type: ExternalJackType.expression,
    expression: ExternalExpressionSetup(
      calibration: ExpressionCalibration(heel: 0, toe: 255),
      mappings: [
        ExpressionMapping(target: const TrackVolumeTarget(0)),
        ExpressionMapping(
          target: const MasterGainTarget(),
          heel: 0.1,
          toe: 0.6,
        ),
      ],
    ),
  );
  const ctrl2 = ExternalJackSetup(
    type: ExternalJackType.dualSwitch,
    dualFirst: ExternalSwitchSetup(
      gestures: ControlGesturePair(
        press: CommandAction(ControlCommand.tapTempo),
      ),
    ),
    dualSecond: ExternalSwitchSetup(
      gestures: ControlGesturePair(
        press: CommandAction(ControlCommand.nextBank),
        hold: CommandAction(ControlCommand.recordPerformance),
      ),
    ),
  );

  Future<void> shot(WidgetTester tester, String name) => expectLater(
    find.byType(MaterialApp),
    matchesGoldenFile('goldens/part11c/$name.png'),
  );

  /// Every frame of the next 20 at 60 Hz, numbered from [start].
  Future<int> frames(WidgetTester tester, String film, int start) async {
    var n = start;
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(microseconds: 16667));
      await expectLater(
        find.byType(MaterialApp),
        matchesGoldenFile(
          'goldens/part11c_frames/$film/frame_${n.toString().padLeft(4, '0')}.png',
        ),
      );
      n++;
    }
    return n;
  }

  Future<void> openPedals(WidgetTester tester, {Locale? locale}) async {
    await h.pump(
      tester,
      jack: ctrl1,
      ctrl2: ctrl2,
      locale: locale,
      home: _Opener((context) => openExternalPedals(jack: PedalCtrlJack.ctrl1)),
    );
    h
      ..reading(PedalCtrlJack.ctrl1, kind: PedalCtrlKind.expression, value: 163)
      ..reading(
        PedalCtrlJack.ctrl2,
        kind: PedalCtrlKind.switchPedal,
        value: 255,
        contact: PedalCtrlContact.ring,
      );
    await tester.tap(find.byKey(const Key('open')));
    await tester.pumpAndSettle();
  }

  for (final locale in const [Locale('en'), Locale('es')]) {
    testWidgets('ExternalJacks ${locale.languageCode}', (tester) async {
      await openPedals(tester, locale: locale);
      await shot(tester, 'ExternalJacks_${locale.languageCode}');
      h.end();
    }, skip: !rendersScreenshots);

    testWidgets('removed effects ${locale.languageCode}', (tester) async {
      const track = FxAddress(stage: FxStage.track);
      await h.pump(
        tester,
        jack: ExternalJackSetup(
          type: ExternalJackType.expression,
          expression: ExternalExpressionSetup(
            calibration: ExpressionCalibration(heel: 0, toe: 255),
            mappings: [
              ExpressionMapping(target: const TrackVolumeTarget(0)),
              ExpressionMapping(
                target: const FxParamTarget(
                  address: track,
                  slotId: 'gone',
                  param: 0,
                ),
                heel: 0.2,
                toe: 0.7,
              ),
            ],
          ),
        ),
        ctrl2: ctrl2.withSwitch(
          0,
          ctrl2
              .switchAt(0)!
              .copyWith(
                controls: ExternalControls(
                  activations: const [
                    ExternalActivation(
                      target: FxSlotTarget(address: track, slotId: 'gone'),
                    ),
                    ExternalActivation(
                      target: FxSlotTarget(address: track, slotId: 'drive-1'),
                    ),
                  ],
                ),
              ),
        ),
        locale: locale,
        home: _Opener((_) => openExternalPedals()),
      );
      h.reading(
        PedalCtrlJack.ctrl1,
        kind: PedalCtrlKind.expression,
        value: 163,
      );
      await tester.tap(find.byKey(const Key('open')));
      await tester.pumpAndSettle();
      await shot(tester, 'ExternalJacksRemoved_${locale.languageCode}');
      h.end();
    }, skip: !rendersScreenshots);

    testWidgets('CustomEditor ${locale.languageCode}', (tester) async {
      await h.pump(
        tester,
        locale: locale,
        home: _Opener((_) => openCustomSetup()),
      );
      await tester.tap(find.byKey(const Key('open')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('custom_pedal_track2')));
      await tester.pumpAndSettle();
      await shot(tester, 'CustomEditor_${locale.languageCode}');
      h.end();
    }, skip: !rendersScreenshots);

    testWidgets('CustomChooser ${locale.languageCode}', (tester) async {
      await h.pump(
        tester,
        locale: locale,
        home: _Opener((_) => openCustomSetup()),
      );
      await tester.tap(find.byKey(const Key('open')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('custom_pedal_track2')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('custom_detail_hold')));
      await tester.pumpAndSettle();
      await shot(tester, 'CustomChooser_${locale.languageCode}');
      h.end();
    }, skip: !rendersScreenshots);
  }

  testWidgets("a value's range", (tester) async {
    await openPedals(tester);
    await tester.tap(find.byType(ExpressionValueRow).last);
    await tester.pumpAndSettle();
    await shot(tester, 'ValueRange');
    h.end();
  }, skip: !rendersScreenshots);

  testWidgets('CustomLearn, picked on the floor', (tester) async {
    await h.pump(tester, home: _Opener((_) => openCustomSetup()));
    h.connect();
    await tester.tap(find.byKey(const Key('open')));
    await tester.pumpAndSettle();
    h.transport.press(PedalButton.track3, down: true);
    await tester.pump();
    await tester.pump();
    h.transport.press(PedalButton.track3, down: false);
    await tester.pump(const Duration(milliseconds: 200));
    await shot(tester, 'CustomLearn');
    await tester.tap(find.byKey(const Key('custom_cancel')));
    await tester.pumpAndSettle();
    h.end();
  }, skip: !rendersScreenshots);

  testWidgets('the chooser opens and closes', (tester) async {
    await h.pump(tester, home: _Opener((_) => openCustomSetup()));
    await tester.tap(find.byKey(const Key('open')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('custom_pedal_track2')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('custom_detail_hold')));
    var n = await frames(tester, 'chooser', 0);
    await tester.tap(find.byKey(const Key('pedal_choice_group_transport')));
    n = await frames(tester, 'chooser', n);
    await tester.tapAt(const Offset(4, 4));
    n = await frames(tester, 'chooser', n);
    await tester.pumpAndSettle();
    h.end();
  }, skip: !rendersScreenshots);

  testWidgets('Learn, Pairs and SwitchSet, with the motion', (tester) async {
    await openPedals(tester);
    h.reading(
      PedalCtrlJack.ctrl2,
      kind: PedalCtrlKind.switchPedal,
      value: 0,
      contact: PedalCtrlContact.ring,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('ext_learn_ctrl2')));
    var n = await frames(tester, 'learn', 1);
    await tester.pumpAndSettle();
    await shot(tester, 'ExternalLearn_left');
    h.reading(PedalCtrlJack.ctrl2, kind: PedalCtrlKind.switchPedal, value: 255);
    n = await frames(tester, 'learn', n);
    h.reading(PedalCtrlJack.ctrl2, kind: PedalCtrlKind.switchPedal, value: 0);
    await tester.pumpAndSettle();
    await shot(tester, 'ExternalLearn');
    h.reading(
      PedalCtrlJack.ctrl2,
      kind: PedalCtrlKind.switchPedal,
      value: 255,
      contact: PedalCtrlContact.ring,
    );
    n = await frames(tester, 'learn', n);
    await tester.pumpAndSettle();
    await shot(tester, 'ExternalPairs');
    await tester.tap(find.byKey(const Key('ext_pair_0')));
    n = await frames(tester, 'learn', n);
    await tester.pumpAndSettle();
    await shot(tester, 'ExternalSwitchSet');
    await tester.tap(find.byKey(const Key('board_setup_sheet_cancel')));
    await frames(tester, 'learn', n);
    await tester.pumpAndSettle();
    h.end();
  }, skip: !rendersScreenshots);

  testWidgets('Rock and ExprSet, with the motion', (tester) async {
    await openPedals(tester);
    h.reading(PedalCtrlJack.ctrl1, kind: PedalCtrlKind.expression, value: 10);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('ext_teach_ctrl1')));
    var n = await frames(tester, 'rock', 1);
    await tester.pumpAndSettle();
    for (final raw in [60, 120, 180]) {
      h.reading(
        PedalCtrlJack.ctrl1,
        kind: PedalCtrlKind.expression,
        value: raw,
      );
      n = await frames(tester, 'rock', n);
    }
    await shot(tester, 'ExternalRock');
    h.reading(PedalCtrlJack.ctrl1, kind: PedalCtrlKind.expression, value: 245);
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump(const Duration(milliseconds: 600));
    n = await frames(tester, 'rock', n);
    await tester.pumpAndSettle();
    await shot(tester, 'ExternalExprSet');
    await tester.tap(find.byKey(const Key('ext_set_done')));
    await frames(tester, 'rock', n);
    await tester.pumpAndSettle();
    h.end();
  }, skip: !rendersScreenshots);
}
