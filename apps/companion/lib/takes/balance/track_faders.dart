import 'dart:math' as math;

import 'package:audio_values/audio_values.dart';
import 'package:companion/common/level_text.dart';
import 'package:companion/edit/grid/track_rows.dart' show trackColor;
import 'package:companion/l10n/l10n.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:material_ui/material_ui.dart';

/// How loud each track is. Upright beside each other on a wide screen, in more
/// rows when there are many. On a phone they lie under each other.
class const TrackFaders({
  required final TakeEdit edit,

  /// The gain of each track.
  required final List<double> gains,

  /// Makes the track at `track` as loud as `gain` says.
  required final void Function(int track, double gain) onChanged,

  /// What is heard of each track. Empty while nothing is.
  final List<LoopSound> sounds = const [],

  /// The finger is lifted.
  final VoidCallback? onEnd,
  super.key,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final scale = context.scale;
    final count = edit.tracks.length;
    final faders = [
      for (var track = 0; track < count; track++)
        _Fader(
          edit: edit,
          track: track,
          gain: gains[track],
          sound: sounds.elementAtOrNull(track),
          axis: context.isWide ? Axis.vertical : Axis.horizontal,
          onChanged: (gain) => onChanged(track, gain),
          onEnd: onEnd,
        ),
    ];
    if (!context.isWide) {
      return Column(
        spacing: scale(6),
        children: [
          for (final (track, fader) in faders.indexed)
            _LyingFader(name: edit.tracks[track].name, fader: fader),
        ],
      );
    }
    final gap = scale(10);
    return LayoutBuilder(
      builder: (context, constraints) {
        final most = math.max(
          1,
          (constraints.maxWidth + gap) ~/ (scale(72) + gap),
        );
        final rows = (count / most).ceil();
        final columns = (count / rows).ceil();
        return Column(
          spacing: gap,
          children: [
            for (var row = 0; row < rows; row++)
              Row(
                spacing: gap,
                children: [
                  for (var column = 0; column < columns; column++)
                    Expanded(
                      child: switch (row * columns + column) {
                        final track when track < count => _UprightFader(
                          name: edit.tracks[track].name,
                          fader: faders[track],
                        ),
                        _ => const SizedBox.shrink(),
                      },
                    ),
                ],
              ),
          ],
        );
      },
    );
  }
}

class const _UprightFader({
  required final String name,
  required final Widget fader,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Column(
    spacing: context.scale(8),
    children: [
      SizedBox(
        height: (MediaQuery.heightOf(context) * .272).clamp(160, 300),
        child: fader,
      ),
      _Name(name),
    ],
  );
}

class const _LyingFader({
  required final String name,
  required final Widget fader,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Row(
    spacing: context.scale(8),
    children: [
      SizedBox(
        // Room for the same names in bigger letters.
        width: MediaQuery.textScalerOf(context).scale(context.scale(70)),
        child: _Name(name),
      ),
      Expanded(
        child: SizedBox(
          height: LevelFader.lyingHeightOf(context),
          child: fader,
        ),
      ),
    ],
  );
}

/// The fader says it to a screen reader.
class const _Name(final String name) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Text(
      name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: context.type.button.copyWith(color: context.colors.label),
    ),
  );
}

class const _Fader({
  required final TakeEdit edit,
  required final int track,
  required final double gain,
  required final LoopSound? sound,
  required final Axis axis,
  required final ValueChanged<double> onChanged,
  required final VoidCallback? onEnd,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return LevelFader(
      axis: axis,
      label: l10n.levelOf(edit.tracks[track].name),
      text: levelText(l10n, gain),
      number: levelNumber(l10n, gain),
      textAt: (value) => levelText(l10n, mixerGainAt(value)),
      value: mixerTravelFor(gain),
      color: trackColor(context, edit, track),
      muted: !isHeard(edit, track),
      loop: sound,
      resetValue: _asPlayed,
      onChanged: (value) =>
          // On the way back through the decibels 1 is not quite 1 any more.
          onChanged(value == _asPlayed ? 1 : mixerGainAt(value)),
      onEnd: onEnd,
    );
  }

  static final double _asPlayed = mixerTravelFor(1);
}
