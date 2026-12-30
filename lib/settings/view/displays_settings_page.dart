import 'dart:async';

import 'package:brightness_repository/brightness_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/app/app_notices.dart';
import 'package:segno/appliance/appliance_host.dart';
import 'package:segno/appliance/cubit/display_brightness_cubit.dart';
import 'package:segno/appliance/cubit/display_presence_cubit.dart';
import 'package:segno/appliance/cubit/idle_dim_cubit.dart';
import 'package:segno/appliance/display_brightness_edit.dart';
import 'package:segno/appliance/display_brightness_levels.dart';
import 'package:segno/console_leds/ambient_brightness.dart';
import 'package:segno/console_leds/cubit/console_leds_cubit.dart';
import 'package:segno/console_leds/view/console_leds_page.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/logging/app_log.dart';
import 'package:segno/looper/cubit/refresh_rate_cubit.dart';
import 'package:segno/looper/view/shortcuts_help_sheet.dart';
import 'package:segno/notices/notices.dart';
import 'package:segno/settings/touch_calibration/cubit/touch_calibration_support_cubit.dart';
import 'package:segno/settings/touch_calibration/view/touch_calibration_page.dart';
import 'package:segno/settings/view/readout_views_page.dart';
import 'package:segno/settings/view/setup_kit.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/visualizer/cubit/readout_views_cubit.dart';
import 'package:segno/visualizer/cubit/waveform_window_cubit.dart';
import 'package:settings_repository/settings_repository.dart';
import 'package:touch_calibration_repository/touch_calibration_repository.dart';

/// Setup > Displays, the SetupDisplays board: the Readout (7-inch) and the
/// Stage (15.6-inch) side by side, each with a picture of what it shows and
/// its brightness; under them Dim when idle, Console lights and Touch.
///
/// The settings the board does not draw keep their function in the board's
/// style: the readout window's switch in the Readout block's head, the UI
/// refresh rate and Keyboard shortcuts as rows in the Stage block (contrast
/// is in Appearance), the light sensor's page from the Console lights head,
/// and one Calibrate row per screen in Touch. The console has no keyboard,
/// so it does not list the shortcuts; `?` on one plugged into it still
/// opens them.
///
/// Presence is read while the page is open, so a screen unplugged in front
/// of the player says so in its block's head.
class DisplaysSettingsPage extends StatelessWidget {
  /// Creates a [DisplaysSettingsPage].
  const new({super.key});

  @override
  Widget build(BuildContext context) => MultiBlocProvider(
    providers: [
      BlocProvider(
        create: (context) => DisplayPresenceCubit(
          outputs: context.read<DisplayOutputsRepository>(),
        )..watch(),
      ),
      BlocProvider(
        create: (context) => TouchCalibrationSupportCubit(
          log: AppLog.sink,
          calibration: context.read<TouchCalibrationRepository>(),
        )..load(),
      ),
    ],
    child: SetupFrame(
      title: context.l10n.settingsDisplaysTitle,
      // On the console the grid fills the body and scrolls only when longer
      // words make the blocks taller. A window narrower than the console's
      // draws the console's grid scaled down.
      body: LayoutBuilder(
        builder: (context, constraints) =>
            constraints.maxWidth >= DisplaysSettingsPage._bodyWidth
            ? SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: constraints.maxHeight),
                  child: const IntrinsicHeight(child: _Body()),
                ),
              )
            : FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.topCenter,
                child: SizedBox(
                  width: DisplaysSettingsPage._bodyWidth,
                  child: IntrinsicHeight(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(
                        minHeight: DisplaysSettingsPage._bodyHeight,
                      ),
                      child: const _Body(),
                    ),
                  ),
                ),
              ),
      ),
    ),
  );

  /// The body's size on the console: 1920 by 1080 less the band and the
  /// inset.
  static const double _bodyWidth = 1920 - 2 * 24;
  static const double _bodyHeight = 1080 - 112 - 14 - 18;
}

