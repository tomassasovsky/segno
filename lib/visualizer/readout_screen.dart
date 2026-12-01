import 'dart:async';

import 'package:console_services_repository/console_services_repository.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:readout_repository/readout_repository.dart';
import 'package:segno/appliance/screen_capture.dart';
import 'package:segno/settings/touch_calibration/view/calibration_target.dart';
import 'package:segno/theme/theme.dart';
import 'package:segno/visualizer/cubit/readout_screen_cubit.dart';
import 'package:segno/visualizer/segno_screen.dart';
import 'package:segno/visualizer/waveform_window.dart';

/// Entrypoint for the readout, which ivi-homescreen runs as its own engine on
/// the 7"'s output.
///
/// It owns no audio engine: it draws what the main screen sends over the
/// screen link in [readout], and reports a touch on it back as activity, or
/// as a calibration tap while the main screen is calibrating its touch.
/// [console] asks for captures of the readout and writes them.
Future<void> runReadoutScreen({
  required ReadoutScreenRepository readout,
  required ConsoleServicesRepository console,
}) async {
  WidgetsFlutterBinding.ensureInitialized();
  readout.start();
  runApp(
    ScreenCapture(
      screen: SegnoScreen.readout,
      repository: console,
      child: ReadoutScreen(repository: readout),
    ),
  );
  // Pings are answered from the first raster on: an answer then says the 7"
  // draws, which is what the boot health gate needs to know (#976).
  unawaited(
    WidgetsBinding.instance.waitUntilFirstFrameRasterized.then(
      (_) => readout.markRastered(),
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
  final _refusals = StreamController<ReadoutRefusal>.broadcast();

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
    unawaited(_refusals.close());
    super.dispose();
  }

  void _onState(BuildContext context, ReadoutScreenState state) {
    _frame.value = state.frame;
    _readout.value = state.readout;
  }

  @override
  Widget build(BuildContext context) {
    final cubit = context.read<ReadoutScreenCubit>();
    return MultiBlocListener(
      listeners: [
        BlocListener<ReadoutScreenCubit, ReadoutScreenState>(
          listener: _onState,
        ),
        BlocListener<ReadoutScreenCubit, ReadoutScreenState>(
          listenWhen: (previous, current) =>
              previous.refusals != current.refusals,
          listener: (context, state) => _refusals.add(state.refusal!),
        ),
      ],
      child: BlocBuilder<ReadoutScreenCubit, ReadoutScreenState>(
        buildWhen: (previous, current) =>
            previous.calibration != current.calibration ||
            previous.visible != current.visible,
        builder: (context, state) {
          final calibration = state.calibration;
          if (calibration != null) {
            return ReadoutCalibrationFace(
              calibration: calibration,
              onTap: cubit.calibrationTap,
            );
          }
          return state.visible
              ? WaveformWindowApp(
                  frame: _frame,
                  readout: _readout,
                  onActivity: cubit.activity,
                  onCommand: cubit.command,
                  refusals: _refusals.stream,
                )
              : ColoredBox(color: AppTheme.readout.scaffoldBackgroundColor);
        },
      ),
    );
  }
}

/// The 7" while its touch is calibrated: the calibration area's ground, the
/// target to tap, and which step it is. Every tap goes back to the main
/// screen, which does the measuring, normalized to the whole panel because
/// that is the space the touch calibration matrix maps onto.
class ReadoutCalibrationFace extends StatelessWidget {
  /// Creates a [ReadoutCalibrationFace].
  const new({required this.calibration, required this.onTap, super.key});

  /// The step on screen.
  final ReadoutCalibration calibration;

  /// Called with each tap, normalized to the panel.
  final void Function(({double x, double y}) tap) onTap;

  @override
  Widget build(BuildContext context) {
    return Theme(
      data: AppTheme.readout,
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
