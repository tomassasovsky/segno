import 'dart:math' as math;

import 'package:daw_export/daw_export.dart';
import 'package:edit_repository/src/edit_bars.dart';
import 'package:edit_repository/src/edit_run.dart';
import 'package:edit_repository/src/take_edit.dart';

/// What the track at [track] of [edit] sounds, in order, before its own level,
/// mute and timing. All its lanes do the same.
///
/// A track that nobody changed is one run, so nothing of it is ever cut.
List<EditRun> runsOf(TakeEdit edit, int track) {
  final runs = <_Run>[];
  final join = _joinOf(edit);
  _Run? open;
  _Run start(int at, int from, {bool dry = false}) {
    final run = _Run(at: at, from: from, dry: dry, join: join);
    runs.add(run);
    return run;
  }

  var at = 0;
  for (final (index, column) in edit.columns.indexed) {
    final cell = column.cells[track];
    if (cell.on) {
      for (final (at: piece, :from, :length) in _pieces(column, cell)) {
        if (from == null) {
          open = null;
          continue;
        }
        if (open == null || open.next != from || open.dry != cell.dry) {
          open = start(at + piece, from, dry: cell.dry);
        }
        open.add(
          length,
          from: _levelOf(cell, piece / column.length),
          to: _levelOf(cell, (piece + length) / column.length),
        );
      }
    } else if (cell.ringing && index == 0) {
      open = start(at, column.start)..add(column.length, from: 1, to: 1);
    } else if (cell.ringing && open?.next == column.start && !open!.dry) {
      open.add(column.length, from: open.gain, to: open.gain);
    } else {
      open = null;
    }
    at += column.length;
  }
  return [for (final run in runs) run.done()];
}

/// What is heard of the track at [track] of [edit] in the frames [within] of
/// the song: its runs with its level and its timing, and with a short fade
/// wherever a sound is cut.
///
/// Where one run follows another the old one fades while the new one rises. At
/// the end of [within] an old one does so only when something [follows], and
/// else in the last frames before it. What sounded before [within] rises over
/// [rise] frames, and as fast as any other without it.
List<EditRun> soundsOf(
  TakeEdit edit,
  int track, {
  required FrameRange within,
  bool follows = false,
  int? rise,
}) {
  final EditTrack(:level, :late) = edit.tracks[track];
  if (!isHeard(edit, track) || level == 0) return const [];
  final join = _joinOf(edit);
  final sounds = <EditRun>[];
  for (final run in runsOf(edit, track)) {
    final at = run.at + late;
    final start = math.max(0, within.from - at);
    // Nothing is recorded after the last frame.
    final last = math.min(run.length, edit.frames - run.from);
    final end = math.min(last, within.to - at);
    if (end <= start) continue;

    final heard = run.cut(start, end);
    final length = heard.length;
    final up = switch (heard.from) {
      0 => 0,
      _ => math.min(length, start > 0 ? rise ?? join : join),
    };
    final left = edit.frames - heard.from - length;
    final after = math.min(
      left,
      follows ? join : math.min(join, within.to - at - end),
    );
    final down = left == 0 || after > 0 ? 0 : math.min(join, length - up);
    sounds.add(
      EditRun(
        at: heard.at + late,
        from: heard.from,
        length: length + after,
        dry: run.dry,
        levels: [
          (at: 0, gain: up > 0 ? 0 : heard.levels.first.gain * level),
          if (up > 0) (at: up, gain: heard.gainAt(up) * level),
          for (final (:at, :gain) in heard.levels.skip(1))
            if (at > up && at < length - down) (at: at, gain: gain * level),
          if (down > 0 || after > 0)
            (at: length - down, gain: heard.gainAt(length - down) * level)
          else if (heard.levels.last.at == length && length > up)
            (at: length, gain: heard.levels.last.gain * level),
          if (down > 0 || after > 0) (at: length + after, gain: 0),
        ],
      ),
    );
  }
  return sounds;
}

/// Whether the track at [track] of [edit] is heard: it is not muted, and it is
/// alone or no track is.
bool isHeard(TakeEdit edit, int track) {
  final EditTrack(:muted, :alone) = edit.tracks[track];
  return !muted && (alone || !edit.tracks.any((track) => track.alone));
}

/// 5 ms: long enough not to click, and too short to hear.
int _joinOf(TakeEdit edit) => edit.sampleRate ~/ 200;

double _levelOf(EditCell cell, double part) =>
    cell.gain * (cell.fadeFrom + (cell.fadeTo - cell.fadeFrom) * part);

/// The stretches of [column] in which [cell] sounds other bars, and where in
/// its recording each is, or null for silence.
Iterable<({int at, int? from, int length})> _pieces(
  EditColumn column,
  EditCell cell,
) sync* {
  final map = cell.barMap;
  if (map == null || column.roundLength == null) {
    yield (at: 0, from: cell.from, length: column.length);
    return;
  }
  for (final (bar, (:from, :to)) in column.barsOf(map.length).indexed) {
    final source = map[bar];
    yield (
      at: from,
      from: source == EditCell.silentBar
          ? null
          : cell.from + column.barStart(source, count: map.length),
      length: to - from,
    );
  }
}

/// An [EditRun] while it grows.
class _Run {
  new({
    required this.at,
    required this.from,
    required this.dry,
    required this.join,
  });

  final int at;
  final int from;
  final bool dry;

  /// How long it takes from one level to another where they do not meet.
  final int join;

  final List<EditLevel> _levels = [];
  int _length = 0;

  /// The frame of the recording that would go on without a cut.
  int get next => from + _length;

  /// How loud it ends.
  double get gain => _levels.last.gain;

  /// Goes on for [length] frames, with a level that goes [from] one [to]
  /// another.
  void add(int length, {required double from, required double to}) {
    if (_levels.isEmpty) {
      _levels.add((at: 0, gain: from));
    } else if (gain != from) {
      final step = math.min(join, length);
      _levels.add((
        at: _length + step,
        gain: from + (to - from) * step / length,
      ));
    }
    _length += length;
    if (_levels.last.at < _length) _levels.add((at: _length, gain: to));
  }

  EditRun done() => EditRun(
    at: at,
    from: from,
    length: _length,
    dry: dry,
    // Without those in the middle or at the end of one level.
    levels: [
      for (final (index, level) in _levels.indexed)
        if (index == 0 ||
            level.gain != _levels[index - 1].gain ||
            index < _levels.length - 1 && level.gain != _levels[index + 1].gain)
          level,
    ],
  );
}
