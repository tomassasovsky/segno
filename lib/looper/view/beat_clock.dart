import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';

/// Builds with the beat: an animation that runs 0 to 1 over each beat,
/// restarting on every beat the transport reports and on a new tempo. While
/// the transport reports none, it runs on at the tempo; with no tempo it
/// takes the boards' one second. Reduced motion holds it at 0.
class BeatClock extends StatefulWidget {
  /// Creates a [BeatClock].
  const new({required this.builder, super.key});

  /// Builds what moves with the beat.
  final Widget Function(BuildContext context, Animation<double> beat) builder;

  @override
  State<BeatClock> createState() => _BeatClockState();
}

class _BeatClockState extends State<BeatClock>
    with SingleTickerProviderStateMixin {
  late final AnimationController _beat = AnimationController(vsync: this);

  @override
  void dispose() {
    _beat.dispose();
    super.dispose();
  }

  void _restart(Duration period, {required bool still}) {
    if (still) {
      _beat
        ..stop()
        ..value = 0;
      return;
    }
    _beat
      ..duration = period
      ..value = 0
      ..repeat();
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    final (bpm, beat) = context.select<LooperBloc, (double, int)>(
      (bloc) =>
          (bloc.state.transport.tempoBpm, bloc.state.transport.currentBeat),
    );
    final period = bpm > 0
        ? Duration(microseconds: (60e6 / bpm).round())
        : const Duration(seconds: 1);
    return _BeatSync(
      // A new beat, tempo or motion setting restarts the beat.
      beat: (beat, period, still),
      onBeat: () => _restart(period, still: still),
      child: widget.builder(context, _beat),
    );
  }
}

/// Calls [onBeat] when it is first built and whenever [beat] changes.
class _BeatSync extends StatefulWidget {
  const new({required this.beat, required this.onBeat, required this.child});

  final Object beat;
  final VoidCallback onBeat;
  final Widget child;

  @override
  State<_BeatSync> createState() => _BeatSyncState();
}

class _BeatSyncState extends State<_BeatSync> {
  @override
  void initState() {
    super.initState();
    widget.onBeat();
  }

  @override
  void didUpdateWidget(_BeatSync oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.beat != widget.beat) widget.onBeat();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Flashes [child] white on the beat: at once, gone by the middle of the
/// beat. Still with no tempo and with reduced motion.
class BeatFlash extends StatelessWidget {
  /// Creates a [BeatFlash].
  const new({required this.radius, required this.child, super.key});

  /// The corners of [child].
  final double radius;

  /// What flashes.
  final Widget child;

  /// How bright the flash starts.
  static const double _peak = 0.6;

  @override
  Widget build(BuildContext context) {
    final flashes =
        !MediaQuery.disableAnimationsOf(context) &&
        context.select<LooperBloc, bool>(
          (bloc) => bloc.state.transport.tempoBpm > 0,
        );
    return Stack(
      fit: StackFit.passthrough,
      children: [
        child,
        if (flashes)
          Positioned.fill(
            child: IgnorePointer(
              child: RepaintBoundary(
                child: BeatClock(
                  builder: (context, beat) => FadeTransition(
                    key: const Key('beat_flash'),
                    opacity: Tween<double>(begin: _peak, end: 0).animate(
                      CurvedAnimation(
                        parent: beat,
                        curve: const Interval(0, 0.5, curve: Curves.easeOut),
                      ),
                    ),
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(radius),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
