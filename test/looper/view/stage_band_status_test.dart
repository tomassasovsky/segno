import 'dart:async';

import 'package:backing_repository/backing_repository.dart';
import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:looper_repository/looper_repository.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:segno/backing/cubit/backing_cubit.dart';
import 'package:segno/backing/cubit/backing_mix_cubit.dart';
import 'package:segno/backing/model/backing_mix.dart';
import 'package:segno/backing/model/backing_state.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/stage_lock_cubit.dart';
import 'package:segno/looper/view/stage_backing_panel.dart';
import 'package:segno/looper/view/stage_band_status.dart';
import 'package:segno/looper/view/stage_panel.dart';
import 'package:segno/performance/performance.dart';

import '../../helpers/helpers.dart';

class _Looper extends MockBloc<LooperEvent, LooperState> implements LooperBloc;

class _Recorder extends MockCubit<PerformanceRecorderState>
    implements PerformanceRecorderCubit;

class _Backing extends MockCubit<BackingCubitState> implements BackingCubit;

class _Mix extends MockCubit<BackingMixState> implements BackingMixCubit;

void main() {
  late _Looper looper;
  late _Recorder recorder;
  late _Backing backing;
  late _Mix mix;
  late StreamController<PerformanceRecorderState> recorderStates;

  setUp(() {
    looper = _Looper();
    recorder = _Recorder();
    backing = _Backing();
    mix = _Mix();
    recorderStates = StreamController<PerformanceRecorderState>.broadcast();
    addTearDown(recorderStates.close);
    when(() => looper.state).thenReturn(const LooperState());
    whenListen(
      recorder,
      recorderStates.stream,
      initialState: const PerformanceRecorderIdle(),
    );
    when(() => recorder.toggleArm()).thenAnswer((_) async {});
    when(() => mix.state).thenReturn(
      const BackingMixState(
        mix: BackingMix(level: 1, end: BackingEnd.repeat),
        mixReady: true,
      ),
    );
  });

  void backingState(BackingState state) =>
      when(() => backing.state).thenReturn(BackingCubitState(backing: state));

  Future<void> pump(WidgetTester tester) async {
    tester.view
      ..physicalSize = const Size(1920, 1080)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpApp(
      MultiBlocProvider(
        providers: [
          BlocProvider<LooperBloc>.value(value: looper),
          BlocProvider<PerformanceRecorderCubit>.value(value: recorder),
          BlocProvider<BackingCubit>.value(value: backing),
          BlocProvider<BackingMixCubit>.value(value: mix),
          BlocProvider<StageLockCubit>(create: (_) => StageLockCubit()),
        ],
        child: const Scaffold(
          body: StageBackingPanelHost(
            child: Align(
              alignment: Alignment.topRight,
              child: StageBandStatus(),
            ),
          ),
        ),
      ),
    );
  }

  group('the REC timer (SEG-232)', () {
    setUp(() => backingState(const BackingState()));

    testWidgets('is absent with no take, reads REC and the time while one '
        'records, and a tap stops it', (tester) async {
      await pump(tester);
      expect(find.byKey(const Key('stage_rec_timer')), findsNothing);

      recorderStates.add(
        const PerformanceRecorderArmed(
          elapsed: Duration(minutes: 3, seconds: 42),
          overrun: false,
        ),
      );
      await tester.pump();
      await tester.pump(StageMorph.duration);
      expect(find.text('REC'), findsOneWidget);
      expect(find.text('03:42'), findsOneWidget);

      await tester.tap(find.byKey(const Key('stage_rec_timer')));
      verify(() => recorder.toggleArm()).called(1);
    });

    testWidgets('reads SAVING with the time while the take stops, then '
        'fills with the percent as it is written', (tester) async {
      await pump(tester);
      recorderStates.add(
        const PerformanceRecorderArmed(
          elapsed: Duration(seconds: 75),
          overrun: false,
        ),
      );
      await tester.pump();
      recorderStates.add(
        const PerformanceRecorderFinalizing(elapsed: Duration(seconds: 75)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('SAVING'), findsOneWidget);
      expect(find.text('01:15'), findsOneWidget);

      recorderStates.add(const PerformanceRecorderRendering(percent: 64));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('SAVING'), findsOneWidget);
      expect(find.text('64%'), findsOneWidget);
      expect(find.text('01:15'), findsNothing);
      // Saving, a tap stops nothing.
      await tester.tap(find.byKey(const Key('stage_rec_timer')));
      verifyNever(() => recorder.toggleArm());

      recorderStates.add(
        const PerformanceRecorderCompleted(PerformanceRecordDone('/a')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.byKey(const Key('stage_rec_timer')), findsNothing);
    });

    testWidgets('built while the take stops, SAVING still shows the time '
        'the take ran, never 00:00 (SEG-232)', (tester) async {
      await pump(tester);
      recorderStates.add(
        const PerformanceRecorderFinalizing(
          elapsed: Duration(minutes: 3, seconds: 42),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('SAVING'), findsOneWidget);
      expect(find.text('03:42'), findsOneWidget);
      expect(find.text('00:00'), findsNothing);
    });

    testWidgets('a take an Open or New session ended shows nothing while it '
        'stops or is written (SEG-232)', (tester) async {
      await pump(tester);
      recorderStates.add(
        const PerformanceRecorderArmed(
          elapsed: Duration(seconds: 5),
          overrun: false,
        ),
      );
      await tester.pump();
      await tester.pump(StageMorph.duration);
      recorderStates.add(
        const PerformanceRecorderFinalizing(
          elapsed: Duration(seconds: 5),
          endedBySessionChange: true,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.text('SAVING'), findsNothing);
      expect(find.byKey(const Key('stage_rec_timer')), findsNothing);
    });

    testWidgets('one control: while REC turns to SAVING the old label is '
        'gone before the new one shows', (tester) async {
      await pump(tester);
      recorderStates.add(
        const PerformanceRecorderArmed(
          elapsed: Duration(seconds: 5),
          overrun: false,
        ),
      );
      await tester.pump();
      await tester.pump(StageMorph.duration);
      recorderStates.add(
        const PerformanceRecorderFinalizing(elapsed: Duration(seconds: 5)),
      );
      await tester.pump();

      double opacityOf(String text) {
        final fades = tester.widgetList<FadeTransition>(
          find.ancestor(
            of: find.text(text),
            matching: find.byType(FadeTransition),
          ),
        );
        return fades.fold(1, (value, fade) => value * fade.opacity.value);
      }

      for (var frame = 0; frame < 10; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        final rec = find.text('REC').evaluate().isEmpty
            ? 0.0
            : opacityOf('REC');
        final saving = find.text('SAVING').evaluate().isEmpty
            ? 0.0
            : opacityOf('SAVING');
        expect(rec == 0 || saving == 0, isTrue, reason: 'frame $frame');
      }
      expect(find.byKey(const Key('stage_rec_timer')), findsOneWidget);
    });
  });

  group('a pill going away (SEG-232)', () {
    setUp(() => backingState(const BackingState()));

    testWidgets('fades out at its own height, not at once', (tester) async {
      await pump(tester);
      recorderStates.add(
        const PerformanceRecorderArmed(
          elapsed: Duration(seconds: 5),
          overrun: false,
        ),
      );
      await tester.pump();
      await tester.pump(StageMorph.duration);
      final height = tester.getSize(find.byKey(const Key('stage_rec_timer')));
      expect(height.height, greaterThan(40));

      recorderStates.add(const PerformanceRecorderIdle());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      final timer = find.byKey(const Key('stage_rec_timer'));
      expect(timer, findsOneWidget, reason: 'still fading');
      expect(tester.getSize(timer), height);
      final opacity = tester
          .widgetList<FadeTransition>(
            find.ancestor(of: timer, matching: find.byType(FadeTransition)),
          )
          .fold<double>(1, (value, fade) => value * fade.opacity.value);
      expect(opacity, inExclusiveRange(0, 1));

      await tester.pump(const Duration(milliseconds: 200));
      expect(timer, findsNothing);
    });
  });

  group('the backing pill (SEG-232)', () {
    const song = BackingItem(digest: 'a', name: 'Groove in A');

    testWidgets('is absent with no file loaded', (tester) async {
      backingState(const BackingState(prepared: [song]));
      await pump(tester);
      expect(find.byKey(const Key('stage_backing_pill')), findsNothing);
    });

    testWidgets('shows the loaded file, how far it has played, and opens '
        'the backing panel', (tester) async {
      backingState(
        const BackingState(
          prepared: [
            song,
            BackingItem(digest: 'b', name: 'Slow blues'),
            BackingItem(digest: 'c', name: 'Gone'),
          ],
          loaded: song,
          selected: 'b',
          missing: {'c'},
          lengths: {'b': Duration(minutes: 4, seconds: 5)},
          player: BackingPlayerState(
            transport: BackingTransport.playing,
            position: 72 * 48000,
            frames: 220 * 48000,
            sampleRate: 48000,
          ),
        ),
      );
      await pump(tester);
      expect(find.text('Groove in A'), findsOneWidget);
      expect(find.text('1:12 / 3:40'), findsOneWidget);

      await tester.tap(find.byKey(const Key('stage_backing_pill')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.byKey(const Key('stage_backing_panel')), findsOneWidget);
      expect(find.text('Backing'), findsOneWidget);
      expect(find.text('3:40'), findsOneWidget);
      expect(find.text('4:05'), findsOneWidget);
      expect(find.text('MISSING'), findsOneWidget);
      expect(find.text('0 dB'), findsOneWidget);
      expect(find.text('Centre'), findsOneWidget);
      expect(
        tester
            .widget<StagePanelTap>(
              find.byKey(const Key('stage_backing_end_repeat')),
            )
            .selected,
        isTrue,
      );

      await tester.tap(find.byKey(const Key('stage_backing_end_next')));
      verify(() => mix.setEnd(BackingEnd.next)).called(1);

      await tester.tap(find.byKey(const Key('stage_backing_stop')));
      verify(() => backing.stop()).called(1);

      await tester.tap(find.byKey(const Key('stage_backing_row_1')));
      verify(() => backing.select('b')).called(1);
      verify(() => backing.play()).called(1);

      // A missing file plays nothing.
      await tester.tap(find.byKey(const Key('stage_backing_row_2')));
      verifyNever(() => backing.select('c'));

      await tester.tap(find.byKey(const Key('stage_backing_done')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.byKey(const Key('stage_backing_panel')), findsNothing);
    });

    testWidgets('the panel keeps one size whatever the list holds', (
      tester,
    ) async {
      Future<Size> panelWith(List<BackingItem> prepared) async {
        backingState(BackingState(prepared: prepared, loaded: song));
        await pump(tester);
        await tester.tap(find.byKey(const Key('stage_backing_pill')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        final size = tester.getSize(
          find.byKey(const Key('stage_backing_panel')),
        );
        await tester.tap(find.byKey(const Key('stage_backing_done')));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 150));
        return size;
      }

      final one = await panelWith(const [song]);
      final many = await panelWith([
        song,
        for (var i = 0; i < 9; i++) BackingItem(digest: '$i', name: 'Song $i'),
      ]);
      expect(many, one);
    });
  });
}
