import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:segno/looper/cubit/looper_bloc.dart';

/// Blinks [child] on the beat (`LOOK AND FEEL / Tokens`: "Waiting actions
/// blink on the beat, on half, off half"): fully drawn for each beat's
/// first half, a quarter bright for its second, restarting on every beat the
/// transport reports. With no tempo it keeps the boards' one-second beat.
/// Reduced motion holds it steady, so the card's outline alone says it waits.
class QueuedBlink extends StatefulWidget {
  /// Creates a [QueuedBlink].
  const new({required this.child, super.key});

  /// What blinks.
  final Widget child;

  /// The opacity of a beat's second half.
  static const double offOpacity = 0.25;

  @override
  State<QueuedBlink> createState() => _QueuedBlinkState();
}

class _QueuedBlinkState extends State<QueuedBlink>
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
      // A new beat, tempo or motion setting restarts the blink on the beat.
      beat: (beat, period, still),
      onBeat: () => _restart(period, still: still),
      child: AnimatedBuilder(
        animation: _beat,
        builder: (context, child) => Opacity(
          opacity: _beat.value < 0.5 ? 1 : QueuedBlink.offOpacity,
          child: child,
        ),
        child: widget.child,
      ),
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
