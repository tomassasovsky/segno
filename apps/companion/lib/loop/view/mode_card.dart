import 'dart:async';
import 'dart:math' as math;

import 'package:companion/l10n/l10n.dart';
import 'package:companion/loop/cubit/loop_cubit.dart';
import 'package:companion/loop/view/loop_card.dart';
import 'package:companion/loop/view/loop_mode_text.dart';
import 'package:companion/loop/view/mode_dialogs.dart';
import 'package:companion_protocol/companion_protocol.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// How the tracks loop together, and what each of them is in the modes that
/// tell them apart.
class const ModeCard({super.key}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final mode = context.select<LoopCubit, LooperMode?>(
      (cubit) => cubit.state.mode,
    );
    final hasSource = mode == LooperMode.sync || mode == LooperMode.band;
    final scale = context.scale;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: context.colors.card,
        borderRadius: BorderRadius.circular(scale(18)),
      ),
      child: Padding(
        padding: EdgeInsets.all(scale(10)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Semantics(
              container: true,
              explicitChildNodes: true,
              label: l10n.loopMode,
              child: context.isWide
                  ? IntrinsicHeight(child: _ModeTiles(chosen: mode))
                  // They are all as high there.
                  : _ModeTiles(chosen: mode),
            ),
            if (hasSource)
              _InCard(
                child: LoopField(
                  title: l10n.loopSource,
                  children: const [_Sources()],
                ),
              ),
            if (mode == LooperMode.band)
              _InCard(
                child: LoopField(
                  title: l10n.loopRhythm,
                  help: l10n.loopRhythmHelp,
                  children: const [_RhythmTracks()],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class const _ModeTiles({required final LooperMode? chosen})
    extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final isWide = context.isWide;
    return Row(
      crossAxisAlignment: isWide
          ? CrossAxisAlignment.stretch
          : CrossAxisAlignment.start,
      spacing: context.scale(isWide ? 6 : 2),
      children: [
        for (final mode in LooperMode.values)
          Expanded(
            child: _ModeTile(mode: mode, isChosen: mode == chosen),
          ),
      ],
    );
  }
}

/// The room around a setting under the modes.
class const _InCard({required final Widget child}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: scale(8))
          .copyWith(top: scale(14 - LoopField.above), bottom: scale(6)),
      child: child,
    );
  }
}

