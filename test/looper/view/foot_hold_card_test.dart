import 'dart:async';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/control/control.dart';
import 'package:segno/looper/view/foot_hold_card.dart';

import '../../helpers/helpers.dart';

class _Control extends MockCubit<ControlState> implements ControlCubit;

/// Publishes its state as the real cubit does: at once, before its listeners
/// hear of it.
class _LiveControl extends Cubit<ControlState> implements ControlCubit {
  new() : super(const ControlState());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const threshold = Duration(milliseconds: 800);

  group('footHoldFrame', () {
    FootHoldFrame at(
      FootHoldPhase phase,
      int ms, {
      double from = 0,
      bool reduced = false,
    }) => footHoldFrame(
      phase: phase,
      elapsed: Duration(milliseconds: ms),
      threshold: threshold,
      from: from,
      reduced: reduced,
    );

    test('held: fills linearly over the hold time and grows to 1.03', () {
      expect(at(FootHoldPhase.holding, 400).progress, closeTo(0.5, 1e-9));
      expect(at(FootHoldPhase.holding, 400).scale, closeTo(1.015, 1e-9));
      expect(at(FootHoldPhase.holding, 800).progress, 1);
      expect(at(FootHoldPhase.holding, 900).scale, closeTo(1.03, 1e-9));
      expect(at(FootHoldPhase.holding, 400).edge, 1);
    });

    test('held after a pause: the fill starts when the pause ends and is '
        'full when the hold fires', () {
      FootHoldFrame paused(int ms) => footHoldFrame(
        phase: FootHoldPhase.holding,
        elapsed: Duration(milliseconds: ms),
        threshold: threshold,
        pause: ControlCubit.clearTrackPause,
      );
      final fires = (ControlCubit.clearTrackPause + threshold).inMilliseconds;
      expect(paused(ControlCubit.clearTrackPause.inMilliseconds).progress, 0);
      expect(paused(fires - 1).progress, lessThan(1));
      expect(paused(fires).progress, 1);
    });

    test('fired: pops to 1.08 in 70 ms, settles, flashes, then fades', () {
      expect(at(FootHoldPhase.fired, 0).scale, closeTo(1.03, 1e-9));
      expect(at(FootHoldPhase.fired, 0).flash, closeTo(0.55, 1e-9));
      expect(at(FootHoldPhase.fired, 70).scale, closeTo(1.08, 1e-9));
      // The settle overshoots below 1 on its way back.
      final settle = [
        for (var ms = 71; ms < 260; ms++) at(FootHoldPhase.fired, ms).scale,
      ];
      expect(settle.reduce((a, b) => a < b ? a : b), lessThan(1));
      expect(at(FootHoldPhase.fired, 220).flash, 0);
      expect(at(FootHoldPhase.fired, 300).scale, 1);
      expect(at(FootHoldPhase.fired, 300).progress, 1);
      expect(at(FootHoldPhase.fired, 300).opacity, 1);
      expect(at(FootHoldPhase.fired, 475).opacity, inExclusiveRange(0, 1));
      expect(at(FootHoldPhase.fired, 550), same(FootHoldFrame.idle));
    });

    test('released early: drains from where it was over 150 ms', () {
      final start = at(FootHoldPhase.released, 0, from: 0.4);
      expect(start.progress, closeTo(0.4, 1e-9));
      expect(start.scale, closeTo(1.012, 1e-9));
      final mid = at(FootHoldPhase.released, 75, from: 0.4);
      expect(mid.progress, inExclusiveRange(0, 0.4));
      expect(mid.edge, inExclusiveRange(0, 1));
      expect(
        at(FootHoldPhase.released, 150, from: 0.4),
        same(FootHoldFrame.idle),
      );
    });

    test('reduced motion: the fill shows progress, nothing scales or '
        'flashes', () {
      expect(
        at(FootHoldPhase.holding, 400, reduced: true).progress,
        closeTo(0.5, 1e-9),
      );
      expect(at(FootHoldPhase.holding, 400, reduced: true).scale, 1);
      expect(at(FootHoldPhase.fired, 70, reduced: true).scale, 1);
      expect(at(FootHoldPhase.fired, 0, reduced: true).flash, 0);
    });
  });

