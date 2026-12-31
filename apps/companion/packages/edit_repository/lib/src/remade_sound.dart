import 'dart:io';
import 'dart:math' as math;

import 'package:edit_repository/src/edit_run.dart';
import 'package:edit_repository/src/edit_sound.dart';
import 'package:edit_repository/src/missing_sound.dart';
import 'package:edit_repository/src/take_edit.dart';
import 'package:equatable/equatable.dart';

/// What the sounds of changed pedals are to an edit.
extension RemadeSounds on TakeEdit {
  /// How long a piece of a remade sound is. The last one is shorter.
  static const Duration pieceLength = Duration(seconds: 20);

  /// The frames of [pieceLength].
  int get pieceFrames => sampleRate * pieceLength.inSeconds;

  /// How many pieces a whole sound has.
  int get pieceCount => (frames / pieceFrames).ceil();

  /// Whether the track at [track] needs its remade sound without the mutes too:
  /// a square sounds that was muted in the take.
  bool needsUnmuted(int track) =>
      tracks[track].pedals != null && soundsDry(this, track);
}

/// Whether a square of the track at [track] of [edit] sounds that was muted in
/// the take.
bool soundsDry(TakeEdit edit, int track) => edit.columns.any((column) {
  final cell = column.cells[track];
  return cell.on && cell.dry;
});

/// The folder of the remade sounds of a take, in that of the take.
const String remadeFolder = 'remade';

/// The names of what the track at [track] of [edit] sounds like and sounded
/// like before, the last one first: with [dry] those without its mutes.
Iterable<String> _namesOf(TakeEdit edit, int track, {required bool dry}) => [
  if (edit.tracks[track].pedals case final pedals?)
    for (final sound in pedals.sounded)
      if (dry) sound.unmuted else sound.played,
];

final _piece = RegExp(r'^(\d{4})\.wav$');

// A name becomes part of a path, and comes from a console.
final _safe = RegExp(r'^[A-Za-z0-9_-]+$');

String _folderOf(TakeEdit edit, int track, String name) =>
    '$remadeFolder/${edit.tracks[track].place!.replaceAll(':', '-')}/$name';

String _pathOf(TakeEdit edit, int track, String name, int piece) =>
    '${_folderOf(edit, track, name)}/${'$piece'.padLeft(4, '0')}.wav';

/// The pieces of the sound [name] that are here, without those in [broken].
Set<int> _piecesOf(
  TakeEdit edit,
  int track,
  String name, {
  Set<String> broken = const {},
}) {
  if (!_safe.hasMatch(name)) return const {};
  final folder = '${edit.source.folder}/${_folderOf(edit, track, name)}';
  final List<FileSystemEntity> files;
  try {
    files = Directory(folder).listSync();
  } on FileSystemException {
    // Nothing of it came yet.
    return const {};
  }
  return {
    for (final file in files)
      if (_piece.firstMatch(file.path.substring(folder.length + 1))
          case final match? when !broken.contains(file.path))
        if (int.parse(match[1]!) case final piece when piece < edit.pieceCount)
          piece,
  };
}

/// All of the sound [name] as one lane, whether it is here or not.
EditLane _laneOf(TakeEdit edit, int track, String name) => EditLane(
  files: [
    for (var piece = 0; piece < edit.pieceCount; piece++)
      _pathOf(edit, track, name, piece),
  ],
  pan: edit.tracks[track].remadePan,
);

/// What the track at [track] of [edit] sounds like through its changed pedals,
/// or null when it has none that the console knows. With [dry] it is without
/// the mutes.
EditLane? remadeLane(TakeEdit edit, int track, {required bool dry}) =>
    edit.tracks[track].pedals?.sound == null
    ? null
    : _laneOf(edit, track, _namesOf(edit, track, dry: dry).first);

/// The last sound of the track at [track] of [edit] that is whole here, or null
/// when that is the one it was played with. With [dry] it is without the mutes.
EditLane? lastWholeSound(TakeEdit edit, int track, {required bool dry}) =>
    _namesOf(edit, track, dry: dry)
        .where((name) => _piecesOf(edit, track, name).length == edit.pieceCount)
        .map((name) => _laneOf(edit, track, name))
        .firstOrNull;

/// The sounds that [edit] needs and that are not whole here.
List<MissingSound> missingSoundsOf(TakeEdit edit) => [
  for (final (track, EditTrack(:pedals)) in edit.tracks.indexed)
    if (pedals != null)
      for (final name in {
        pedals.sound?.played,
        if (edit.needsUnmuted(track)) pedals.sound?.unmuted,
      })
        if ({
              for (var piece = 0; piece < edit.pieceCount; piece++) piece,
            }.difference(name == null ? const {} : _piecesOf(edit, track, name))
            case final pieces when pieces.isNotEmpty)
          MissingSound(track: track, name: name, pieces: pieces),
];

