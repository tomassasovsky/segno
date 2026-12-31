import 'package:daw_export/daw_export.dart';
import 'package:edit_repository/src/edit_source.dart';
import 'package:edit_repository/src/take_edit.dart';
import 'package:equatable/equatable.dart';

/// The files of a looper track: [EditTrack.heard], and its lanes. Here the pan
/// of a lane is its whole place.
typedef EditStems = ({String? heard, List<EditLane> lanes});

/// What a take is made of: its loops and tracks over time, and the files they
/// are in.
class EditTake {
  /// Creates an [EditTake].
  const new({
    required this.source,
    required this.timeline,
    required this.mix,
    required this.tracks,
    required this.inputs,
  });

  /// The take.
  final EditSource source;

  /// Its loops and tracks, and why it has no loops when it has none.
  final TakeTimeline timeline;

  /// The files of what came out of the console, one after the other in time.
  final List<String> mix;

  /// What each looper track with a stem is in, by its channel.
  final Map<int, EditStems> tracks;

  /// The files of each input as it was heard, by its id, one after the other in
  /// time.
  final Map<int, List<String>> inputs;

  /// [trim] with each end moved to where a loop begins or ends, for an edit to
  /// begin with whole columns. A loop stays when more than an eighth of it is
  /// in there. An end outside of the loops stays where it is.
  FrameRange wholeLoops(FrameRange trim) {
    int moved(int frame, {required bool isEnd}) {
      for (final TakeLoop(:start, :length) in timeline.loops) {
        final into = frame - start;
        if (into <= 0 || into >= length) continue;
        final stays = (isEnd ? into : length - into) * 8 > length;
        return stays == isEnd ? start + length : start;
      }
      return frame;
    }

    final from = moved(trim.from, isEnd: false);
    final to = moved(trim.to, isEnd: true);
    return from < to ? (from: from, to: to) : trim;
  }
}

/// The picture of a track's recording, from its first frame to its last.
class EditPicture extends Equatable {
  /// Creates an [EditPicture].
  const new({required this.framesPerPeak, required this.peaks});

  /// How many frames each of [peaks] is of.
  final int framesPerPeak;

  /// The highest sample of each stretch, 0 to 255 for full scale.
  final List<int> peaks;

  @override
  List<Object?> get props => [framesPerPeak, peaks];
}
