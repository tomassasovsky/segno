import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:edit_repository/edit_repository.dart';
import 'package:take_player_client/take_player_client.dart';
import 'package:take_player_client/testing.dart';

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

/// A player of the files that are there. It remembers every voice, also those
/// of files that were closed since.
class DiskPlayer extends FakeTakePlayer {
  final List<({PlayerSource source, VoicePlan plan})> planned = [];
  final List<Duration> changes = [];

  /// The files whose voices were not over when they were closed.
  final List<String> closedEarly = [];

  /// The files that open when they are completed.
  final Map<String, Completer<void>> waits = {};

  // As with the real one, a file takes a moment to close, and does not open in
  // that.
  final Set<String> _closing = {};
  Duration _now = Duration.zero;

  /// Lets the clock run from [from] to [to] as a screen draws, with time for
  /// files to open.
  Future<void> run(int from, int to) async {
    for (var frame = from; frame <= to; frame += gridRate ~/ 60) {
      moveTo(timeOf(frame));
      await Future<void>.delayed(Duration.zero);
    }
  }

  @override
  void moveTo(Duration position) {
    _now = position;
    super.moveTo(position);
  }

  @override
  Future<PlayerSource> load(String path) async {
    await waits[path]?.future;
    if (_closing.contains(path) ||
        !File(path).existsSync() ||
        File(path).lengthSync() < 44) {
      throw TakePlayerException(path);
    }
    open.add(path);
    return PlayerSource(path: path, length: timeOf(Wav.recorded(path).frames));
  }

  @override
  void schedule(PlayerSource source, VoicePlan plan) {
    super.schedule(source, plan);
    // One of a closed file is not heard.
    if (open.contains(source.path)) planned.add((source: source, plan: plan));
  }

  @override
  void endAt(Duration at) {
    super.endAt(at);
    changes.add(at);
    planned.removeWhere((voice) => voice.plan.at >= at);
  }

  @override
  Future<void> close(PlayerSource source) async {
    for (final voice in planned.where((voice) => voice.source == source)) {
      final VoicePlan(:at, :length) = voice.plan;
      final change = changes.where((change) => change > at).firstOrNull;
      final end = at + length;
      final over = change == null ? end : change + timeOf(gridRate ~/ 50);
      if (_now < end && _now < over) closedEarly.add(source.path);
    }
    _closing.add(source.path);
    await super.close(source);
    await Future<void>.delayed(Duration.zero);
    _closing.remove(source.path);
  }

  /// The first [length] frames of what was heard, left and right in turn.
  List<double> heard(int length) =>
      heardOf(planned, length: length, changes: changes);
}

Duration timeOf(int frame) =>
    Duration(microseconds: frame * Duration.microsecondsPerSecond ~/ gridRate);

int frameOf(Duration time) =>
    (time.inMicroseconds * gridRate / Duration.microsecondsPerSecond).round();

/// The first [length] frames of what [voices] sound together, left and right in
/// turn. At each of [changes] those before it fade in 20 ms.
List<double> heardOf(
  Iterable<({PlayerSource source, VoicePlan plan})> voices, {
  required int length,
  List<Duration> changes = const [],
}) {
  const fade = gridRate ~/ 50;
  final files = <String, Wav>{};
  final heard = List<double>.filled(length * 2, 0);
  for (final (:source, :plan) in voices) {
    final Wav(:channels, :samples) = files[source.path] ??= Wav.recorded(
      source.path,
    );
    final far = math.cos(plan.pan.abs() * math.pi / 2);
    final run = EditRun(
      at: frameOf(plan.at),
      from: frameOf(plan.from),
      length: frameOf(plan.length),
      levels: [
        for (final level in plan.levels)
          (at: frameOf(level.at), gain: level.gain),
      ],
    );
    final change = changes.where((at) => at > plan.at).firstOrNull;
    final end = change == null ? length + fade : frameOf(change);
    for (var frame = 0; frame < run.length; frame++) {
      final at = run.at + frame;
      if (at >= length || at >= end + fade) break;
      final gain = run.gainAt(frame) * (at < end ? 1 : 1 - (at - end) / fade);
      final sample = (run.from + frame) * channels;
      heard[at * 2] += samples[sample] * gain * (plan.pan > 0 ? far : 1);
      heard[at * 2 + 1] +=
          samples[sample + channels - 1] * gain * (plan.pan < 0 ? far : 1);
    }
  }
  return heard;
}
