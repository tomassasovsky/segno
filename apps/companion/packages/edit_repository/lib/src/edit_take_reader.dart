import 'dart:io';

import 'package:daw_export/daw_export.dart';
import 'package:edit_repository/src/edit_source.dart';
import 'package:edit_repository/src/edit_take.dart';
import 'package:edit_repository/src/take_edit.dart';

final _mix = RegExp(r'^master(-\d+)?\.wav$');
final _input = RegExp(r'^(live-)?input-(\d+)(-\d+)?\.wav$');

/// Reads what the take in [source] is made of. Its log can be long, so this is
/// for an isolate.
///
/// Throws: an [EditSourceException] when its files do not say.
EditTake readEditTake(EditSource source) {
  final EditSource(:folder, :takeId) = source;
  final timeline = TakeTimelineReader.read(folder);
  if (timeline == null) throw EditSourceException(takeId);
  final names = [
    for (final file in Directory(folder).listSync())
      file.path.substring(folder.length + 1),
  ]..sort();
  final pans = {
    for (final track in timeline.tracks)
      for (final lane in track.lanes) (track.channel, lane.lane): lane.pan,
  };
  final tracks = <int, EditStems>{};
  for (final TakeStems(:channel, :heard, :lanes) in TakeStemsReader.read(
    folder,
  )) {
    bool isHere(String file) => File('$folder/$file').existsSync();
    final here = [
      for (final LaneStems(:lane, :wet, :dry) in lanes)
        if (heard != null || isHere(wet))
          EditLane(files: [wet], dry: dry, pan: pans[(channel, lane)] ?? 0),
    ];
    // A take that was only got to listen to has none.
    if (here.isEmpty || heard != null && !isHere(heard)) continue;
    tracks[channel] = (heard: heard, lanes: here);
  }
  final inputs = <int, List<String>>{};
  for (final name in names) {
    if (_input.firstMatch(name) case final match?) {
      inputs.putIfAbsent(int.parse(match[2]!), () => []).add(name);
    }
  }
  return EditTake(
    source: source,
    timeline: timeline,
    mix: names.where(_mix.hasMatch).toList(),
    tracks: tracks,
    inputs: inputs,
  );
}
