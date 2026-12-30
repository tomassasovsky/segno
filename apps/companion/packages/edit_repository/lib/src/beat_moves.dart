import 'dart:math' as math;

import 'package:edit_repository/src/take_edit.dart';

/// How the loops of an edit are read as bars and beats. What sounds is always
/// the same.
extension BeatMoves on TakeEdit {
  /// The most bars that one time round is read as.
  static const int maxBars = 16;

  /// The fewest beats in a bar.
  static const int minBeats = 2;

  /// The most beats in a bar.
  static const int maxBeats = 12;

  /// Beats a minute as the first loop is read, or null without a loop.
  double? get bpm => switch (_round) {
    final round? => bars * beats * 60 * sampleRate / round,
    null => null,
  };

  /// The note that is one beat: an eighth in 6/8, 9/8 and 12/8.
  int get beatUnit => beats > 3 && beats % 3 == 0 ? 8 : 4;

  /// Reads one time round as [bars] of [beats], within their limits. The
  /// player has looked at them then, also when they stay.
  ///
  /// A square whose bars were changed keeps what it sounds: where the new bars
  /// do not fit the old ones, it keeps those.
  TakeEdit readAs({int? bars, int? beats}) {
    final count = (bars ?? this.bars).clamp(1, maxBars);
    return copyWith(
      bars: count,
      beats: (beats ?? this.beats).clamp(minBeats, maxBeats),
      beatChecked: true,
      columns: [
        for (final column in columns)
          column.copyWith(
            cells: [
              for (final cell in column.cells)
                switch (cell.barMap) {
                  final map? when count % map.length == 0 => cell.withBars(
                    _split(map, count ~/ map.length),
                  ),
                  _ => cell,
                },
            ],
          ),
      ],
    );
  }

  /// Reads one time round so that a beat is about as long as [beat], which the
  /// player tapped along.
  TakeEdit readAsTapped(Duration beat) {
    final round = _round;
    if (round == null) return this;
    final inRound =
        (round *
                Duration.microsecondsPerSecond /
                sampleRate /
                beat.inMicroseconds)
            .round()
            .clamp(2, 64);
    final inBar = [beats, 4, 3, 5, 7, 2].firstWhere(
      (beats) => inRound % beats == 0 && inRound ~/ beats <= maxBars,
      orElse: () => beats,
    );
    return readAs(bars: math.max(1, (inRound / inBar).round()), beats: inBar);
  }

  /// The frames of the first time round, or null without one.
  int? get _round =>
      columns.map((column) => column.roundLength).nonNulls.firstOrNull;
}

/// [map] with each of its bars as [parts] bars.
List<int> _split(List<int> map, int parts) => [
  for (final bar in map)
    for (var part = 0; part < parts; part++)
      if (bar == EditCell.silentBar) bar else bar * parts + part,
];
