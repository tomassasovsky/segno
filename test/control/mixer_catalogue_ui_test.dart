import 'package:controller_repository/controller_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/view/control_value_readout.dart';
import 'package:segno/control/view/midi_controls/midi_destination.dart';
import 'package:segno/control/view/midi_controls/midi_destination_view.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/looper/cubit/fade_durations_cubit.dart';
import 'package:segno/theme/theme.dart';
import 'package:settings_repository/settings_repository.dart';

import '../helpers/standard_palettes.dart';
import '../helpers/test_fade_settings.dart';

void main() {
  Future<void> pumpPanel(WidgetTester tester, Widget child) async {
    tester.view
      ..physicalSize = const Size(1800, 1200)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        theme: ThemeData(
          extensions: [
            ...standardPalettes,
            SurfaceTheme.dark,
            routingGraphThemeFromSurface(SurfaceTheme.dark),
            SpacingTheme.standard,
            NoticeTheme.standard,
          ],
        ),
        home: Scaffold(body: Center(child: child)),
      ),
    );
    await tester.pumpAndSettle();
  }

  test('all eight Mixer endpoints display the physical unit', () async {
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    const gains = <MixValueTarget>[
      TrackVolumeTarget(0),
      LaneVolumeTarget(0, 1),
    ];
    for (final target in gains) {
      expect(
        controlValueReadout(l10n, target, 0.5, fadeUnit: FadeUnit.loops),
        '−27.0 dB',
      );
      expect(
        controlValueReadout(l10n, target, 0, fadeUnit: FadeUnit.loops),
        '−∞',
      );
      expect(
        controlValueReadout(l10n, target, 1, fadeUnit: FadeUnit.loops),
        '+6.0 dB',
      );
    }
    for (final (position, label) in [
      (0.0, '0%'),
      (0.5, '50%'),
      (1.0, '100%'),
    ]) {
      expect(
        controlValueReadout(
          l10n,
          const MonitorVolumeTarget(0),
          position,
          fadeUnit: FadeUnit.loops,
        ),
        label,
      );
    }
    for (final target in <MixValueTarget>[
      const TrackPanTarget(0),
      const InputPanTarget(0),
      const PairBalanceTarget(0),
      const OutputBalanceTarget(0),
    ]) {
      expect(
        controlValueReadout(l10n, target, 0, fadeUnit: FadeUnit.loops),
        '100% left',
      );
      expect(
        controlValueReadout(l10n, target, 0.5, fadeUnit: FadeUnit.loops),
        'Center',
      );
      expect(
        controlValueReadout(l10n, target, 1, fadeUnit: FadeUnit.loops),
        '100% right',
      );
    }
    expect(
      controlValueReadout(
        l10n,
        const OutputLevelTarget(0),
        0.75,
        fadeUnit: FadeUnit.loops,
      ),
      '75%',
    );
  });

  test('Click endpoints show percent of physical unity', () async {
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    for (final (position, label) in <(double, String)>[
      (0, '0%'),
      (0.125, '25%'),
      (0.5, '100%'),
      (0.75, '150%'),
      (1, '200%'),
    ]) {
      expect(
        controlValueReadout(
          l10n,
          const ClickVolumeTarget(),
          position,
          fadeUnit: FadeUnit.loops,
        ),
        label,
      );
    }
  });

  test('Fade time endpoints show the unit in use', () async {
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    for (final target in [
      const DefaultFadeTarget(),
      const TrackFadeTarget(3),
    ]) {
      for (final (unit, position, label) in <(FadeUnit, double, String)>[
        (FadeUnit.seconds, 0, '0.5 s'),
        (FadeUnit.seconds, 7 / 59, '4.0 s'),
        (FadeUnit.seconds, 0.4, '12.5 s'),
        (FadeUnit.seconds, 1, '30.0 s'),
        (FadeUnit.loops, 0, '0.25×'),
        (FadeUnit.loops, 0.4, '1×'),
        (FadeUnit.loops, 1, '8×'),
      ]) {
        expect(
          controlValueReadout(l10n, target, position, fadeUnit: unit),
          label,
        );
      }
    }
  });

  test('Hear click endpoints show named modes, never a percent', () async {
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    for (final (position, label) in <(double, String)>[
      (0, l10n.loopClickOff),
      (1 / 3, l10n.loopClickFirst),
      (2 / 3, l10n.loopClickRecording),
      (1, l10n.loopClickAlways),
    ]) {
      expect(
        controlValueReadout(
          l10n,
          const ClickModeValueTarget(),
          position,
          fadeUnit: FadeUnit.loops,
        ),
        label,
      );
    }
  });

  test('Count-in endpoints name Off, 1, 2 and 4 bars', () async {
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    for (final (position, label) in <(double, String)>[
      (0, 'Off'),
      (1 / 3, '1 bar'),
      (2 / 3, '2 bars'),
      (1, '4 bars'),
    ]) {
      expect(
        controlValueReadout(
          l10n,
          const CountInValueTarget(),
          position,
          fadeUnit: FadeUnit.loops,
        ),
        label,
      );
    }
  });

  testWidgets('MIDI endpoints use the same gain law as the pedals', (
    tester,
  ) async {
    const target = LaneVolumeTarget(0, 1);
    await pumpPanel(
      tester,
      BlocProvider(
        create: (_) => FadeDurationsCubit(settings: testFadeSettings()),
        child: MidiDestinationView(
          destination: MidiDestination(
            control: MidiParameterControl(
              key: target.canonicalString(),
              low: 0.5,
              high: 1,
            ),
            label: 'Lane 2 volume',
            available: true,
          ),
          behavior: MidiBehavior.continuous,
          program: false,
          onChange: () {},
          onRemove: () {},
          onRange: ({low, high}) {},
          onTrigger: (_) {},
        ),
      ),
    );

    expect(find.text('−27.0 dB'), findsOneWidget);
    expect(find.text('+6.0 dB'), findsOneWidget);
    expect(find.text('50%'), findsNothing);
  });
}
