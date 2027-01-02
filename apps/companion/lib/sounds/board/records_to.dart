import 'package:companion/l10n/l10n.dart';
import 'package:companion/pedals/board/board_speaker.dart';
import 'package:companion/sounds/cubit/sounds_cubit.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

/// The tracks, by their numbers. Those that the chosen input records to have
/// its [color].
class const RecordsTo({required final Color color, super.key})
    extends StatelessWidget {
  static const int _across = 4;

  /// What a finger needs. What shows is a little smaller.
  static const double _square = 44;
  static const double _top = 10;
  static const double _inside = 7;

  /// The height it takes for that many [tracks].
  static double heightOf(BuildContext context, {required int tracks}) =>
      _top +
      _inside * 2 +
      SpeakerSizes.lineOf(context, context.type.caption) +
      (tracks / _across).ceil() * _square;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(top: _top),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: const Color(0x14FFFFFF)),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: _inside),
          child: BlocBuilder<SoundsCubit, SoundsState>(
            buildWhen: (previous, current) =>
                previous.spot != current.spot ||
                !mapEquals(previous.tracks, current.tracks),
            builder: (context, state) => Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: Center(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Text(
                        context.l10n.soundsRecordsTo,
                        style: context.type.caption.copyWith(color: colors.sub),
                      ),
                    ),
                  ),
                ),
                Wrap(
                  children: [
                    for (final MapEntry(key: channel, value: track)
                        in state.tracks.entries)
                      _TrackNumber(
                        number: channel + 1,
                        name: track.name,
                        color: color,
                        isOn: track.inputs.contains(state.spot?.index),
                        onTap: () {
                          if (state.spot case final input?) {
                            context.read<SoundsCubit>().switchRecords(
                              input: input.index,
                              channel: channel,
                            );
                          }
                        },
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class const _TrackNumber({
  required final int number,
  required final String name,
  required final Color color,
  required final bool isOn,
  required final VoidCallback onTap,
}) extends StatelessWidget {
  @override
  Widget build(BuildContext context) => SizedBox.square(
    dimension: RecordsTo._square,
    child: CompanionTap(
      onTap: onTap,
      label: context.l10n.soundsRecordsToTrack(name),
      toggled: isOn,
      radius: 8,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3, vertical: 2),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: isOn ? color : context.colors.raised,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Center(
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                '$number',
                style: context.type.button.copyWith(
                  color: isOn ? context.colors.onInk : context.colors.sub,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
