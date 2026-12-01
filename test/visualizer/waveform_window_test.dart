import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/appliance/power_off/power_goodbye.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/visualizer/console_readout_view.dart';
import 'package:segno/visualizer/waveform_window.dart';

void main() {
  group('WaveformWindowApp', () {
    Future<void> pump(WidgetTester tester) async {
      final frame = ValueNotifier<WaveformFrame>((
        samples: Float32List(0),
        progress: 0,
        selectedTrack: '',
      ));
      final readout = ValueNotifier<PerformanceReadout>(
        const PerformanceReadout(tempoBpm: 120),
      );
      addTearDown(frame.dispose);
      addTearDown(readout.dispose);
      await tester.pumpWidget(
        WaveformWindowApp(frame: frame, readout: readout),
      );
    }

    testWidgets('fills the panel with the pen readout', (tester) async {
      await pump(tester);
      expect(find.byType(ConsoleReadoutView), findsOneWidget);
      // Full-bleed: the console view spans the panel, no windowed inset.
      final panel = tester.getSize(find.byType(Scaffold));
      final view = tester.getSize(find.byType(ConsoleReadoutView));
      expect(view.width, panel.width);
    });

    testWidgets('PerformanceReadout.goodbye covers the panel with its face', (
      tester,
    ) async {
      final frame = ValueNotifier<WaveformFrame>((
        samples: Float32List(0),
        progress: 0,
        selectedTrack: '',
      ));
      final readout = ValueNotifier<PerformanceReadout>(
        const PerformanceReadout(goodbye: ReadoutGoodbye.safeToSwitchOff),
      );
      addTearDown(frame.dispose);
      addTearDown(readout.dispose);
      await tester.pumpWidget(
        WaveformWindowApp(frame: frame, readout: readout),
      );
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));

      expect(
        find.byKey(const Key('readout_goodbye_safe_to_switch_off')),
        findsOneWidget,
      );
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('PerformanceReadout.brightness dims the panel in software', (
      tester,
    ) async {
      final frame = ValueNotifier<WaveformFrame>((
        samples: Float32List(0),
        progress: 0,
        selectedTrack: '',
      ));
      final readout = ValueNotifier<PerformanceReadout>(
        const PerformanceReadout(),
      );
      addTearDown(frame.dispose);
      addTearDown(readout.dispose);
      await tester.pumpWidget(
        WaveformWindowApp(frame: frame, readout: readout),
      );
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      expect(find.byType(ColorFiltered), findsNothing);

      readout.value = const PerformanceReadout(brightness: 0.3);
      await tester.pump();
      expect(
        find.ancestor(
          of: find.byType(ConsoleReadoutView),
          matching: find.byType(ColorFiltered),
        ),
        findsOneWidget,
      );
    });

    testWidgets('the power faces stay above the dim, and the readout is '
        'never remounted', (tester) async {
      final frame = ValueNotifier<WaveformFrame>((
        samples: Float32List(0),
        progress: 0,
        selectedTrack: '',
      ));
      final readout = ValueNotifier<PerformanceReadout>(
        const PerformanceReadout(brightness: 0.3),
      );
      addTearDown(frame.dispose);
      addTearDown(readout.dispose);
      await tester.pumpWidget(
        WaveformWindowApp(frame: frame, readout: readout),
      );
      addTearDown(() => tester.pumpWidget(const SizedBox.shrink()));
      final view = tester.element(find.byType(ConsoleReadoutView));

      Finder dimmed(Finder face) =>
          find.ancestor(of: face, matching: find.byType(ColorFiltered));

      readout.value = const PerformanceReadout(
        brightness: 0.3,
        goodbye: ReadoutGoodbye.safeToSwitchOff,
      );
      await tester.pump();
      expect(find.byType(ReadoutGoodbyeFace), findsOneWidget);
      expect(dimmed(find.byType(ReadoutGoodbyeFace)), findsNothing);

      readout.value = const PerformanceReadout(brightness: 0.3);
      await tester.pump();
      expect(tester.element(find.byType(ConsoleReadoutView)), same(view));
    });

    testWidgets('gives the readout a Material ancestor on both faces', (
      tester,
    ) async {
      // Without a Material ancestor the readout renders in the unthemed
      // fallback style (yellow double-underlined text), as once seen live on
      // the 7".
      await pump(tester);
      expect(
        find.ancestor(
          of: find.byType(ConsoleReadoutView),
          matching: find.byType(Material),
        ),
        findsWidgets,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('draws in the readout palette (#1674)', (tester) async {
      await pump(tester);
      final context = tester.element(find.byType(ConsoleReadoutView));
      expect(Theme.of(context).extension<SurfaceTheme>(), SurfaceTheme.readout);
      // Muted text and the footer's border take the lifted tiers.
      final noTrack = tester.widget<AppText>(
        find.byKey(const Key('console_readout_noTrack')),
      );
      expect(noTrack.style!.color, SurfaceTheme.dark.textTertiary);
      final strip = tester.widget<Material>(
        find.byKey(const Key('console_readout_strip')),
      );
      expect(
        (strip.shape! as RoundedRectangleBorder).side.color,
        SurfaceTheme.readout.borderSubtle,
      );
    });
  });
}
