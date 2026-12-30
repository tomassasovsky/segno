import 'dart:convert';
import 'dart:io';

import 'package:daw_export/daw_export.dart';
import 'package:edit_repository/src/edit_source.dart';
import 'package:edit_repository/src/edit_take.dart';
import 'package:edit_repository/src/take_edit.dart';

final _mix = RegExp(r'^master(-\d+)?\.wav$');
final _input = RegExp(r'^(live-)?input-(\d+)(-\d+)?\.wav$');
final _stem = RegExp(r'^stems/(wet|dry)/track\d+-lane\d+\.wav$');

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
  final tracks = <int, List<EditLane>>{};
  for (final (:channel, :lane, :wet, :dry) in _stemsIn(folder)) {
    // A take that was only got to listen to has none.
    if (!File('$folder/$wet').existsSync()) continue;
    tracks
        .putIfAbsent(channel, () => [])
        .add(EditLane(files: [wet], dry: dry, pan: pans[(channel, lane)] ?? 0));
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

/// The lanes that `stems/stems.json` names. Its paths come from the console, so
/// only those of a stem are taken.
Iterable<({int channel, int lane, String wet, String? dry})> _stemsIn(
  String folder,
) sync* {
  final Object? json;
  try {
    json = jsonDecode(File('$folder/stems/stems.json').readAsStringSync());
  } on FileSystemException {
    return;
  } on FormatException {
    return;
  }
  if (json case {'lanes': final List<Object?> lanes}) {
    for (final entry in lanes) {
      if (entry
          case {
                'channel': final int channel,
                'lane': final int lane,
                'wet': final String wet,
              } &&
              final Map<String, Object?> files
          when _stem.hasMatch(wet)) {
        yield (
          channel: channel,
          lane: lane,
          wet: wet,
          dry: switch (files['dry']) {
            final String dry when _stem.hasMatch(dry) => dry,
            _ => null,
          },
        );
      }
    }
  }
}
