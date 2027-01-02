import 'package:companion/edit/edit_places.dart';
import 'package:companion/edit/edit_text.dart';
import 'package:companion/edit/grid/track_rows.dart' show trackColor;
import 'package:companion/l10n/l10n.dart';
import 'package:companion/takes/cubit/balance_cubit.dart';
import 'package:companion/takes/cubit/edited_cubit.dart';
import 'package:companion/takes/edited_loudness.dart';
import 'package:companion/takes/view/seek_wave.dart';
import 'package:companion_ui/companion_ui.dart';
import 'package:edit_repository/edit_repository.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

/// The edit of a take: its tracks on top of each other, as they sound now, and
/// what is heard on it.
class const EditedWave({required final TakeEdit edit, super.key})
    extends StatefulWidget {
  @override
  State<EditedWave> createState() => _EditedWaveState();
}

class _EditedWaveState extends State<EditedWave> {
  late final ValueNotifier<double?> _heard = ValueNotifier(
    _lineOf(context.read<EditedCubit>().state),
  );

  Duration get _length => widget.edit.timeOf(widget.edit.length);

  double? _lineOf(EditedState state) =>
      state.isPlaying || state.position > Duration.zero
      ? widget.edit.placeOf(state.position)
      : null;

  @override
  void dispose() {
    _heard.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final edit = widget.edit;
    final cubit = context.read<EditedCubit>();
    final seconds = context.select<EditedCubit, int>(
      (cubit) => cubit.state.position.inSeconds,
    );
    return BlocListener<EditedCubit, EditedState>(
      listener: (context, state) => _heard.value = _lineOf(state),
      child: SeekWave(
        heard: _heard,
        place: edit.placeOf(Duration(seconds: seconds)),
        textAt: (place) => context.l10n.takesPosition(
          framesText(edit, (place * edit.length).round()),
          framesText(edit, edit.length),
        ),
        onSeek: (place) => cubit.play(from: _length * place),
        child: _Picture(edit: edit),
      ),
    );
  }
}

class const _Picture({required final TakeEdit edit}) extends StatelessWidget {
  /// About as wide as a bar of the picture.
  static const double _step = 1 / 400;

  @override
  Widget build(BuildContext context) {
    final pictures = context.select<BalanceCubit, List<Uint8List>?>(
      (cubit) => cubit.state.pictures,
    );
    final dry = context.select<EditedCubit, Map<int, EditPicture>>(
      (cubit) => cubit.state.dry,
    );
    if (pictures == null || pictures.length != edit.tracks.length) {
      return const SizedBox.shrink();
    }
    final sound = EditedLoudness(edit: edit, pictures: pictures, dry: dry);
    final tracks = [
      for (var track = 0; track < edit.tracks.length; track++)
        if (isHeard(edit, track))
          (track: track, color: trackColor(context, edit, track)),
    ];
    return StackedWave(
      version: (edit, pictures, dry),
      cuts: [
        for (final part in edit.parts.skip(1))
          edit.startOf(part.from) / edit.length,
      ],
      sharesAt: (at) => [
        for (final (:track, :color) in tracks)
          (
            color: color,
            loudness:
                sound.of(track, at, step: _step) * edit.tracks[track].level,
          ),
      ],
    );
  }
}
