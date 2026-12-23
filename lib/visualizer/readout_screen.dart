import 'package:console_services_repository/console_services_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/appliance/screen_capture.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/settings/touch_calibration/view/calibration_target.dart';
import 'package:segno/settings/touch_calibration/view/visible_area_step.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/visualizer/cubit/readout_screen_cubit.dart';
import 'package:segno/visualizer/segno_screen.dart';
import 'package:segno/visualizer/waveform_window.dart';

/// Entrypoint for the readout, which ivi-homescreen runs as its own engine on
/// the 7"'s output.
///
/// It owns no audio engine: it draws what the main screen sends over the
/// screen link in [readout], which the composition root has started, and
/// reports a touch on it back as activity, or as a calibration tap while the
/// main screen is calibrating its touch. [console] asks for captures of the
/// readout and writes them.
void runReadoutScreen({
  required ReadoutScreenRepository readout,
  required ConsoleServicesRepository console,
}) {
  runApp(
    ScreenCapture(
      screen: SegnoScreen.readout,
      repository: console,
      child: ReadoutScreen(repository: readout),
    ),
  );
}

/// The readout screen: a calibration step while the main screen is
/// calibrating the 7"'s touch; otherwise [WaveformWindowApp] while the main
/// screen wants it drawn, or the readout's own background with nothing on it.
class ReadoutScreen extends StatelessWidget {
  /// Creates a [ReadoutScreen] drawing what [repository] receives.
  const new({required this.repository, super.key});

  /// The readout's end of the screen link.
  final ReadoutScreenRepository repository;

  @override
  Widget build(BuildContext context) => BlocProvider(
    create: (_) => ReadoutScreenCubit(repository: repository),
    child: const ReadoutScreenView(),
  );
}

/// [ReadoutScreen]'s face, under its [ReadoutScreenCubit].
///
/// The waveform and the readout reach [WaveformWindowApp] through notifiers
/// this view keeps, so a frame repaints the waveform without rebuilding the
/// readout around it.
class ReadoutScreenView extends StatefulWidget {
  /// Creates a [ReadoutScreenView].
  const new({super.key});

  @override
  State<ReadoutScreenView> createState() => _ReadoutScreenViewState();
}

class _ReadoutScreenViewState extends State<ReadoutScreenView> {
  late final ValueNotifier<WaveformFrame> _frame;
  late final ValueNotifier<PerformanceReadout> _readout;

  @override
  void initState() {
    super.initState();
    final state = context.read<ReadoutScreenCubit>().state;
    _frame = ValueNotifier(state.frame);
    _readout = ValueNotifier(state.readout);
  }

  @override
  void dispose() {
    _frame.dispose();
    _readout.dispose();
    super.dispose();
  }

  void _onState(BuildContext context, ReadoutScreenState state) {
    _frame.value = state.frame;
    _readout.value = state.readout;
  }

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<ReadoutScreenCubit>();
    return BlocListener<ReadoutScreenCubit, ReadoutScreenState>(
      listener: _onState,
      child: BlocBuilder<ReadoutScreenCubit, ReadoutScreenState>(
        buildWhen: (previous, current) =>
            previous.calibration != current.calibration ||
            previous.calibrationArea != current.calibrationArea ||
            previous.visible != current.visible ||
            previous.view != current.view ||
            previous.footModeChanged != current.footModeChanged ||
            previous.readout.highContrast != current.readout.highContrast,
        builder: (context, state) {
          final area = state.calibrationArea;
          final highContrast = state.readout.highContrast;
          if (area != null) {
            return ReadoutVisibleAreaFace(
              area: area,
              highContrast: highContrast,
              onActivity: cubit.activity,
              onChanged: cubit.moveCalibrationArea,
              onAnswer: cubit.answerCalibrationArea,
            );
          }
          final calibration = state.calibration;
          if (calibration != null) {
            return ReadoutCalibrationFace(
              calibration: calibration,
              highContrast: highContrast,
              onTap: cubit.calibrationTap,
            );
          }
          return state.visible
              ? WaveformWindowApp(
                  frame: _frame,
                  readout: _readout,
                  view: state.view,
                  onActivity: cubit.activity,
                  onView: cubit.showView,
                  footModeChanged: state.footModeChanged,
                  highContrast: highContrast,
                )
              : ColoredBox(
                  color: AppTheme.readoutFor(highContrast: highContrast)
                      .scaffoldBackgroundColor,
                );
        },
      ),
    );
  }
}

/// The 7" while the part of it the metal leaves visible is found
/// ([VisibleAreaStep]). What a player does goes back to the main screen,
/// which moves the line and leads on.
class ReadoutVisibleAreaFace extends StatelessWidget {
  /// Creates a [ReadoutVisibleAreaFace].
  const new({
    required this.area,
    required this.onActivity,
    required this.onChanged,
    required this.onAnswer,
    this.highContrast = false,
    super.key,
  });

  /// Where the line is.
  final ReadoutVisibleArea area;

  /// Called with each touch, so a long hold keeps the console awake.
  final VoidCallback onActivity;

  /// Called with the area a moved side makes.
  final ValueChanged<ReadoutVisibleArea> onChanged;

  /// Called with the answer to the question.
  final void Function({required bool next}) onAnswer;

  /// Whether the high-contrast colours are on.
  final bool highContrast;

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: (_) => onActivity(),
    child: MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.readoutFor(highContrast: highContrast),
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) =>
          AppTextDefaults(child: child ?? const SizedBox.shrink()),
      home: Builder(
        builder: (context) => Scaffold(
          backgroundColor: context.systemPalette.ground,
          body: SizedBox.expand(
            child: VisibleAreaStep(
              area: area,
              metrics: VisibleAreaMetrics.readout,
              onChanged: onChanged,
              onCancel: () => onAnswer(next: false),
              onNext: () => onAnswer(next: true),
            ),
          ),
        ),
      ),
    ),
  );
}

/// The 7" while its touch is calibrated: the calibration area's ground, the
/// target to tap, and which step it is. Every tap goes back to the main
/// screen, which does the measuring, normalized to the whole panel because
/// that is the space the touch calibration matrix maps onto.
class ReadoutCalibrationFace extends StatelessWidget {
  /// Creates a [ReadoutCalibrationFace].
  const new({
    required this.calibration,
    required this.onTap,
    this.highContrast = false,
    super.key,
  });

  /// The step on screen.
  final ReadoutCalibration calibration;

  /// Called with each tap, normalized to the panel.
  final void Function(({double x, double y}) tap) onTap;

  /// Whether the high-contrast colours are on.
  final bool highContrast;

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: AppTheme.readoutFor(highContrast: highContrast),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Builder(
          builder: (context) {
            final surface = context.surface;
            return LayoutBuilder(
              builder: (context, constraints) {
                final size = constraints.biggest;
                return Listener(
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (event) => onTap((
                    x: event.localPosition.dx / size.width,
                    y: event.localPosition.dy / size.height,
                  )),
                  child: ColoredBox(
                    color: surface.background,
                    child: Stack(
                      children: [
                        PositionedCalibrationTarget(
                          target: calibration.target,
                          area: size,
                        ),
                        Positioned(
                          top: 16,
                          right: 20,
                          child: Text(
                            calibration.label,
                            key: const Key('readout_calibration_label'),
                            style: TextStyle(
                              color: surface.textSecondary,
                              fontSize: 15,
                              decoration: TextDecoration.none,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            );
          },
        ),
      ),
    );
  }
}