/// The board's grid.
class _Body extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      // The board's `1fr 1.4fr` columns and `1fr auto` rows.
      const Expanded(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(flex: 5, child: _ReadoutBlock()),
            SizedBox(width: 12),
            Expanded(flex: 7, child: _StageBlock()),
          ],
        ),
      ),
      const SizedBox(height: 12),
      // `1.2fr 1.2fr 0.8fr`.
      // A table lays each block out at its width: Console lights sets the
      // row's height and the other two fill it.
      Table(
        columnWidths: const {
          0: FlexColumnWidth(3),
          1: FixedColumnWidth(12),
          2: FlexColumnWidth(3),
          3: FixedColumnWidth(12),
          4: FlexColumnWidth(2),
        },
        children: const [
          TableRow(
            children: [
              TableCell(
                verticalAlignment: TableCellVerticalAlignment.fill,
                child: _DimBlock(),
              ),
              SizedBox.shrink(),
              _LightsBlock(),
              SizedBox.shrink(),
              TableCell(
                verticalAlignment: TableCellVerticalAlignment.fill,
                child: _TouchBlock(),
              ),
            ],
          ),
        ],
      ),
    ],
  );
}

/// The 7-inch screen: its window's switch, its picture and its brightness.
/// A window that did not open says so in red under the title, with Try
/// again beside the switch.
class _ReadoutBlock extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final waveform = context.watch<WaveformWindowCubit>().state;
    final unplugged = context.select<DisplayPresenceCubit, bool>(
      (cubit) => cubit.state.contains(DisplayRole.track),
    );
    final views = context.watch<ReadoutViewsCubit>().state.shown;
    return SetupBlock(
      key: const Key('displays_block_track'),
      title: l10n.setupDisplaysReadout,
      help: waveform.openFailed
          ? l10n.waveformWindowFailedBanner
          : l10n.setupDisplaysReadoutHelp,
      helpColor: waveform.openFailed
          ? context.setupPalette.red
          : context.setupPalette.muted,
      headRight: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (unplugged) ...[
            SetupStatus(
              key: const Key('displays_status_track'),
              label: l10n.displaysNotConnected,
              ok: false,
            ),
            const SizedBox(width: 18),
          ],
          if (waveform.openFailed) ...[
            SetupButton(
              key: const Key('displays_waveform_retry'),
              label: l10n.consoleTryAgain,
              onTap: context.read<WaveformWindowCubit>().retryOpen,
            ),
            const SizedBox(width: 18),
          ],
          SetupSwitch(
            key: const Key('displays_waveform_switch'),
            on: waveform.enabled,
            semanticLabel: l10n.displaysTrackWindow,
            onChanged: (on) => unawaited(
              context.read<WaveformWindowCubit>().setEnabled(value: on),
            ),
          ),
        ],
      ),
      children: [
        // The block adds no gap before an Expanded; the board has one.
        const SizedBox.shrink(),
        Expanded(
          child: _Picture(
            dimmed: unplugged,
            child: _ReadoutPicture(track: l10n.setupDisplaysReadoutArtTrack),
          ),
        ),
        const DisplayBrightnessSlider(role: DisplayRole.track),
        SetupLinkRow(
          key: const Key('displays_readout_views'),
          label: l10n.readoutViewsTitle,
          value: views
              .map((view) => readoutViewWords(l10n, view).name)
              .join(', '),
          last: true,
          onTap: () => Navigator.push(context, ReadoutViewsPage.route()),
        ),
      ],
    );
  }
}

/// The 15.6-inch screen: its picture, the stage's own settings, and its
/// brightness.
class _StageBlock extends StatelessWidget {
  const new();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final refreshHz = context.watch<RefreshRateCubit>().state;
    final shortcuts = !context.read<ApplianceHost>().isConsole;
    final unplugged = context.select<DisplayPresenceCubit, bool>(
      (cubit) => cubit.state.contains(DisplayRole.main),
    );
    return SetupBlock(
      key: const Key('displays_block_main'),
      title: l10n.setupDisplaysStage,
      help: l10n.setupDisplaysStageHelp,
      headRight: unplugged
          ? SetupStatus(
              key: const Key('displays_status_main'),
              label: l10n.displaysNotConnected,
              ok: false,
            )
          : null,
      children: [
        // The block adds no gap before an Expanded; the board has one.
        const SizedBox.shrink(),
        Expanded(
          child: _Picture(dimmed: unplugged, child: const _StagePicture()),
        ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _SettingRow(
              label: l10n.systemRefreshRateTitle,
              last: !shortcuts,
              trailing: SizedBox(
                width: 480,
                child: SetupChoice<int>(
                  key: const Key('displays_refresh_rate'),
                  values: RefreshRateCubit.options,
                  selected: refreshHz,
                  label: l10n.refreshRateHz,
                  keyOf: (hz) => Key('displays_refresh_rate_$hz'),
                  onChanged: (hz) =>
                      unawaited(context.read<RefreshRateCubit>().setHz(hz)),
                ),
              ),
            ),
            if (shortcuts)
              SetupLinkRow(
                key: const Key('displays_shortcuts'),
                label: l10n.a11yShortcutsHelp,
                last: true,
                onTap: () => unawaited(showShortcutsHelp(context)),
              ),
          ],
        ),
        const DisplayBrightnessSlider(role: DisplayRole.main),
      ],
    );
  }
}

