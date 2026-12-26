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
import 'package:segno/common/reorder_grip.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';
import 'package:segno/looper/cubit/stage_lock_cubit.dart';
import 'package:segno/looper/view/stage_backing_panel.dart';
import 'package:segno/looper/view/stage_band_status.dart';
import 'package:segno/looper/view/stage_panel.dart';
import 'package:segno/performance/performance.dart';
import 'package:segno/theme/theme.dart';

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
  late SavedNoticeHold hold;

  setUp(() {
    looper = _Looper();
    recorder = _Recorder();
    backing = _Backing();
    mix = _Mix();
    hold = SavedNoticeHold();
    recorderStates = StreamController<PerformanceRecorderState>.broadcast();
    addTearDown(recorderStates.close);
    when(() => looper.state).thenReturn(const LooperState());
    whenListen(
      recorder,
      recorderStates.stream,
      initialState: const PerformanceRecorderIdle(),
    );
    when(() => recorder.toggleArm())
        .thenAnswer((_) async => (accepted: true, announced: false));
    when(() => mix.state).thenReturn(
      const BackingMixState(
        mix: BackingMix(level: 1, end: BackingEnd.repeat),
        mixReady: true,
      ),
    );
  });

  setUpAll(() => registerFallbackValue(Duration.zero));

  void backingState(BackingState state) =>
      when(() => backing.state).thenReturn(BackingCubitState(backing: state));

  Future<void> pump(
    WidgetTester tester, {
    bool reduced = false,
    bool onScreen = true,
  }) async {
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
        child: RepositoryProvider.value(
          value: hold,
          child: Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
              child: TickerMode(
                enabled: onScreen,
                child: const Scaffold(
                  body: StageBackingPanelHost(
                    child: Align(
                      alignment: Alignment.topRight,
                      child: StageBandStatus(),
                    ),
                  ),
                ),
              ),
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

    testWidgets('the running take warns of low space and dropouts beside '
        'the timer, and the warnings go when it stops (SEG-145)', (
      tester,
    ) async {
      Future<void> armed({bool lowSpace = false, bool dropouts = false}) async {
        recorderStates.add(
          PerformanceRecorderArmed(
            elapsed: const Duration(seconds: 75),
            overrun: dropouts,
            lowDiskWarning: lowSpace,
          ),
        );
        await tester.pumpAndSettle();
      }

      await pump(tester);
      await armed();
      expect(find.byKey(const Key('stage_rec_low_space')), findsNothing);
      expect(find.byKey(const Key('stage_rec_dropouts')), findsNothing);

      await armed(lowSpace: true);
      expect(find.text('Low space'), findsOneWidget);
      expect(find.text('Dropouts'), findsNothing);

      await armed(lowSpace: true, dropouts: true);
      expect(find.text('Low space'), findsOneWidget);
      expect(find.text('Dropouts'), findsOneWidget);

      recorderStates.add(
        const PerformanceRecorderFinalizing(elapsed: Duration(seconds: 75)),
      );
      await tester.pumpAndSettle();
      expect(find.text('Low space'), findsNothing);
      expect(find.text('Dropouts'), findsNothing);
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
      await tester.pumpAndSettle();
      expect(find.text('SAVING'), findsOneWidget);
      expect(find.text('64%'), findsOneWidget);
      expect(find.text('01:15'), findsNothing);
      // Saving, a tap stops nothing.
      await tester.tap(find.byKey(const Key('stage_rec_timer')));
      verifyNever(() => recorder.toggleArm());

      recorderStates.add(
        const PerformanceRecorderCompleted(PerformanceRecordDone('/a')),
      );
      await tester.pumpAndSettle();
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

  group('saving is smooth however short the save (SEG-242)', () {
    setUp(() => backingState(const BackingState()));

    const frame = Duration(milliseconds: 16);
    const completed = PerformanceRecorderCompleted(PerformanceRecordDone('/a'));
    final timer = find.byKey(const Key('stage_rec_timer'));
    final percentText = find.byKey(const Key('stage_saving_percent'));

    int? percent(WidgetTester tester) {
      if (percentText.evaluate().isEmpty) return null;
      final text = tester.widget<AppText>(percentText.last).data!;
      return int.parse(text.replaceAll('%', ''));
    }

    double fill(WidgetTester tester) => tester
        .widget<FractionallySizedBox>(
          find.descendant(
            of: timer.last,
            matching: find.byType(FractionallySizedBox),
          ),
        )
        .widthFactor!;

    /// Steps frames until [done], and says how long that took.
    Future<Duration> until(
      WidgetTester tester,
      bool Function() done, {
      void Function()? each,
    }) async {
      var elapsed = Duration.zero;
      while (!done()) {
        await tester.pump(frame);
        elapsed += frame;
        each?.call();
        expect(elapsed, lessThan(const Duration(seconds: 5)));
      }
      return elapsed;
    }

    void saveAtOnce() => recorderStates
      ..add(const PerformanceRecorderFinalizing(elapsed: Duration(seconds: 5)))
      ..add(const PerformanceRecorderRendering(percent: 0))
      ..add(const PerformanceRecorderRendering(percent: 100))
      ..add(completed);

    testWidgets('an instant save still fills steadily, holds full, then '
        'fades and leaves nothing running', (tester) async {
      await pump(tester);
      saveAtOnce();
      await tester.pump();
      var last = 0.0;
      final filled = await until(
        tester,
        () => percent(tester) == 100 && fill(tester) == 1,
        each: () {
          final now = fill(tester);
          expect(now, greaterThanOrEqualTo(last));
          // A frame at the top speed is 1.9% of the pill.
          expect(now - last, lessThan(0.025));
          last = now;
        },
      );
      expect(filled, greaterThanOrEqualTo(StageRecTimer.leastSaving));
      expect(filled, lessThan(const Duration(seconds: 2)));

      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 100));
      expect(percent(tester), 100);
      await tester.pumpAndSettle();
      expect(timer, findsNothing);
      expect(tester.binding.transientCallbackCount, 0);
    });

    testWidgets('the pill keeps its size and the % its place from 3% to '
        '100%', (tester) async {
      when(() => recorder.state)
          .thenReturn(const PerformanceRecorderRendering(percent: 3));
      await pump(tester);
      final size = tester.getSize(timer);
      final right = tester.getTopRight(percentText).dx;
      recorderStates.add(completed);
      await tester.pump();
      await until(
        tester,
        () => percent(tester) == 100,
        each: () {
          // Laid out from fractional widths, so to a hundredth of a pixel.
          expect(tester.getSize(timer).width, closeTo(size.width, 0.01));
          expect(tester.getSize(timer).height, size.height);
          expect(tester.getTopRight(percentText).dx, closeTo(right, 0.01));
        },
      );
      await tester.pumpAndSettle();
    });

    testWidgets('never reads 100% before the take is saved, and rests '
        'there', (tester) async {
      await pump(tester);
      recorderStates.add(const PerformanceRecorderRendering(percent: 100));
      await tester.pumpAndSettle();
      expect(percent(tester), 99);
      expect(tester.binding.transientCallbackCount, 0);
      // A lower percent never takes it back.
      recorderStates.add(const PerformanceRecorderRendering(percent: 40));
      await tester.pumpAndSettle();
      expect(percent(tester), 99);

      recorderStates.add(completed);
      await tester.pump();
      await until(tester, () => percent(tester) == 100);
      await tester.pumpAndSettle();
      expect(timer, findsNothing);
    });

    testWidgets('built part way through a save, it goes on from there', (
      tester,
    ) async {
      when(() => recorder.state)
          .thenReturn(const PerformanceRecorderRendering(percent: 64));
      await pump(tester);
      expect(percent(tester), 64);
      expect(fill(tester), 0.64);
      expect(tester.binding.transientCallbackCount, 0);
      recorderStates.add(completed);
      await tester.pumpAndSettle();
      expect(timer, findsNothing);
    });

    testWidgets('a new take during the linger turns it to REC at once', (
      tester,
    ) async {
      await pump(tester);
      saveAtOnce();
      await tester.pump();
      await until(tester, () => percent(tester) == 100);
      recorderStates.add(
        const PerformanceRecorderArmed(elapsed: Duration.zero, overrun: false),
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('REC'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('REC'), findsOneWidget);
      expect(percentText, findsNothing);
      expect(tester.binding.transientCallbackCount, 0);
    });

    for (final (name, state) in const [
      (
        'a failure',
        PerformanceRecorderIdle(takeFailed: PerformanceTakeFailure.notFinished),
      ),
      (
        'a pulled drive',
        PerformanceRecorderIdle(takeFailed: PerformanceTakeFailure.driveLost),
      ),
      ('a discarded take', PerformanceRecorderCompleted.discardedShort()),
      (
        'a session change',
        PerformanceRecorderRendering(percent: 40, endedBySessionChange: true),
      ),
    ]) {
      testWidgets('$name ends it at once', (tester) async {
        await pump(tester);
        recorderStates.add(const PerformanceRecorderRendering(percent: 30));
        await tester.pump();
        await tester.pump(frame);
        recorderStates.add(state);
        await tester.pump();
        await tester.pump();
        await tester.pump(StageMorph.duration);
        await tester.pump();
        expect(timer, findsNothing);
        recorderStates.add(
          const PerformanceRecorderCompleted(
            PerformanceRecordDone('/a'),
            endedBySessionChange: true,
          ),
        );
        await tester.pumpAndSettle();
        expect(timer, findsNothing);
        expect(tester.binding.transientCallbackCount, 0);
      });
    }

    testWidgets('with reduced motion the polled values show as steps, for '
        'the same least time', (tester) async {
      await pump(tester, reduced: true);
      recorderStates.add(const PerformanceRecorderRendering(percent: 40));
      await tester.pump();
      await tester.pump();
      expect(percent(tester), 40);
      recorderStates.add(completed);
      await tester.pump();
      final seen = <int>{};
      final filled = await until(
        tester,
        () => percent(tester) == 100,
        each: () => seen.add(percent(tester)!),
      );
      expect(seen, {40, 100});
      expect(
        filled,
        greaterThanOrEqualTo(StageRecTimer.leastSaving - frame * 2),
      );
      await tester.pumpAndSettle();
      expect(timer, findsNothing);
    });

    testWidgets('the saved notice waits until the full pill has gone', (
      tester,
    ) async {
      var said = 0;
      await pump(tester);
      saveAtOnce();
      await tester.pump();
      hold.show(() => said++);
      await until(tester, () => percent(tester) == 100);
      expect(said, 0);
      await until(
        tester,
        () => timer.evaluate().isEmpty,
        each: () => expect(said, lessThanOrEqualTo(1)),
      );
      await tester.pump(frame);
      await tester.pump(frame);
      expect(said, 1);
      await tester.pumpAndSettle();
      expect(said, 1);
    });

    testWidgets('a new take, or the view going away, says the held notice '
        'at once', (tester) async {
      var said = 0;
      await pump(tester);
      saveAtOnce();
      await tester.pump();
      hold.show(() => said++);
      expect(said, 0);
      recorderStates.add(
        const PerformanceRecorderArmed(elapsed: Duration.zero, overrun: false),
      );
      await tester.pump();
      expect(said, 1);

      // Another screen over the stage.
      saveAtOnce();
      await tester.pump();
      hold.show(() => said++);
      expect(said, 1);
      await pump(tester, onScreen: false);
      expect(said, 2);
      await pump(tester);
      await tester.pumpAndSettle();
      expect(timer, findsNothing);

      saveAtOnce();
      await tester.pump();
      hold.show(() => said++);
      expect(said, 2);
      await tester.pumpWidget(const SizedBox());
      expect(said, 3);
    });

    test('with no pill a notice shows at once', () {
      var said = 0;
      hold.show(() => said++);
      expect(said, 1);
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

    group('the backing list, by touch (SEG-60)', () {
      const files = BackingState(
        prepared: [
          song,
          BackingItem(digest: 'b', name: 'Slow blues'),
          BackingItem(digest: 'c', name: 'Gone'),
        ],
        loaded: song,
        selected: 'a',
        missing: {'c'},
        player: BackingPlayerState(
          loaded: 'a',
          transport: BackingTransport.playing,
          position: 60 * 48000,
          frames: 200 * 48000,
          sampleRate: 48000,
        ),
      );
      // The same list once the backing has moved on to its second file.
      const next = BackingState(
        prepared: [
          song,
          BackingItem(digest: 'b', name: 'Slow blues'),
          BackingItem(digest: 'c', name: 'Gone'),
        ],
        loaded: BackingItem(digest: 'b', name: 'Slow blues'),
        selected: 'b',
        missing: {'c'},
        player: BackingPlayerState(
          loaded: 'b',
          transport: BackingTransport.playing,
          position: 48000,
          frames: 300 * 48000,
          sampleRate: 48000,
        ),
      );
      Finder key(String name) => find.byKey(Key(name));
      Finder positionText(String text) => find.descendant(
        of: key('stage_backing_position'),
        matching: find.text(text),
      );

      Future<void> open(
        WidgetTester tester, [
        BackingState? state,
        Stream<BackingCubitState>? then,
      ]) async {
        backingState(state ?? files);
        if (then != null) {
          whenListen(
            backing,
            then,
            initialState: BackingCubitState(backing: state ?? files),
          );
        }
        await pump(tester);
        StageBackingPanelHost.show();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
      }

      testWidgets('Clear asks first, then unloads', (tester) async {
        await open(tester);
        await tester.tap(key('stage_backing_clear'));
        await tester.pumpAndSettle();
        expect(find.text('Clear backing?'), findsOneWidget);
        await tester.tap(key('console_confirm_cancel'));
        await tester.pumpAndSettle();
        verifyNever(() => backing.clear());

        await tester.tap(key('stage_backing_clear'));
        await tester.pumpAndSettle();
        await tester.tap(key('console_confirm_confirm'));
        await tester.pumpAndSettle();
        verify(() => backing.clear()).called(1);
      });

      testWidgets('the remove button asks first, then takes the file off, a '
          'missing one too, and never plays it', (tester) async {
        await open(tester);
        await tester.tap(key('stage_backing_remove_1'));
        await tester.pumpAndSettle();
        expect(find.text('Remove Slow blues from the list?'), findsOneWidget);
        await tester.tap(key('console_confirm_cancel'));
        await tester.pumpAndSettle();
        verifyNever(() => backing.remove(any()));

        await tester.tap(key('stage_backing_remove_2'));
        await tester.pumpAndSettle();
        await tester.tap(key('console_confirm_confirm'));
        await tester.pumpAndSettle();
        verify(() => backing.remove('c')).called(1);
        verifyNever(() => backing.play());
      });

      testWidgets('a drag on a grip moves the file', (tester) async {
        await open(tester);
        final drag = await tester.startGesture(
          tester.getCenter(find.byType(ReorderGrip).first),
        );
        await tester.pump(const Duration(milliseconds: 50));
        for (var step = 0; step < 9; step++) {
          await drag.moveBy(const Offset(0, 10));
          await tester.pump(const Duration(milliseconds: 50));
        }
        await drag.up();
        await tester.pumpAndSettle();
        verify(() => backing.move('a', 1)).called(1);
        verifyNever(() => backing.play());
      });

      // The panel shrinks to fit a window this low.
      for (final height in [1080.0, 640.0]) {
        testWidgets('the row in hand follows the finger and lands under it in '
            'a window ${height.round()} high', (tester) async {
          backingState(files);
          await pump(tester);
          tester.view.physicalSize = Size(1920, height);
          await tester.pump();
          StageBackingPanelHost.show();
          await tester.pumpAndSettle();
          final grips = find.byType(ReorderGrip);
          final first = tester.getCenter(grips.at(0));
          final second = tester.getCenter(grips.at(1));
          final step = second.dy - first.dy;
          expect(step, height == 1080 ? greaterThan(68) : lessThan(50));

          final drag = await tester.startGesture(first);
          await tester.pump(const Duration(milliseconds: 50));
          // Off the start, then on in small steps to the last row.
          var at = first;
          for (var i = 0; i < 40; i++) {
            at += Offset(0, step * 2 / 40);
            await drag.moveTo(at);
            await tester.pump(const Duration(milliseconds: 50));
          }
          final held = find.descendant(
            of: find.byKey(const Key('stage_backing_panel')),
            matching: find.text('Groove in A'),
          );
          expect(held, findsOneWidget);
          expect(tester.getCenter(held).dy, closeTo(at.dy, 1.5));
          await drag.up();
          await tester.pumpAndSettle();
          verify(() => backing.move('a', 2)).called(1);
        });
      }

      testWidgets('the position keeps the focus when the backing moves to its '
          'next file', (tester) async {
        final states = StreamController<BackingCubitState>.broadcast();
        addTearDown(states.close);
        await open(tester, null, states.stream);
        FocusNode focus() => FocusManager.instance.primaryFocus!;
        final slider = find.descendant(
          of: key('stage_backing_position'),
          matching: find.byType(CustomPaint),
        );
        Focus.of(tester.element(slider.first)).requestFocus();
        await tester.pump();
        final node = focus();
        states.add(const BackingCubitState(backing: next));
        await tester.pump();
        await tester.pump();
        expect(positionText('0:01 / 5:00'), findsOneWidget);
        expect(focus(), same(node));
      });

      testWidgets('a drag on the position is dropped when the backing moves to '
          'its next file', (tester) async {
        final states = StreamController<BackingCubitState>.broadcast();
        addTearDown(states.close);
        await open(tester, null, states.stream);
        final slider = tester.getRect(key('stage_backing_position'));
        final drag = await tester.startGesture(
          Offset(slider.center.dx, slider.bottom - 6),
        );
        await drag.moveBy(const Offset(60, 0));
        await tester.pump();
        states.add(const BackingCubitState(backing: next));
        await tester.pump();
        await tester.pump();
        await drag.moveBy(const Offset(60, 0));
        await tester.pump();
        expect(positionText('0:01 / 5:00'), findsOneWidget);
        await drag.up();
        await tester.pump();
        verifyNever(() => backing.seek(any()));
      });

      testWidgets('the position follows the file again after it was off during '
          'a drag', (tester) async {
        final states = StreamController<BackingCubitState>.broadcast();
        addTearDown(states.close);
        await open(tester, null, states.stream);
        final slider = tester.getRect(key('stage_backing_position'));
        final drag = await tester.startGesture(
          Offset(slider.center.dx, slider.bottom - 6),
        );
        await drag.moveBy(const Offset(60, 0));
        await tester.pump();
        expect(positionText('1:00 / 3:20'), findsNothing);
        // The interface restarts: the file has no length until it is back.
        states.add(
          BackingCubitState(
            backing: files.copyWith(
              player: files.player.copyWith(position: 0, frames: 0),
            ),
          ),
        );
        await tester.pump();
        await tester.pump();
        await drag.up();
        states.add(const BackingCubitState(backing: files));
        await tester.pump();
        await tester.pump();
        expect(positionText('1:00 / 3:20'), findsOneWidget);
        verifyNever(() => backing.seek(any()));
      });

      testWidgets('a touch on the position plays from there', (tester) async {
        await open(tester);
        expect(
          find.descendant(
            of: key('stage_backing_position'),
            matching: find.text('1:00 / 3:20'),
          ),
          findsOneWidget,
        );
        final slider = tester.getRect(key('stage_backing_position'));
        await tester.tapAt(Offset(slider.center.dx, slider.bottom - 6));
        await tester.pump();
        final to = verify(() => backing.seek(captureAny())).captured.single;
        expect((to as Duration).inSeconds, closeTo(100, 1));
      });

      testWidgets('Restart plays the loaded file from its start', (
        tester,
      ) async {
        await open(tester);
        await tester.tap(key('stage_backing_restart'));
        verify(() => backing.restart()).called(1);
      });

      testWidgets('with nothing loaded, Clear and the position do nothing', (
        tester,
      ) async {
        await open(tester, const BackingState(prepared: [song]));
        expect(find.text('0:00 / 0:00'), findsOneWidget);
        await tester.tap(key('stage_backing_clear'));
        final slider = tester.getRect(key('stage_backing_position'));
        await tester.tapAt(Offset(slider.center.dx, slider.bottom - 6));
        await tester.pumpAndSettle();
        expect(find.text('Clear backing?'), findsNothing);
        verifyNever(() => backing.seek(any()));
      });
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
