import 'package:controller_repository/controller_repository.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/control/binding/control_value_target.dart';
import 'package:segno/control/view/control_value_readout.dart';
import 'package:segno/control/view/midi_controls/midi_destination.dart';
import 'package:segno/control/view/midi_controls/midi_destination_view.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/theme/theme.dart';

import '../helpers/standard_palettes.dart';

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
      expect(controlValueReadout(l10n, target, 0.5), '−27.0 dB');
      expect(controlValueReadout(l10n, target, 0), '−∞');
      expect(controlValueReadout(l10n, target, 1), '+6.0 dB');
    }
    for (final (position, label) in [
      (0.0, '0%'),
      (0.5, '50%'),
      (1.0, '100%'),
    ]) {
      expect(
        controlValueReadout(l10n, const MonitorVolumeTarget(0), position),
        label,
      );
    }
    for (final target in <MixValueTarget>[
      const TrackPanTarget(0),
      const InputPanTarget(0),
      const PairBalanceTarget(0),
      const OutputBalanceTarget(0),
    ]) {
      expect(controlValueReadout(l10n, target, 0), '100% left');
      expect(controlValueReadout(l10n, target, 0.5), 'Center');
      expect(controlValueReadout(l10n, target, 1), '100% right');
    }
    expect(controlValueReadout(l10n, const OutputLevelTarget(0), 0.75), '75%');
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
        controlValueReadout(l10n, const ClickVolumeTarget(), position),
        label,
      );
    }
  });

  test('Fade duration endpoints show seconds to one decimal', () async {
    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    for (final target in [
      const DefaultFadeTarget(),
      const TrackFadeTarget(3),
    ]) {
      for (final (position, label) in <(double, String)>[
        (0, '0.5 s'),
        (7 / 59, '4.0 s'),
        (0.4, '12.5 s'),
        (1, '30.0 s'),
      ]) {
        expect(controlValueReadout(l10n, target, position), label);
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
        controlValueReadout(l10n, const ClickModeValueTarget(), position),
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
        controlValueReadout(l10n, const CountInValueTarget(), position),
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
      MidiDestinationView(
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
    );

    expect(find.text('−27.0 dB'), findsOneWidget);
    expect(find.text('+6.0 dB'), findsOneWidget);
    expect(find.text('50%'), findsNothing);
  });
}
