import 'dart:math' as math;

import 'package:edit_repository/edit_repository.dart';

import 'grid.dart';
import 'takes.dart';

/// The rate of a [gridEdit].
const gridRate = 2000;

/// The frames of a piece of a remade sound of a [gridEdit]: ten columns.
const int piece = gridRate * 20;

/// The names of the sound [name].
RemadeSound soundNamed(String name) =>
    RemadeSound(played: name, unmuted: '$name-unmuted');

/// Chains that differ by the [value] of a knob.
PedalChains chainsWith(double value) => {
  'loop:0:0': [
    EditPedal('a', values: {0: value}),
  ],
  'track:0': const [EditPedal('new-1', look: 'Spring reverb', on: true)],
};

extension RemadeChange on TakeEdit {
  /// This edit with the files in [folder].
  TakeEdit movedTo(String folder) => TakeEdit(
    source: EditSource(takeId: source.takeId, folder: folder),
    sampleRate: sampleRate,
    frames: frames,
    bars: bars,
    tracks: tracks,
    columns: columns,
  );

  /// This edit with pedals on [track] that sound as [names], the last one last.
  TakeEdit remadeAs(List<String> names, {int track = 0}) {
    var edit = this;
    for (final (index, name) in names.indexed) {
      final chains = chainsWith(index / 100);
      edit = edit
          .setPedals(track, chains)
          .nameSound(track, chains, soundNamed(name));
    }
    return edit;
  }

  /// The path of the piece [index] of the sound [name] of track 0.
  String pathOf(String name, int index) =>
      '${source.folder}/remade/track-0/$name/000$index.wav';

  /// Writes the pieces of the sound [name] of track 0 that are in [pieces], or
  /// all of them, and gives all of its samples: left and right are not alike.
  List<double> writeSound(
    String name, {
    Set<int>? pieces,
    double Function(int sample)? sample,
  }) {
    final random = math.Random(name.hashCode);
    final all = [
      for (var at = 0; at < frames * 2; at++)
        sample?.call(at) ?? (random.nextDouble() - 0.5) / 4,
    ];
    for (var index = 0; index * piece < frames; index++) {
      if (!(pieces?.contains(index) ?? true)) continue;
      writeWav(
        pathOf(name, index),
        all.sublist(
          index * piece * 2,
          math.min((index + 1) * piece, frames) * 2,
        ),
        channels: 2,
        sampleRate: sampleRate,
      );
    }
    return all;
  }

  /// Writes the wet and the dry stem of track 0, and gives the samples of both.
  ({List<double> wet, List<double> dry}) writeStems({double? sample}) {
    final random = math.Random(1);
    final lane = tracks.first.lanes.single;
    List<double> write(String name) {
      final samples = [
        for (var at = 0; at < frames; at++)
          sample ?? (random.nextDouble() - 0.5) / 4,
      ];
      writeWav('${source.folder}/$name', samples, sampleRate: sampleRate);
      return samples;
    }

    return (wet: write(lane.files.single), dry: write(lane.dry!));
  }
}