  group('FootHoldCard', () {
    late _Control control;
    late StreamController<ControlState> states;

    setUp(() {
      control = _Control();
      states = StreamController<ControlState>();
      whenListen(control, states.stream, initialState: const ControlState());
    });

    // Never waited for: with no listener its close does not complete.
    tearDown(() => unawaited(states.close()));

    Future<void> pump(
      WidgetTester tester,
      String text, {
      ControlCubit? cubit,
    }) async {
      await tester.pumpApp(
        BlocProvider<ControlCubit>.value(
          value: cubit ?? control,
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 404,
                child: FootHoldCard(
                  button: PedalButton.undo,
                  text: text,
                  colour: const Color(0xFFA3E635),
                  size: FootHoldSize.row,
                ),
              ),
            ),
          ),
        ),
      );
    }

    Future<void> emit(WidgetTester tester, ControlState state) async {
      states.add(state);
      await tester.pump();
    }

    Finder text(String words) => find.text(words).first;

    double scale(WidgetTester tester) => tester
        .widget<Transform>(
          find
              .ancestor(
                of: find.byKey(const Key('foot_hold_undo')),
                matching: find.byType(Transform),
              )
              .first,
        )
        .transform
        .getMaxScaleOnAxis();

    testWidgets('a short action is centred in the whole card; the tag is '
        'pinned 10 from the left', (tester) async {
      await pump(tester, 'Redo');
      final card = tester.getRect(find.byKey(const Key('foot_hold_undo')));
      expect(card.height, 46);
      expect(tester.getCenter(text('Redo')).dx, closeTo(card.center.dx, 0.5));
      expect(
        tester.getTopLeft(text('HOLD')).dx - card.left,
        closeTo(10 + 6, 0.5),
      );
    });

    testWidgets('a long action moves right of the tag instead of meeting it', (
      tester,
    ) async {
      await pump(tester, 'Record performance and more words');
      final tag = tester.getRect(
        find.ancestor(of: text('HOLD'), matching: find.byType(Container)).first,
      );
      final words = tester.getRect(text('Record performance and more words'));
      expect(words.left, greaterThanOrEqualTo(tag.right + 12 - 0.5));
      expect(tester.takeException(), isNull);
    });

    testWidgets('held: the card fills and grows; fired: it pops, then the '
        'fill fades', (tester) async {
      await pump(tester, 'Redo');
      expect(find.byKey(const Key('foot_hold_fill')), findsNothing);
      await emit(tester, const ControlState(pendingHolds: {PedalButton.undo}));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const Key('foot_hold_fill')), findsOneWidget);
      expect(scale(tester), closeTo(1.015, 0.003));
      // The hold settles, then says it fired.
      states
        ..add(const ControlState())
        ..add(const ControlState(firedHold: PedalButton.undo, holdFirings: 1));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));
      expect(scale(tester), closeTo(1.08, 0.01));
      await tester.pump(const Duration(milliseconds: 230));
      expect(scale(tester), closeTo(1, 0.001));
      expect(find.byKey(const Key('foot_hold_fill')), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('foot_hold_fill')), findsNothing);
    });

    for (final lands in [true, false]) {
      testWidgets('a hold whose edit still runs stays full, then '
          '${lands ? 'pops when it lands' : 'drains when it is refused'}', (
        tester,
      ) async {
        double filled() => tester
            .widget<ClipRect>(
              find.descendant(
                of: find.byKey(const Key('foot_hold_fill')),
                matching: find.byType(ClipRect),
              ),
            )
            .clipper!
            .getClip(const Size(100, 10))
            .width;

        final live = _LiveControl();
        addTearDown(() => unawaited(live.close()));
        await pump(tester, 'Redo', cubit: live);
        live.emit(const ControlState(pendingHolds: {PedalButton.undo}));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 850));
        live
          ..emit(const ControlState())
          ..emit(const ControlState(runningHolds: {PedalButton.undo}));
        await tester.pump();
        for (var i = 0; i < 5; i++) {
          await tester.pump(const Duration(milliseconds: 60));
          expect(filled(), 100);
        }
        if (lands) {
          live.emit(
            const ControlState(
              runningHolds: {PedalButton.undo},
              firedHold: PedalButton.undo,
              holdFirings: 1,
            ),
          );
        }
        live.emit(
          ControlState(
            firedHold: lands ? PedalButton.undo : null,
            holdFirings: lands ? 1 : 0,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 70));
        if (lands) {
          expect(filled(), 100);
          expect(scale(tester), closeTo(1.08, 0.01));
        } else {
          expect(filled(), lessThan(100));
          await tester.pump(const Duration(milliseconds: 120));
          expect(find.byKey(const Key('foot_hold_fill')), findsNothing);
        }
      });
    }

    testWidgets('released early: the fill drains back over 150 ms', (
      tester,
    ) async {
      await pump(tester, 'Redo');
      await emit(tester, const ControlState(pendingHolds: {PedalButton.undo}));
      await tester.pump(const Duration(milliseconds: 300));
      await emit(tester, const ControlState());
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.byKey(const Key('foot_hold_fill')), findsOneWidget);
      expect(scale(tester), lessThan(1.011));
      await tester.pump(const Duration(milliseconds: 120));
      expect(find.byKey(const Key('foot_hold_fill')), findsNothing);
      expect(scale(tester), 1);
    });
  });
}
