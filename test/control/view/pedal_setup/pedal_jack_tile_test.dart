import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:pedal_repository/testing.dart';
import 'package:segno/control/binding/external_pedal.dart';
import 'package:segno/control/view/pedal_setup/pedal_jack_tile.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/theme/theme.dart';

import '../../../helpers/helpers.dart';

void main() {
  late FakePedalLink transport;
  late PedalRepository pedal;

  Future<void> pump(
    WidgetTester tester, {
    required ExternalJackType type,
    VoidCallback? onTap,
  }) async {
    transport = FakePedalLink();
    pedal = PedalRepository(transport);
    final cubit = PedalCubit(pedal: pedal);
    addTearDown(() => unawaited(cubit.close()));
    await tester.pumpApp(
      BlocProvider.value(
        value: cubit,
        child: Center(
          child: PedalJackTile(
            jack: PedalCtrlJack.ctrl2,
            type: type,
            selected: false,
            onTap: onTap ?? () {},
          ),
        ),
      ),
    );
  }

  /// Whether the dot for the switch at [index] is lit.
  bool lit(WidgetTester tester, int index) {
    final box = tester.widget<DecoratedBox>(
      find.descendant(
        of: find.byKey(Key('external_contact_ctrl2_$index')),
        matching: find.byType(DecoratedBox),
      ),
    );
    return (box.decoration as BoxDecoration).color == SurfaceTheme.dark.success;
  }

  Future<void> contact(
    WidgetTester tester, {
    required PedalCtrlContact contact,
    required bool closed,
  }) async {
    transport.emit(
      CtrlMessage(
        jack: PedalCtrlJack.ctrl2,
        contact: contact,
        kind: PedalCtrlKind.switchPedal,
        value: closed ? 1 : 0,
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('each dot follows its own contact', (tester) async {
    await pump(tester, type: ExternalJackType.dualSwitch);
    transport.hello();
    await tester.pumpAndSettle();
    expect([lit(tester, 0), lit(tester, 1)], [false, false]);

    await contact(tester, contact: PedalCtrlContact.values[1], closed: true);
    expect([lit(tester, 0), lit(tester, 1)], [false, true]);

    await contact(tester, contact: PedalCtrlContact.values[1], closed: false);
    expect([lit(tester, 0), lit(tester, 1)], [false, false]);

    // The hello watchdog is a live timer until the transport is released.
    unawaited(pedal.dispose());
  });

  for (final (type, dots) in [
    (ExternalJackType.singleSwitch, 1),
    (ExternalJackType.dualSwitch, 2),
    (ExternalJackType.expression, 0),
  ]) {
    testWidgets('${type.name} has $dots contact dots', (tester) async {
      await pump(tester, type: type);
      for (var index = 0; index < 2; index++) {
        expect(
          find.byKey(Key('external_contact_ctrl2_$index')),
          index < dots ? findsOneWidget : findsNothing,
        );
      }
      unawaited(pedal.dispose());
    });
  }

  testWidgets('each dot names its switch to a screen reader', (tester) async {
    final semantics = tester.ensureSemantics();
    await pump(tester, type: ExternalJackType.dualSwitch);
    expect(
      [
        for (var index = 0; index < 2; index++)
          tester
              .getSemantics(find.byKey(Key('external_contact_ctrl2_$index')))
              .label,
      ],
      ['CTRL 2 · Button 1 · Contact', 'CTRL 2 · Button 2 · Contact'],
    );
    semantics.dispose();
    unawaited(pedal.dispose());
  });

  testWidgets('a tap on a dot opens the jack like the rest of the tile', (
    tester,
  ) async {
    var taps = 0;
    await pump(
      tester,
      type: ExternalJackType.singleSwitch,
      onTap: () => taps++,
    );
    await tester.tapAt(
      tester.getCenter(find.byKey(const Key('external_contact_ctrl2_0'))),
    );
    expect(taps, 1);
    unawaited(pedal.dispose());
  });
}