/// A screen's picture, centred in the room the block leaves it and scaled
/// down when the room is shorter than the picture. Faded while the screen
/// is unplugged.
class _Picture extends StatelessWidget {
  const new({required this.dimmed, required this.child});

  final bool dimmed;
  final Widget child;

  /// The least room the picture asks for when the page measures itself; it
  /// takes whatever room is left.
  static const double _least = 120;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox(
      height: _least,
      child: Opacity(
        opacity: dimmed ? 0.4 : 1,
        child: Center(
          child: FittedBox(fit: BoxFit.scaleDown, child: child),
        ),
      ),
    ),
  );
}

/// A screen drawn small: radius 12, the 4 px grey bezel, inset 8.
class _ScreenFrame extends StatelessWidget {
  const new({required this.width, required this.height, required this.child});

  final double width;
  final double height;
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    width: width,
    height: height,
    padding: const EdgeInsets.all(8),
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: context.setupPalette.ground,
      borderRadius: BorderRadius.circular(12),
      border: Border.all(color: context.setupPalette.knobOff, width: 4),
    ),
    child: child,
  );
}

/// The board's `readout_mini`: a track's name over its wave and the
/// playhead.
class _ReadoutPicture extends StatelessWidget {
  const new({required this.track});

  final String track;

  @override
  Widget build(BuildContext context) => _ScreenFrame(
    width: 260,
    height: 152,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
          child: Text(
            track,
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w700,
              color: context.setupPalette.ink,
              height: 1.2,
            ),
          ),
        ),
        const SizedBox(height: 6),
        Expanded(
          child: CustomPaint(
            painter: _WavePainter(setupPalette: context.setupPalette),
          ),
        ),
      ],
    ),
  );
}

/// The readout picture's 38 green bars, 60 high, centred in the room, and
/// the white playhead at 40 %.
class _WavePainter extends CustomPainter {
  const new({required this.setupPalette});

  final SetupPalette setupPalette;

  /// Each bar's half height, in the board's 228 by 60 box.
  static const List<double> _bars = [
    6, 12, 20, 9, 24, 15, 7, 18, 26, 11, 5, 14, 22, 10, 17, 8, 21, 13, 6, //
    16, 25, 12, 9, 19, 7, 14, 23, 10, 6, 18, 12, 20, 8, 15, 11, 24, 9, 13,
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final sx = size.width / 228;
    final top = (size.height - 60) / 2;
    final bar = Paint()..color = setupPalette.green;
    for (final (i, half) in _bars.indexed) {
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(i * 6 * sx, top + 30 - half, 4 * sx, 2 * half),
          const Radius.circular(1),
        ),
        bar,
      );
    }
    canvas.drawRect(
      Rect.fromLTWH(size.width * 0.4, 0, 3, size.height),
      Paint()..color = setupPalette.ink,
    );
  }

  @override
  bool shouldRepaint(_WavePainter oldDelegate) =>
      oldDelegate.setupPalette != setupPalette;
}

/// The board's `stage_mini`: the tempo over four track columns with their
/// meters.
class _StagePicture extends StatelessWidget {
  const new();

  /// Each column's colour and its two meters' heights.
  static List<(Color, double, double)> _columns(BuildContext context) => [
    (context.setupPalette.green, 0.6, 0.9),
    (context.setupPalette.amber, 0.9, 0.6),
    (context.setupPalette.green, 0.6, 0.9),
    (context.setupPalette.trackFill, 0.9, 0.6),
  ];

