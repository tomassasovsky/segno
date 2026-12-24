import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pedal_repository/pedal_repository.dart';
import 'package:segno/audio_setup/cubit/audio_setup_cubit.dart';
import 'package:segno/common/system_sheet.dart';
import 'package:segno/common/system_steps.dart';
import 'package:segno/l10n/l10n.dart';
import 'package:segno/pedal/cubit/pedal_cubit.dart';
import 'package:segno/theme/theme.dart';

/// The console's startup screen (SysStartup): the word, the bar and the
/// steps, drawn over [child] (the stage) from the first frame until the
/// stage is ready, then faded out. While it covers, taps stop at it and
/// [covers] tells the encoder to wait.
///
/// The audio interface opens before the first frame (`runSegno` starts the
/// engine before it runs the app), so its step is already done when this
/// draws. The pedals are ready when the pedal board's link has said hello;
/// a console with no board attached waits [pedalTimeout] and goes on. No
/// session reopens at boot, so the board's "Opening …" step is not drawn.
class StartupCover extends StatefulWidget {
  /// Creates a [StartupCover].
  const new({
    required this.child,
    this.pedalTimeout = const Duration(seconds: 4),
    super.key,
  });

  /// The app it covers. It stays mounted while the cover comes and goes.
  final Widget child;

  /// Whether a startup cover above [context] still covers the stage.
  static bool covers(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_Covering>()?.covering ?? false;

  /// How long the cover waits for a pedal board that does not answer.
  final Duration pedalTimeout;

  /// How long the bar stays full before the cover fades, so the last step
  /// is seen done.
  static const Duration settle = Duration(milliseconds: 300);

  @override
  State<StartupCover> createState() => _StartupCoverState();
}

class _StartupCoverState extends State<StartupCover> {
  Timer? _timeout;
  Timer? _settle;

  /// Fading out.
  var _leaving = false;

  /// Faded out: nothing is drawn and nothing is covered.
  var _gone = false;

  @override
  void initState() {
    super.initState();
    _timeout = Timer(widget.pedalTimeout, _leave);
    if (_pedalsReady(context.read<PedalCubit>().state.status)) _ready();
  }

  @override
  void dispose() {
    _timeout?.cancel();
    _settle?.cancel();
    super.dispose();
  }

  static bool _pedalsReady(PedalLinkStatus status) =>
      status != PedalLinkStatus.disconnected;

  void _ready() {
    _timeout?.cancel();
    _settle ??= Timer(StartupCover.settle, _leave);
  }

  void _leave() {
    if (!mounted || _leaving) return;
    setState(() => _leaving = true);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final pedals = context.select<PedalCubit, PedalLinkStatus>(
      (cubit) => cubit.state.status,
    );
    final device = context.select<AudioSetupCubit, String>(
      (cubit) => cubit.state.engineStatus.deviceName,
    );
    final pedalsDone = _pedalsReady(pedals);
    final steps = <SystemStep>[
      (
        label: device.isEmpty ? l10n.startupInterface : device,
        progress: SystemStepProgress.done,
      ),
      (
        label: l10n.startupPedals,
        progress: pedalsDone ? SystemStepProgress.done : SystemStepProgress.now,
      ),
    ];
    final done = steps.where((s) => s.progress == .done).length;
    final cover = BlocListener<PedalCubit, PedalState>(
      listenWhen: (previous, current) =>
          !_pedalsReady(previous.status) && _pedalsReady(current.status),
      listener: (_, _) => _ready(),
      child: AnimatedOpacity(
        key: const Key('startup_cover'),
        opacity: _leaving ? 0 : 1,
        duration: kSystemSheetClose,
        curve: Curves.easeOut,
        onEnd: () {
          if (_leaving) setState(() => _gone = true);
        },
        // Taps wait for the stage, as on any other start screen.
        child: AbsorbPointer(
          child: ColoredBox(
            color: context.systemPalette.ground,
            // Drawn over the app, outside its routes: the Material gives
            // it the theme's text style in place of the app's error style.
            child: Material(
              type: MaterialType.transparency,
              child: AppTextDefaults(
                child: Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    spacing: 56,
                    children: [
                      AppText(
                        'segno',
                        style: TextStyle(
                          color: context.stagePalette.ink,
                          fontSize: 120,
                          fontWeight: FontWeight.w700,
                          letterSpacing: -3,
                          height: 1.21,
                        ),
                      ),
                      TweenAnimationBuilder<double>(
                        tween: Tween(end: done / steps.length),
                        duration: kSystemSheetOpen,
                        curve: Curves.easeOut,
                        builder: (context, value, _) => SystemBar(value: value),
                      ),
                      SystemSteps(steps: steps),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return _Covering(
      covering: !_gone,
      child: Stack(
        fit: StackFit.expand,
        children: [widget.child, if (!_gone) cover],
      ),
    );
  }
}

/// What [StartupCover.covers] reads.
class _Covering extends InheritedWidget {
  const new({required this.covering, required super.child});

  final bool covering;

  @override
  bool updateShouldNotify(_Covering oldWidget) =>
      covering != oldWidget.covering;
}
