import 'dart:math' as math;

import 'package:companion/edit/edit_places.dart';
import 'package:companion/edit/edit_text.dart';
import 'package:companion/edit/grid/edit_wave.dart';
import 'package:companion/edit/grid/track_rows.dart' show trackColor;
import 'package:companion/l10n/l10n.dart';
import 'package:companion/takes/cubit/balance_cubit.dart';
import 'package:companion/takes/cubit/edited_cubit.dart';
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

  double _placeOf(Duration position) =>
      (position.inMicroseconds / _length.inMicroseconds).clamp(0, 1);

  double? _lineOf(EditedState state) =>
      state.isPlaying || state.position > Duration.zero
      ? _placeOf(state.position)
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
        place: _placeOf(Duration(seconds: seconds)),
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
    final tracks = [
      for (final (track, peaks) in pictures.indexed)
        if (isHeard(edit, track))
          (
            track: track,
            color: trackColor(context, edit, track),
            wet: _Drawn(
              EditPicture(
                framesPerPeak: math.max(1, edit.frames ~/ peaks.length),
                peaks: peaks,
              ),
            ),
            dry: switch (dry[track]) {
              final picture? => _Drawn(picture),
              null => null,
            },
          ),
    ];
    return StackedWave(
      version: (edit, pictures, dry),
      cuts: [
        for (final part in edit.parts.skip(1))
          edit.startOf(part.from) / edit.length,
      ],
      sharesAt: (at) {
        final place = edit.columnAt((at * edit.length).floor());
        final column = math.min(place.floor(), edit.columns.length - 1);
        final from = place - column;
        final to = from + _step * edit.length / edit.columns[column].length;
        return [
          for (final (:track, :color, :wet, dry: other) in tracks)
            (
              color: color,
              loudness: switch (edit.columns[column].cells[track].dry
                  ? other
                  : wet) {
                final _Drawn drawn =>
                  EditWave.of(edit, (
                        column: column,
                        track: track,
                      ), drawn.picture).loudnessIn(from, to) *
                      drawn.loudest *
                      edit.tracks[track].level,
                null => 0.0,
              },
            ),
        ];
      },
    );
  }
}

/// A picture, and how loud its loudest place is, 0 to 1: beside each other the
/// quiet tracks stay quiet.
class _Drawn {
  new(EditPicture picture)
    : picture = TrackPicture(picture),
      loudest = picture.peaks.fold(1, math.max) / 255;

  final TrackPicture picture;
  final double loudest;
}