  @override
  Widget build(BuildContext context) => _ScreenFrame(
    width: 400,
    height: 225,
    child: LayoutBuilder(
      builder: (context, constraints) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: constraints.maxHeight * 0.16,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '84',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: context.setupPalette.ink,
                    height: 1.2,
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, (colour, first, second)) in _columns(
                  context,
                ).indexed) ...[
                  if (i > 0) const SizedBox(width: 6),
                  Expanded(
                    child: _StageColumn(
                      colour: colour,
                      first: first,
                      second: second,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

/// One column of the stage picture: two meters, 22 % wide, 4 apart.
class _StageColumn extends StatelessWidget {
  const new({required this.colour, required this.first, required this.second});

  final Color colour;
  final double first;
  final double second;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(6),
    decoration: BoxDecoration(
      color: context.setupPalette.option,
      borderRadius: BorderRadius.circular(6),
    ),
    child: LayoutBuilder(
      builder: (context, constraints) => Row(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (final (i, height) in [first, second].indexed) ...[
            if (i > 0) const SizedBox(width: 4),
            Container(
              width: constraints.maxWidth * 0.22,
              height: constraints.maxHeight * height,
              decoration: BoxDecoration(
                color: colour,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ],
        ],
      ),
    ),
  );
}

/// A setting the board does not draw, as a row in its block: the name, and
/// the control at the far end, at least 76 high with a rule under it unless
/// it is the [last].
class _SettingRow extends StatelessWidget {
  const new({required this.label, required this.trailing, required this.last});

  final String label;
  final Widget trailing;
  final bool last;

  @override
  Widget build(BuildContext context) => Container(
    constraints: BoxConstraints(minHeight: 76 + (last ? 0 : 2)),
    decoration: last
        ? null
        : BoxDecoration(
            border: Border(
              bottom: BorderSide(color: context.setupPalette.rule, width: 2),
            ),
          ),
    child: Row(
      children: [
        Expanded(child: Text(label, style: SetupText.rowLabel(context))),
        const SizedBox(width: 14),
        trailing,
      ],
    ),
  );
}

/// One screen's brightness: the board's Brightness over its slider.
///
/// The whole travel covers the range a screen can be set to,
/// [kMinDisplayBrightness] to full, and each encoder step is 5 points of
/// brightness. A double tap returns to [kDefaultDisplayBrightness].
class DisplayBrightnessSlider extends StatelessWidget {
  /// Creates a [DisplayBrightnessSlider] for [role]'s screen.
  const new({required this.role, super.key});

  /// The screen.
  final DisplayRole role;

  static const double _range = 1 - kMinDisplayBrightness;

  /// One encoder step or arrow press: 5 points of brightness.
  static const double step = 0.05 / _range;

  /// The slider position for [brightness].
  static double travelOf(double brightness) =>
      ((brightness - kMinDisplayBrightness) / _range).clamp(0.0, 1.0);

  /// The brightness at slider position [travel], to the whole percent.
  static double brightnessAt(double travel) =>
      ((kMinDisplayBrightness + travel.clamp(0.0, 1.0) * _range) * 100)
          .round() /
      100;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final brightness = context.select<DisplayBrightnessCubit, double>(
      (cubit) => cubit.state.levelOf(role),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          l10n.trayBrightnessLabel,
          style: TextStyle(
            fontSize: 21,
            fontWeight: FontWeight.w700,
            color: context.setupPalette.ink,
            height: 1.2,
          ),
        ),
        const SizedBox(height: 14),
        SetupSlider(
          key: Key('displays_brightness_${role.name}'),
          value: travelOf(brightness),
          label: l10n.trayBrightnessPercent((brightness * 100).round()),
          semanticLabel: l10n.trayBrightnessLabel,
          labelOf: (travel) =>
              l10n.trayBrightnessPercent((brightnessAt(travel) * 100).round()),
          step: step,
          onChanged: (travel) =>
              editDisplayBrightness(context, role, brightnessAt(travel)),
          onDoubleTap: () =>
              editDisplayBrightness(context, role, kDefaultDisplayBrightness),
        ),
      ],
    );
  }
}

/// How long the console waits before it dims both screens.
class _DimBlock extends StatelessWidget {
  const new();

