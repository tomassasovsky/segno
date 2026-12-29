import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/console_leds/cubit/console_leds_cubit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// Setup > Displays > Console lights' light sensor (#1564): whether there is
/// one, the light it sees and the brightness the lights show now.
///
/// How bright the lights are, and whether they follow the room's light, are
/// set in the Console lights block on Displays. No board draws this page; it
/// is built from the Setup blocks and rows.
class ConsoleLedsPage extends StatelessWidget {
  /// Creates a [ConsoleLedsPage].
  const new({super.key});

  /// The page as a route.
  static Route<void> route() =>
      MaterialPageRoute<void>(builder: (_) => const ConsoleLedsPage());

  @override
  Widget build(BuildContext context) => SetupFrame(
    title: context.l10n.consoleLedsSensorPanel,
    body: const Align(alignment: Alignment.topCenter, child: _SensorFacts()),
  );
}

/// Whether there is a sensor, the light it sees and the brightness the lights
/// show.
class _SensorFacts extends StatelessWidget {
  const new();

  /// [lux] as it is shown: tenths under 10, whole from there.
  static double _shown(double lux) =>
      lux < 10 ? (lux * 10).round() / 10 : lux.roundToDouble();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<ConsoleLedsCubit>().state;
    final light = state.light;
    return SetupCard(
      focused: false,
      key: const Key('console_leds_sensor'),
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Fact(
            key: const Key('console_leds_sensor_state'),
            label: l10n.consoleLedsSensorRow,
            value: switch (light?.sensor) {
              null => l10n.aboutNotReported,
              PedalLightSensor.none => l10n.consoleLedsSensorNone,
              PedalLightSensor.reading => l10n.consoleLedsSensorFitted,
            },
          ),
          if (light != null && state.sensorFitted)
            _Fact(
              key: const Key('console_leds_reading'),
              label: l10n.consoleLedsReadingRow,
              value: l10n.consoleLedsReadingValue(_shown(light.lux)),
            ),
          _Fact(
            key: const Key('console_leds_now'),
            label: l10n.consoleLedsNowRow,
            value: l10n.trayBrightnessPercent((state.brightness * 100).round()),
            last: true,
          ),
        ],
      ),
    );
  }
}

/// One fact: its name, and its value in grey at the far end, 78 high with a
/// rule under it unless it is [last].
class _Fact extends StatelessWidget {
  const new({
    required this.label,
    required this.value,
    this.last = false,
    super.key,
  });

  final String label;
  final String value;
  final bool last;

  @override
  Widget build(BuildContext context) => Semantics(
    label: '$label, $value',
    container: true,
    excludeSemantics: true,
    child: Container(
      constraints: const BoxConstraints(minHeight: 78),
      decoration: last
          ? null
          : BoxDecoration(
              border: Border(
                bottom: BorderSide(color: context.setupPalette.rule, width: 2),
              ),
            ),
      child: Row(
        children: [
          Text(label, style: SetupText.rowLabel(context)),
          const SizedBox(width: 18),
          Expanded(
            child: Text(
              value,
              key: const Key('setup_fact_value'),
              textAlign: TextAlign.end,
              style: SetupText.rowValue(context),
            ),
          ),
        ],
      ),
    ),
  );
}
