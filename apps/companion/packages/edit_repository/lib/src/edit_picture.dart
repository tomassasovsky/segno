import 'dart:math' as math;
import 'dart:typed_data';

import 'package:edit_repository/src/edit_source.dart';
import 'package:edit_repository/src/edit_take.dart';
import 'package:edit_repository/src/recording.dart';
import 'package:edit_repository/src/remade_sound.dart';
import 'package:edit_repository/src/take_edit.dart';

/// The picture of the recording of the track at [track] of [edit], or of its
/// [dry] stems: a hundred peaks a second. It reads all of it, so this is for an
/// isolate. A track with changed pedals is drawn from the last sound of them
/// that is whole.
///
/// Throws: an [EditSourceException] when a file it needs is not there.
EditPicture drawEditPicture(TakeEdit edit, int track, {required bool dry}) {
  final lanes = <Recording>[];
  try {
    final EditTrack(:wet, lanes: all) = edit.tracks[track];
    if (lastWholeSound(edit, track, dry: dry) case EditLane(:final files)?) {
      lanes.add(Recording.open(edit, files));
    } else {
      for (final EditLane(:files, dry: stem) in dry ? all : wet) {
        if (dry && stem == null) throw EditSourceException(edit.source.takeId);
        lanes.add(Recording.open(edit, dry ? [stem!] : files));
      }
    }
    final framesPerPeak = edit.sampleRate ~/ 100;
    final peaks = Uint8List((edit.frames / framesPerPeak).ceil());
    final left = Float64List(framesPerPeak * _peaksAtOnce);
    final right = Float64List(left.length);
    final laneLeft = Float64List(left.length);
    final laneRight = Float64List(left.length);
    for (var at = 0; at < peaks.length; at += _peaksAtOnce) {
      left.fillRange(0, left.length, 0);
      right.fillRange(0, right.length, 0);
      for (final lane in lanes) {
        lane.read(at * framesPerPeak, left.length, laneLeft, laneRight);
        for (var frame = 0; frame < left.length; frame++) {
          left[frame] += laneLeft[frame];
          right[frame] += laneRight[frame];
        }
      }
      for (var frame = 0; frame < left.length; frame++) {
        final peak = at + frame ~/ framesPerPeak;
        if (peak == peaks.length) break;
        final sample = math.max(left[frame].abs(), right[frame].abs());
        final height = math.min(255, (sample * 255).round());
        if (height > peaks[peak]) peaks[peak] = height;
      }
    }
    return EditPicture(framesPerPeak: framesPerPeak, peaks: peaks);
  } finally {
    for (final lane in lanes) {
      lane.close();
    }
  }
}

const int _peaksAtOnce = 64;
