import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/appliance/display_brightness_edit.dart';
import 'package:segno/console_leds/cubit/console_leds_cubit.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';

/// Setup > Displays > Console lights' light sensor (#1564): calibrating the
/// dark and bright room readings on the left, and on the right what the
/// sensor reads, the two calibration points and the brightness the lights
/// show now.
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
    body: const Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: _CalibrateBlock()),
        SizedBox(width: 12),
        Expanded(child: _SensorBlock()),
      ],
    ),
  );
}

/// Takes a calibration reading; a failed save says so in the top bar,
/// cleared by the next change that does save.
void _take(
  BuildContext context,
  Future<void> Function(ConsoleLedsCubit cubit) change,
) {
  final cubit = context.read<ConsoleLedsCubit>();
  final notices = context.read<NoticesCubit>();
  unawaited(() async {
    try {
      await change(cubit);
      notices.clear(AppNoticeId.consoleLedsSave);
    } on Object {
      notices.show(displaySaveFailedNotice(AppNoticeId.consoleLedsSave));
    }
  }());
}

/// How to calibrate, and the two buttons that take the reading.
class _CalibrateBlock extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<ConsoleLedsCubit>().state;
    return SetupBlock(
      title: l10n.consoleLedsCalibrate,
      help: l10n.consoleLedsCalibrateNote,
      children: [
        Row(
          children: [
            SetupButton(
              key: const Key('console_leds_set_dark'),
              label: l10n.consoleLedsDarkRow,
              onTap: state.canSetDark
                  ? () => _take(context, (cubit) => cubit.setDarkReading())
                  : null,
            ),
            const SizedBox(width: 14),
            SetupButton(
              key: const Key('console_leds_set_bright'),
              label: l10n.consoleLedsBrightRow,
              onTap: state.canSetBright
                  ? () => _take(context, (cubit) => cubit.setBrightReading())
                  : null,
            ),
          ],
        ),
      ],
    );
  }
}

/// What the sensor reads, where the calibration points are, and the
/// brightness the lights show.
class _SensorBlock extends StatelessWidget {
  const new();

  static int _countsOf(int level) =>
      PedalAmbientLight(sensor: PedalLightSensor.reading, level: level).counts;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<ConsoleLedsCubit>().state;
    final light = state.light;
    final settings = state.settings;
    String reading(int level) => l10n.consoleLedsReadingValue(_countsOf(level));
    return SetupBlock(
      key: const Key('console_leds_sensor'),
      title: l10n.consoleLedsSensorPanel,
      gap: 0,
      children: [
        _Fact(
          key: const Key('console_leds_sensor_state'),
          label: l10n.consoleLedsSensorRow,
          value: switch (light?.sensor) {
            null => l10n.aboutNotReported,
            PedalLightSensor.none => l10n.consoleLedsSensorNone,
            PedalLightSensor.reading => l10n.consoleLedsSensorFitted,
            PedalLightSensor.aboveRange => l10n.consoleLedsSensorAboveRange,
          },
        ),
        if (light != null && state.sensorFitted)
          _Fact(
            key: const Key('console_leds_reading'),
            label: l10n.consoleLedsReadingRow,
            value: l10n.consoleLedsReadingValue(light.counts),
          ),
        _Fact(
          key: const Key('console_leds_dark'),
          label: l10n.consoleLedsDarkRow,
          value: reading(settings.darkReading),
        ),
        _Fact(
          key: const Key('console_leds_bright'),
          label: l10n.consoleLedsBrightRow,
          value: reading(settings.brightReading),
        ),
        _Fact(
          key: const Key('console_leds_now'),
          label: l10n.consoleLedsNowRow,
          value: l10n.trayBrightnessPercent((state.brightness * 100).round()),
          last: true,
        ),
      ],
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