class const _ModeTile({
  required final LooperMode mode,
  required final bool isChosen,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final scale = context.scale;
    final colors = context.colors;
    final isWide = context.isWide;
    final name = l10n.nameOfMode(mode);
    final line = l10n.lineOfMode(mode);
    final art = CustomPaint(
      painter: _ModeArt(mode, color: isChosen ? colors.onInk : colors.off),
    );
    return CompanionTap(
      onTap: () => unawaited(chooseLoopMode(context, mode)),
      label: '$name. $line',
      selected: isChosen,
      radius: context.spacing.tileCorner,
      ground: isChosen ? colors.ink : Colors.transparent,
      child: Padding(
        padding: isWide
            ? EdgeInsets.symmetric(horizontal: scale(16), vertical: scale(14))
            : EdgeInsets.symmetric(horizontal: scale(8), vertical: scale(10)),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (isWide)
              SizedBox(
                width: scale(72),
                height: scale(72) / _ModeArt.size.aspectRatio,
                child: art,
              )
            else
              ConstrainedBox(
                constraints: BoxConstraints(maxWidth: scale(72)),
                child: AspectRatio(
                  aspectRatio: _ModeArt.size.aspectRatio,
                  child: art,
                ),
              ),
            SizedBox(height: scale(10)),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                name,
                style: context.type.label.copyWith(
                  fontSize: scale(isWide ? 18 : 15),
                  fontWeight: FontWeight.w600,
                  color: isChosen ? colors.onInk : colors.ink,
                ),
              ),
            ),
            // A phone has no room for it.
            if (isWide)
              Padding(
                padding: EdgeInsets.only(top: scale(2)),
                child: Text(
                  line,
                  style: context.type.caption.copyWith(
                    color: isChosen ? colors.onInkDim : colors.sub,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Three tracks as they loop in [mode].
class const _ModeArt(final LooperMode mode, {required final Color color})
    extends CustomPainter {
  static const Size size = Size(60, 26);

  /// Where each loop of a track begins, and how wide it is.
  static const Map<LooperMode, List<List<(double, double)>>> _tracks = {
    LooperMode.multi: [
      [(0, 60)],
      [(0, 60)],
      [(0, 60)],
    ],
    LooperMode.sync: [
      [(0, 60)],
      [(0, 28), (32, 28)],
      [(0, 12), (16, 12), (32, 12), (48, 12)],
    ],
    LooperMode.song: [
      [(0, 18)],
      [(21, 18)],
      [(42, 18)],
    ],
    LooperMode.band: [
      [(0, 60)],
      [(0, 28)],
      [(32, 28)],
    ],
    LooperMode.free: [
      [(0, 26), (30, 26)],
      [(8, 40)],
      [(4, 16), (24, 16), (44, 14)],
    ],
  };

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(size.width / _ModeArt.size.width);
    final paint = Paint()..color = color;
    for (final (row, loops) in _tracks[mode]!.indexed) {
      for (final (left, width) in loops) {
        canvas.drawRRect(
          RRect.fromRectAndRadius(
            Rect.fromLTWH(left, row * 9.5, width, 6),
            const Radius.circular(1.5),
          ),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_ModeArt old) => old.mode != mode || old.color != color;
}

/// Which track the others take their timing from.
class const _Sources() extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final modes = context.select<LoopCubit, LoopModesInfo?>(
      (cubit) => cubit.state.modes,
    );
    return _Tracks(
      chosen: {?modes?.source},
      canTap: modes?.sources.containsKey,
      onTap: (channel) => unawaited(chooseTimingSource(context, channel)),
    );
  }
}

/// Which tracks always play.
class const _RhythmTracks() extends StatelessWidget {
  @override
  Widget build(BuildContext context) => _Tracks(
    chosen: context.select<LoopCubit, Set<int>>(
      (cubit) => cubit.state.modes?.rhythm ?? const {},
    ),
    areToggles: true,
    onTap: context.read<LoopCubit>().switchRhythm,
  );
}

/// The tracks beside each other, each as wide as its name needs. They share
/// the rest of the card, and scroll where they have no room in it.
class const _Tracks({
  required final Set<int> chosen,
  required final ValueChanged<int> onTap,

  /// Whether the track at a channel can be tapped. Without it all can.
  final bool Function(int channel)? canTap,
  final bool areToggles = false,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final tracks = context.select<LoopCubit, Map<int, TrackInfo>>(
      (cubit) => cubit.state.tracks,
    );
    final scale = context.scale;
    final padding = scale(context.isWide ? 8 : 12);
    final widths = {
      for (final MapEntry(key: channel, value: track) in tracks.entries)
        channel: math.max(
          scale(44),
          CompanionSegment.widthOf(context, track.name, padding: padding),
        ),
    };
    final needed = widths.values.fold<double>(0, (sum, width) => sum + width);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: context.colors.well,
        borderRadius: BorderRadius.circular(context.spacing.pill),
      ),
      child: Padding(
        padding: EdgeInsets.all(scale(4)),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(context.spacing.pill),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final rest = math.max(0, constraints.maxWidth - needed);
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                primary: false,
                child: Row(
                  children: [
                    for (final MapEntry(key: channel, value: width)
                        in widths.entries)
                      SizedBox(
                        width: width + rest / widths.length,
                        child: CompanionSegment(
                          word: tracks[channel]!.name,
                          isChosen: chosen.contains(channel),
                          isToggle: areToggles,
                          padding: padding,
                          onTap: canTap?.call(channel) ?? true
                              ? () => onTap(channel)
                              : null,
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}
