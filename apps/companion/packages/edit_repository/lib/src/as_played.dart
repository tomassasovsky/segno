import 'dart:math' as math;

import 'package:daw_export/daw_export.dart';
import 'package:edit_repository/src/edit_take.dart';
import 'package:edit_repository/src/take_edit.dart';

/// [take] as it was played, laid out in columns by tracks: what an edit begins
/// with, and what is sent of a take that was balanced.
///
/// Only [trim] of it is in it. Each looper track is as loud as [trackGains]
/// says, by its channel, and each input as [inputGains] says, by its id.
///
/// A new part starts each time a loop comes in or goes out, and the same loops
/// have the same letter. A looper track that never played has no row.
TakeEdit asPlayed(
  EditTake take, {
  FrameRange? trim,
  Map<int, double> trackGains = const {},
  Map<int, double> inputGains = const {},
}) {
  final TakeTimeline(:loops, :frames, :sampleRate, :inputs) = take.timeline;
  final logged = {
    for (final track in take.timeline.tracks) track.channel: track,
  };
  final looped = [
    for (final channel in take.tracks.keys.toList()..sort())
      // Without loops the log may not tell, and the stems do.
      if (loops.isEmpty || (logged[channel]?.playing.isNotEmpty ?? false))
        channel,
  ];
  final spans = _spansOf(take.timeline, trim ?? (from: 0, to: frames));
  final cells = [
    for (final channel in looped)
      if (loops.isEmpty)
        [for (final span in spans) EditCell(on: true, from: span.start)]
      else
        _cellsOf(logged[channel]!, spans, sampleRate: sampleRate),
  ];
  final live = [
    for (final input in inputs)
      if (take.inputs[input.input] case final files?) (input, files),
  ];
  final first = loops.where((loop) => loop.bars != null).firstOrNull;
  final (:bars, :beats) = first == null
      ? _guessOf(take.timeline)
      : (bars: first.bars!, beats: first.num);
  return TakeEdit(
    source: take.source,
    sampleRate: sampleRate,
    frames: frames,
    tracks: [
      for (final channel in looped)
        _trackOf(
          channel,
          logged[channel],
          take.tracks[channel]!,
          level: trackGains[channel] ?? 1,
        ),
      for (final (input, files) in live)
        EditTrack(
          name: input.name,
          input: input.hasPedals ? input.input : null,
          lanes: [EditLane(files: files)],
          level: inputGains[input.input] ?? 1,
        ),
    ],
    columns: _columnsOf(
      spans,
      cells,
      live: live.length,
      isNamed: loops.isNotEmpty,
    ),
    bars: bars,
    beats: beats,
    beatChecked: first != null,
  );
}

/// Only [trim] of what came out of the console for [take], as one track: what
/// is sent of a take that nobody balanced. It needs no stems, and has what no
/// stem has, such as a backing track.
TakeEdit mixOf(EditTake take, {FrameRange? trim}) {
  final TakeTimeline(:frames, :sampleRate) = take.timeline;
  final (:from, :to) = trim ?? (from: 0, to: frames);
  return TakeEdit(
    source: take.source,
    sampleRate: sampleRate,
    frames: frames,
    tracks: [
      EditTrack(
        name: '',
        lanes: [EditLane(files: take.mix)],
      ),
    ],
    columns: [
      EditColumn(
        part: 0,
        name: '',
        start: from,
        length: to - from,
        cells: [EditCell(on: true, from: from)],
      ),
    ],
  );
}

/// The place of a column in the take. Without a round it is outside of the
/// loops.
typedef _Span = ({int start, int length, int? round});

/// The loops of [timeline] and what is between them, in [trim].
List<_Span> _spansOf(TakeTimeline timeline, FrameRange trim) {
  final spans = <_Span>[];
  // What is shorter than a tenth of a second belongs to the loop before it.
  final shortest = timeline.sampleRate ~/ 10;
  var at = 0;
  void reach(int frame) {
    if (frame <= at) return;
    if (spans.isNotEmpty && frame - at < shortest) {
      final last = spans.removeLast();
      spans.add((
        start: last.start,
        length: frame - last.start,
        round: last.round,
      ));
    } else {
      spans.add((start: at, length: frame - at, round: null));
    }
    at = frame;
  }

  for (final loop in timeline.loops) {
    reach(loop.start);
    spans.add((start: loop.start, length: loop.length, round: loop.fullLength));
    at = loop.start + loop.length;
  }
  reach(timeline.frames);

  return [
    for (final (:start, :length, :round) in spans)
      if ((math.max(start, trim.from), math.min(start + length, trim.to))
          case (final from, final to) when from < to)
        // Without its start its bars are nowhere.
        (start: from, length: to - from, round: from == start ? round : null),
  ];
}

