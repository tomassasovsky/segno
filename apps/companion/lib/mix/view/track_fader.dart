import 'package:audio_values/audio_values.dart';
import 'package:companion/common/level_text.dart';
import 'package:companion/l10n/l10n.dart';
import 'package:companion/mix/cubit/mix_cubit.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

/// The level of a track with its loop inside, lit where the music is.
class const TrackFader({
  required final int channel,
  required final MixTrack track,

  /// The time that its loop is on, in µs.
  required final ValueGetter<int> now,
  super.key,
}) extends StatefulWidget {
  @override
  State<TrackFader> createState() => _TrackFaderState();
}

class _TrackFaderState extends State<TrackFader>
    with SingleTickerProviderStateMixin {
  final ValueNotifier<double?> _playhead = ValueNotifier(null);
  late final Ticker _ticker = createTicker((_) => _place());
  late final MixCubit _mix = context.read<MixCubit>();
  bool _still = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _still = context.isStill;
    _run();
  }

  @override
  void didUpdateWidget(TrackFader oldWidget) {
    super.didUpdateWidget(oldWidget);
    _run();
  }

  void _run() {
    // Without motion nothing runs through the loop: the bars above say where
    // the music is.
    final runs = widget.track.isMoving && !_still;
    if (runs && !_ticker.isActive) {
      _ticker.start();
    } else if (!runs) {
      _ticker.stop();
    }
    _place();
  }

  // From the loop itself in every frame, so a late one moves nothing.
  void _place() => _playhead.value = _ticker.isActive
      ? widget.track.loop!.positionAt(widget.now())
      : null;

  @override
  void dispose() {
    _ticker.dispose();
    _playhead.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final MixTrack(:name, :gain, :travel, :status, :picture) = widget.track;
    final channel = widget.channel;
    return LevelFader(
      axis: context.isWide ? Axis.vertical : Axis.horizontal,
      label: l10n.levelOf(name),
      text: levelText(l10n, gain),
      textAt: (travel) => levelText(l10n, mixerGainAt(travel)),
      value: travel,
      color: context.colors.track(channel),
      muted: status == MixTrackStatus.muted,
      peaks: picture,
      playhead: _playhead,
      resetValue: mixerTravelFor(1),
      onStart: () => _mix.holdLevel(channel),
      onChanged: (travel) => _mix.turnLevel(channel, travel),
      onEnd: () => _mix.releaseLevel(channel),
    );
  }
}
