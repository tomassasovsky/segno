import 'dart:async';
import 'dart:typed_data';

import 'package:bloc_test/bloc_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mocktail/mocktail.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/settings/touch_calibration/view/visible_area_step.dart';
import 'package:segno/theme/readout_palette.dart';
import 'package:segno/theme/system_palette.dart';
import 'package:segno/visualizer/cubit/readout_screen_cubit.dart';
import 'package:segno/visualizer/readout_screen.dart';
import 'package:segno/visualizer/waveform_window.dart';

class _MockCubit extends MockCubit<ReadoutScreenState>
    implements ReadoutScreenCubit;

void main() {
  group(ReadoutScreenView, () {
    late _MockCubit cubit;
    late StreamController<ReadoutScreenState> states;
    final blank = ReadoutScreenState(frame: emptyWaveformFrame);

    setUpAll(() => registerFallbackValue((x: 0.0, y: 0.0)));

    setUp(() {
      cubit = _MockCubit();
      states = StreamController<ReadoutScreenState>.broadcast(sync: true);
      whenListen(cubit, states.stream, initialState: blank);
    });
    tearDown(() => states.close());

    Widget view() => BlocProvider<ReadoutScreenCubit>.value(
      value: cubit,
      child: const ReadoutScreenView(),
    );

    testWidgets('is blank until the main screen shows it', (tester) async {
      await tester.pumpWidget(view());
      expect(find.byType(WaveformWindowApp), findsNothing);

      states.add(blank.copyWith(visible: true));
      await tester.pump();
      expect(find.byType(WaveformWindowApp), findsOneWidget);

      states.add(blank.copyWith(visible: false));
      await tester.pump();
      expect(find.byType(WaveformWindowApp), findsNothing);
      // Unmount before the harness checks timers: the chrome shell arms
      // cursor/chrome idle timers its dispose cancels.
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('hands each frame and readout to the readout it draws', (
      tester,
    ) async {
      final shown = blank.copyWith(visible: true);
      states.add(shown);
      await tester.pumpWidget(view());
      states.add(shown);
      await tester.pump();
      final frame = (
        samples: Float32List.fromList([0.5]),
        progress: 0.25,
        selectedTrack: 'Drums',
      );
      states.add(
        shown.copyWith(
          frame: frame,
          readout: const PerformanceReadout(tsNum: 7),
        ),
      );
      await tester.pump();
      final app = tester.widget<WaveformWindowApp>(
        find.byType(WaveformWindowApp),
      );
      expect(app.frame.value, frame);
      expect(app.readout.value.tsNum, 7);

      states.add(
        shown.copyWith(
          frame: frame,
          readout: const PerformanceReadout(tsNum: 7),
          view: ReadoutView.time,
        ),
      );
      await tester.pump();
      final turned = tester.widget<WaveformWindowApp>(
        find.byType(WaveformWindowApp),
      );
      expect(turned.view, ReadoutView.time);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('takes the high-contrast colours when the main screen has '
        'them, on the readout and on its calibration', (tester) async {
      ThemeData themeAt(Type face) =>
          Theme.of(tester.element(find.byType(face)));
      final high = blank.copyWith(visible: true, highContrast: true);
      await tester.pumpWidget(view());
      states.add(blank.copyWith(visible: true));
      await tester.pump();
      expect(
        themeAt(Scaffold).extension<ReadoutPalette>(),
        ReadoutPalette.standard,
      );

      states.add(high);
      await tester.pumpAndSettle();
      expect(
        themeAt(Scaffold).extension<ReadoutPalette>(),
        ReadoutPalette.highContrast,
      );

      // Calibration is drawn with the readout off too.
      states.add(
        high.copyWith(
          visible: false,
          calibrationArea: () => (left: 0, top: 0, right: 0, bottom: 0),
        ),
      );
      await tester.pump();
      expect(
        themeAt(VisibleAreaStep).extension<SystemPalette>(),
        SystemPalette.highContrast,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('shows a calibration target over the readout and reports '
        'taps normalized to the panel', (tester) async {
      tester.view
        ..physicalSize = const Size(1024, 600)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      when(() => cubit.calibrationTap(any())).thenReturn(null);
      final shown = blank.copyWith(visible: true);
      states.add(shown);
      await tester.pumpWidget(view());
      states.add(shown);
      await tester.pump();
      expect(find.byType(WaveformWindowApp), findsOneWidget);

      states.add(
        shown.copyWith(
          calibration: () => (target: (x: 0.25, y: 0.5), label: '2 of 5'),
        ),
      );
      await tester.pump();
      expect(find.byType(WaveformWindowApp), findsNothing);
      expect(find.text('2 of 5'), findsOneWidget);
      final target = find.byKey(const Key('touch_calibration_target'));
      expect(tester.getCenter(target), const Offset(256, 300));

      await tester.tapAt(const Offset(512, 150));
      verify(() => cubit.calibrationTap((x: 0.5, y: 0.25))).called(1);

      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