  void _choose(BuildContext context, int seconds) {
    final cubit = context.read<IdleDimCubit>();
    final notices = context.read<NoticesCubit>();
    unawaited(() async {
      try {
        await cubit.setSeconds(seconds);
        notices.clear(AppNoticeId.idleDimSave);
      } on Object {
        notices.show(displaySaveFailedNotice(AppNoticeId.idleDimSave));
      }
    }());
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final seconds = context.select<IdleDimCubit, int>(
      (cubit) => cubit.state.seconds,
    );
    return SetupBlock(
      title: l10n.displaysDimWhileIdle,
      help: l10n.displaysDimNote,
      children: [
        // The block adds no gap before an Expanded; the board has one.
        const SizedBox.shrink(),
        Expanded(
          child: SetupChoice<int>(
            values: SettingsRepository.idleDimChoices,
            selected: seconds,
            label: (value) => value == 0
                ? l10n.displaysDimNever
                : l10n.displaysDimMinutes(value ~/ 60),
            keyOf: (value) => Key('displays_dim_$value'),
            onChanged: (value) => _choose(context, value),
          ),
        ),
      ],
    );
  }
}

/// Runs a console lights change; a failed save says so in the top bar,
/// cleared by the next change that does save. The change applies either
/// way.
void _editLights(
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

/// The pedal and encoder lights: how bright, and whether they follow the
/// room's light. While they follow it the slider makes them brighter or
/// darker than the light says. The head leads to the light sensor's page.
class _LightsBlock extends StatelessWidget {
  const new();

  static const double _range =
      ConsoleLedSettings.maxBrightness - ConsoleLedSettings.minBrightness;

  /// The fixed slider's position for [brightness].
  static double travelOf(double brightness) =>
      ((brightness - ConsoleLedSettings.minBrightness) / _range).clamp(
        0.0,
        1.0,
      );

  /// The fixed brightness at slider position [travel], to the whole percent.
  static double brightnessAt(double travel) =>
      ((ConsoleLedSettings.minBrightness + travel.clamp(0.0, 1.0) * _range) *
              100)
          .round() /
      100;

  /// Brightness points a full offset moves.
  static final int _offsetPoints = (consoleLedCurve.offsetSpan * 100).round();

  /// The offset at slider position [travel], in whole points of brightness.
  static double offsetAt(double travel) =>
      ((travel.clamp(0.0, 1.0) * 2 - 1) * _offsetPoints).round() /
      _offsetPoints;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final state = context.watch<ConsoleLedsCubit>().state;
    // A slider draft shows here as it does on the lights.
    final settings = state.shown;
    final automatic = settings.automatic;
    // The slider sets what the lights follow now: the offset while they
    // follow the sensor, else the fixed brightness.
    final offsetSlider = state.followingLight;
    final travel = offsetSlider
        ? (settings.offset + 1) / 2
        : travelOf(settings.brightness);
    String shift(double travel) {
      final points = (offsetAt(travel) * _offsetPoints).round();
      return l10n.consoleLedsOffsetPercent(points > 0 ? '+$points' : '$points');
    }

    final help = switch (state.light?.sensor) {
      null when state.holding => l10n.consoleLedsNoteHolding,
      null => l10n.consoleLedsNoteNotReported,
      PedalLightSensor.none => l10n.consoleLedsNoteNoSensor,
      PedalLightSensor.reading =>
        automatic
            ? l10n.consoleLedsNoteAutomatic
            : l10n.setupDisplaysLightsHelp,
    };
    return SetupBlock(
      key: const Key('displays_block_lights'),
      title: l10n.consoleLedsTitle,
      help: help,
      headRight: _SensorLink(
        label: l10n.consoleLedsSensorPanel,
        onTap: () => Navigator.push(context, ConsoleLedsPage.route()),
      ),
      children: [
        SetupSlider(
          key: Key('console_leds_${offsetSlider ? 'offset' : 'brightness'}'),
          value: travel,
          label: offsetSlider
              ? shift(travel)
              : l10n.trayBrightnessPercent(
                  (brightnessAt(travel) * 100).round(),
                ),
          semanticLabel: offsetSlider
              ? l10n.consoleLedsOffset
              : l10n.trayBrightnessLabel,
          labelOf: (travel) => offsetSlider
              ? shift(travel)
              : l10n.trayBrightnessPercent(
                  (brightnessAt(travel) * 100).round(),
                ),
          step: offsetSlider ? 1 / (2 * _offsetPoints) : 0.01 / _range,
          // Dragging previews; a release saves.
          onChanged: (travel) {
            final cubit = context.read<ConsoleLedsCubit>();
            offsetSlider
                ? cubit.previewOffset(offsetAt(travel))
                : cubit.previewBrightness(brightnessAt(travel));
          },
          onChangeEnd: (travel) => _editLights(
            context,
            (cubit) => offsetSlider
                ? cubit.setOffset(offsetAt(travel))
                : cubit.setBrightness(brightnessAt(travel)),
          ),
          // A drag that never ended leaves the lights as they were saved.
          onChangeCancel: context.read<ConsoleLedsCubit>().cancelDraft,
          onDoubleTap: () => _editLights(
            context,
            (cubit) => offsetSlider
                ? cubit.setOffset(0)
                : cubit.setBrightness(ConsoleLedSettings.maxBrightness),
          ),
        ),
        SetupChoice<bool>(
          key: const Key('console_leds_mode'),
          values: const [true, false],
          selected: automatic,
          label: (follow) =>
              follow ? l10n.consoleLedsAutomatic : l10n.consoleLedsManual,
          keyOf: (follow) =>
              Key('console_leds_${follow ? 'automatic' : 'manual'}'),
          // Without a sensor the room's light cannot be followed; a console
          // left following it can still go back to Fixed.
          enabled: (follow) => !follow || state.sensorFitted || automatic,
          onChanged: (follow) => _editLights(
            context,
            (cubit) => cubit.setAutomatic(automatic: follow),
          ),
        ),
      ],
    );
  }
}

/// The Console lights head's way to the light sensor's page: its name in
/// the row value's grey and the chevron.
class _SensorLink extends StatelessWidget {
  const new({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final title = SetupText.blockTitle(context);
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: SetupFocusable(
        key: const Key('displays_console_leds'),
        ringGap: SetupFocusable.rowGap,
        onActivate: onTap,
        // As tall as the title's line, so the link is level with it.
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: MediaQuery.textScalerOf(context)
                .scale(title.fontSize! * title.height!)
                .roundToDouble(),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(label, style: SetupText.rowValue(context)),
              const SizedBox(width: 8),
              SetupGlyphIcon(
                SetupGlyph.chevron,
                size: 26,
                stroke: 2.6,
                color: context.setupPalette.dim,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Touch calibration, one row per screen. A screen that is unplugged, or a
/// console that cannot calibrate, shows its row faded, with the reason in
/// place of its line, and without a way in.
///
/// How the last calibration ended stands under its row's name, until another
/// starts or the page closes.
class _TouchBlock extends StatefulWidget {
  const new();

  @override
  State<_TouchBlock> createState() => _TouchBlockState();
}

class _TouchBlockState extends State<_TouchBlock> {
  ({TouchScreen screen, TouchCalibrationResult result})? _last;

  Future<void> _calibrate(TouchScreen screen) async {
    setState(() => _last = null);
    final result = await Navigator.push(
      context,
      TouchCalibrationPage.route(screen),
    );
    if (!mounted || result == null) return;
    setState(() => _last = (screen: screen, result: result));
  }

  String _sub(AppLocalizations l10n, TouchScreen screen) => switch (_last) {
    (screen: final last, :final result) when last == screen => switch (result) {
      .kept => l10n.setupDisplaysCalibrationKept,
      .timedOut => l10n.setupDisplaysCalibrationTimedOut,
    },
    _ => l10n.setupDisplaysCalibrateHelp,
  };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final unplugged = context.watch<DisplayPresenceCubit>().state;
    final support = context.watch<TouchCalibrationSupportCubit>().state;
    String? off(DisplayRole role) => unplugged.contains(role)
        ? l10n.displaysNotConnected
        : switch (support) {
            .checking || .supported => null,
            .unsupported || .failed => l10n.setupDisplaysCalibrateUnavailable,
          };
    VoidCallback? calibrate(DisplayRole role, TouchScreen screen) =>
        support == TouchCalibrationSupport.supported && off(role) == null
        ? () => unawaited(_calibrate(screen))
        : null;
    return SetupBlock(
      title: l10n.setupDisplaysTouch,
      gap: 0,
      children: [
        SetupLinkRow(
          key: const Key('displays_calibrate_track'),
          label: l10n.setupDisplaysCalibrateReadout,
          sub: _sub(l10n, TouchScreen.readout),
          off: off(DisplayRole.track),
          onTap: calibrate(DisplayRole.track, TouchScreen.readout),
        ),
        SetupLinkRow(
          key: const Key('displays_calibrate_main'),
          label: l10n.setupDisplaysCalibrateStage,
          sub: _sub(l10n, TouchScreen.main),
          off: off(DisplayRole.main),
          last: true,
          onTap: calibrate(DisplayRole.main, TouchScreen.main),
        ),
      ],
    );
  }
}