/// The names of the sounds that [edit] uses, by [EditTrack.place]: what it
/// needs, and what sounds in its place where that is not here.
Map<String, Set<String>> soundNamesOf(TakeEdit edit) => {
  for (final (track, EditTrack(:place, :pedals)) in edit.tracks.indexed)
    if (place != null && pedals != null)
      place: {
        for (final dry in [false, if (edit.needsUnmuted(track)) true]) ...{
          if (pedals.sound != null) _namesOf(edit, track, dry: dry).first,
          for (final SoundShare(:name) in sharesOf(edit, track, dry: dry))
            ?name,
        },
      },
};

/// Where in the recording of a track a sound of it is heard, and how much of
/// it. Those of all its sounds are 1 together.
class SoundShare extends Equatable {
  /// Creates a [SoundShare].
  const new({required this.name, required this.stretch});

  /// The name of the sound, or null for the files of the take.
  final String? name;

  /// Its frames, both on the way and in the recording.
  final EditRun stretch;

  /// What of [run] is in this share, as loud as both say, or null for nothing.
  EditRun? of(EditRun run) {
    final from = math.max(run.from, stretch.from);
    final to = math.min(run.from + run.length, stretch.from + stretch.length);
    if (from >= to) return null;
    final part = run.cut(from - run.from, to - run.from);
    final share = stretch.cut(from - stretch.from, to - stretch.from);
    final places = {
      for (final level in [...part.levels, ...share.levels]) level.at,
    }.toList()..sort();
    return EditRun(
      at: part.at,
      from: from,
      length: part.length,
      dry: run.dry,
      levels: [
        for (final at in places)
          (at: at, gain: part.gainAt(at) * share.gainAt(at)),
      ],
    );
  }

  /// The files of it that are in this share, each with its first frame and its
  /// length.
  List<({String path, int start, int length})> filesOf(
    TakeEdit edit,
    int track,
  ) => [
    for (
      var start = stretch.from;
      start < stretch.from + stretch.length;
      start += edit.pieceFrames
    )
      (
        path: _pathOf(edit, track, name!, start ~/ edit.pieceFrames),
        start: start,
        length: math.min(edit.pieceFrames, edit.frames - start),
      ),
  ];

  @override
  List<Object?> get props => [name, stretch];
}

/// How the sounds of the track at [track] of [edit] share its recording: each
/// piece is of the last sound that it is here of, and what is of none is as it
/// was played. With [dry] they are those without the mutes. A file in [broken]
/// counts as one that is not here.
///
/// A remade sound has nothing around its pieces, so it comes and goes within
/// them, and between two of them the take is heard.
List<SoundShare> sharesOf(
  TakeEdit edit,
  int track, {
  required bool dry,
  Set<String> broken = const {},
}) {
  final names = List<String?>.filled(edit.pieceCount, null);
  for (final name in _namesOf(edit, track, dry: dry)) {
    for (final piece in _piecesOf(edit, track, name, broken: broken)) {
      names[piece] ??= name;
    }
    if (!names.contains(null)) break;
  }

  final sounds = <({String? name, int from, int to})>[];
  for (final (piece, name) in names.indexed) {
    final from = piece * edit.pieceFrames;
    final to = math.min(from + edit.pieceFrames, edit.frames);
    final last = sounds.lastOrNull;
    if (last != null && last.name == name) {
      sounds.last = (name: name, from: last.from, to: to);
      continue;
    }
    if (last?.name != null && name != null) {
      sounds.add((name: null, from: from, to: from));
    }
    sounds.add((name: name, from: from, to: to));
  }

  final join = joinOf(edit);
  // How long the change takes at the start of the sound at [index], in the
  // remade one of the two. The last piece can be shorter than a join.
  int changeAt(int index) {
    if (index == 0 || index == sounds.length) return 0;
    final sound = sounds[index].name == null ? null : sounds[index];
    return sound == null ? join : math.min(join, sound.to - sound.from);
  }

  return [
    for (final (index, (:name, :from, :to)) in sounds.indexed)
      if ((changeAt(index), changeAt(index + 1)) case (final up, final down))
        if (name != null)
          _share(name, from, from + up, to - down, to)
        else
          _share(name, from - up, from, to, to + down),
  ];
}

/// The share that begins at [from], is whole from [whole] to [falls], and is
/// over at [to].
SoundShare _share(String? name, int from, int whole, int falls, int to) =>
    SoundShare(
      name: name,
      stretch: EditRun(
        at: from,
        from: from,
        length: to - from,
        levels: [
          if (whole > from) (at: 0, gain: 0),
          (at: whole - from, gain: 1),
          if (to > falls) ...[
            if (falls > whole) (at: falls - from, gain: 1),
            (at: to - from, gain: 0),
          ],
        ],
      ),
    );