/// What [track] plays in each of [spans].
List<EditCell> _cellsOf(
  TakeTrack track,
  List<_Span> spans, {
  required int sampleRate,
}) {
  // A press can be logged some frames beside the top of the loop.
  final slack = sampleRate ~/ 50;
  final heard = [
    for (final span in spans) _framesIn(track.sounding, span) > slack,
  ];
  final played = [
    for (final span in spans) _framesIn(track.playing, span) > slack,
  ];
  return [
    for (final (index, span) in spans.indexed)
      if (heard[index])
        EditCell(on: true, from: span.start)
      else if (played[index])
        EditCell(on: false, from: span.start, dry: true, ringing: true)
      else if (_nearest(spans, index, heard) case final source?)
        EditCell(on: false, from: spans[source].start, ringing: true)
      else
        EditCell(
          on: false,
          from: spans[_nearest(spans, index, played) ?? index].start,
          dry: true,
          ringing: true,
        ),
  ];
}

int _framesIn(List<FrameRange> ranges, _Span span) => ranges.fold(
  0,
  (sum, range) =>
      sum +
      math.max(
        0,
        math.min(range.to, span.start + span.length) -
            math.max(range.from, span.start),
      ),
);

/// The one of [spans] that is the closest to [index] and in [those], the one
/// before first. One that is long enough to fill it is better than a closer
/// one that is not.
int? _nearest(List<_Span> spans, int index, List<bool> those) {
  int? short;
  for (var far = 1; far < spans.length; far++) {
    for (final other in [index - far, index + far]) {
      if (other < 0 || other >= spans.length || !those[other]) continue;
      if (spans[other].length >= spans[index].length) return other;
      short ??= other;
    }
  }
  return short;
}

EditTrack _trackOf(
  int channel,
  TakeTrack? track,
  EditStems stems, {
  required double level,
}) {
  final (:heard, :lanes) = stems;
  // The track is where its first lane is, and the others are beside it. What
  // was heard of all of them together has their places in it.
  final pan = heard == null ? lanes.first.pan : 0.0;
  return EditTrack(
    name: track?.name ?? 'Track ${channel + 1}',
    heard: heard,
    lanes: [
      for (final lane in lanes)
        EditLane(files: lane.files, dry: lane.dry, pan: lane.pan - pan),
    ],
    channel: channel,
    level: level,
    pan: pan,
    // The console leaves out the place that they all have.
    remadePan: (track?.pan ?? 0) - pan,
  );
}

/// The columns of [spans], with the [cells] of each looper track and of as many
/// [live] ones. Without loops the only one is no part, and has no name.
List<EditColumn> _columnsOf(
  List<_Span> spans,
  List<List<EditCell>> cells, {
  required int live,
  required bool isNamed,
}) {
  final letters = <String, String>{};
  final columns = <EditColumn>[];
  var part = 0;
  for (final (index, span) in spans.indexed) {
    final those = [for (final track in cells) track[index]];
    final sounding = [
      for (final (track, cell) in those.indexed)
        if (cell.on) track,
    ].join(',');
    final name = !isNamed || span.round == null && sounding.isEmpty
        ? ''
        : letters.putIfAbsent(sounding, () => _letter(letters.length));
    if (columns.isNotEmpty && columns.last.name != name) part++;
    columns.add(
      EditColumn(
        part: part,
        name: name,
        start: span.start,
        length: span.length,
        roundLength: span.round,
        cells: [
          ...those,
          for (var track = 0; track < live; track++)
            EditCell(on: true, from: span.start),
        ],
      ),
    );
  }
  return columns;
}

/// A to Z, then AA, AB and so on.
String _letter(int index) =>
    (index < 26 ? '' : _letter(index ~/ 26 - 1)) +
    String.fromCharCode(0x41 + index % 26);

/// Bars of four beats, as many as make the first loop at least 70 beats a
/// minute, for a take without a tempo.
({int bars, int beats}) _guessOf(TakeTimeline timeline) {
  const beats = 4;
  var bars = 1;
  if (timeline.loops.firstOrNull case final loop?) {
    final seconds = loop.fullLength / timeline.sampleRate;
    while (bars < 16 && bars * beats * 60 / seconds < 70) {
      bars *= 2;
    }
  }
  return (bars: bars, beats: beats);
}
