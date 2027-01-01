import 'dart:async';
import 'dart:isolate';

import 'package:document_store_client/document_store_client.dart';
import 'package:edit_repository/src/edit_document.dart';
import 'package:edit_repository/src/edit_picture.dart';
import 'package:edit_repository/src/edit_playback.dart';
import 'package:edit_repository/src/edit_run.dart';
import 'package:edit_repository/src/edit_source.dart';
import 'package:edit_repository/src/edit_take.dart';
import 'package:edit_repository/src/edit_take_reader.dart';
import 'package:edit_repository/src/missing_sound.dart';
import 'package:edit_repository/src/mixdown.dart';
import 'package:edit_repository/src/mixdown_job.dart';
import 'package:edit_repository/src/mixdown_writer.dart';
import 'package:edit_repository/src/remade_sound.dart';
import 'package:edit_repository/src/take_edit.dart';
import 'package:take_player_client/take_player_client.dart';

/// Keeps the edit of each take, plays it and writes it to files.
class EditRepository {
  /// Creates an [EditRepository].
  new({required this._documents, required TakePlayer player})
    : _playback = EditPlayback(player: player, documents: _documents);

  final DocumentStore _documents;
  final EditPlayback _playback;

  // The last edit of each take that is not written yet.
  final Map<String, TakeEdit> _unsaved = {};
  Future<void>? _saving;

  /// The id is the console's, and a document's name is part of a path.
  static String _documentOf(String takeId) {
    final safe = takeId.replaceAllMapped(
      RegExp('[^A-Za-z0-9-]'),
      (match) => '_${match[0]!.codeUnitAt(0).toRadixString(16)}_',
    );
    return 'edit-$safe';
  }

  /// What the take in [source] is made of, for `asPlayed` and `mixOf`.
  ///
  /// Throws: an [EditSourceException] when its files do not say.
  Future<EditTake> read(EditSource source) =>
      Isolate.run(() => readEditTake(source));

  /// The edit of [source] as it was saved, or null when it has none: then it
  /// begins with `asPlayed`.
  ///
  /// Throws: an [EditDocumentException] when it cannot be read. It is set aside
  /// then, so the next time there is none.
  Future<TakeEdit?> open(EditSource source) async {
    final document = _documentOf(source.takeId);
    await _written();
    try {
      final json = await _documents.read(document);
      return json == null ? null : editFromJson(json, source: source);
    } on DocumentStoreException {
      await _setAside(source.takeId);
    } on FormatException {
      await _setAside(source.takeId);
    }
    throw EditDocumentException(source.takeId);
  }

  Future<void> _setAside(String takeId) async {
    try {
      await _documents.setAside(_documentOf(takeId));
    } on DocumentStoreException {
      // The next time it is tried again.
    }
  }

  /// Whether the take [takeId] has a saved edit.
  Future<bool> hasEdit(String takeId) async {
    await _written();
    try {
      return await _documents.read(_documentOf(takeId)) != null;
    } on DocumentStoreException {
      return false;
    }
  }

  /// Keeps [edit] in place of the one before of its take. Of those that come
  /// while another is written, only the last one is.
  ///
  /// Throws: an [EditDocumentException] when it cannot be written.
  Future<void> save(TakeEdit edit) {
    _unsaved[edit.source.takeId] = edit;
    return _saving ??= _save().whenComplete(() => _saving = null);
  }

  /// Waits for what is being saved: else it would be the edit before the last
  /// change that is read.
  Future<void> _written() async {
    try {
      await _saving;
    } on EditDocumentException {
      // Whoever saved it hears that.
    }
  }

  Future<void> _save() async {
    while (_unsaved.isNotEmpty) {
      final takeId = _unsaved.keys.first;
      final edit = _unsaved.remove(takeId)!;
      try {
        await _documents.write(_documentOf(takeId), editToJson(edit));
      } on DocumentStoreException {
        throw EditDocumentException(takeId);
      }
    }
  }

  /// The picture of the recording that the track at [track] of [edit] plays
  /// from, all its lanes together. With [dry] it is that of its dry stems. One
  /// with changed pedals is drawn from the last sound of them that is whole
  /// here, and as it was played without one.
  ///
  /// Throws: an [EditSourceException] when a file it needs is not there.
  Future<EditPicture> picture(
    TakeEdit edit, {
    required int track,
    bool dry = false,
  }) => Isolate.run(() => drawEditPicture(edit, track, dry: dry));

  /// The sounds of changed pedals that [edit] needs and that are not whole
  /// here, in the order of its tracks. Those of tracks that are not heard are
  /// in it too: [render] can do without them.
  Future<List<MissingSound>> missingSounds(TakeEdit edit) =>
      Isolate.run(() => missingSoundsOf(edit));

  /// The names of the remade sounds that [edit] uses, by [EditTrack.place]:
  /// those it needs, and those from before that sound where these are not here
  /// yet. Nothing plays any other of its take.
  Future<Map<String, Set<String>>> soundNames(TakeEdit edit) =>
      Isolate.run(() => soundNamesOf(edit));

  /// Opens the files of [edit], so that [play] is heard at once.
  ///
  /// Throws: an [EditSourceException] when one is not there.
  Future<void> prepare(TakeEdit edit) => _playback.prepare(edit);

  /// Plays [edit] from [fromColumn], where 2.5 is the middle of the third
  /// column, and only [loop], over and over, when there is one. With [click] it
  /// ticks on each beat, higher on the first of a bar. While the take plays it
  /// goes there without a gap.
  ///
  /// Throws: an [EditSourceException] when a file it needs is not there.
  Future<void> play(
    TakeEdit edit, {
    required double fromColumn,
    EditLoop? loop,
    bool click = false,
  }) => _playback.play(edit, fromColumn: fromColumn, loop: loop, click: click);

  /// Goes on with [edit] in place of the one that plays, without a gap: after
  /// each change, and to switch [loop] and [click]. It stays where it is, or
  /// goes to the start of a [loop] that it is outside of. It does nothing while
  /// nothing plays.
  ///
  /// Throws: an [EditSourceException] when a file it needs is not there. It
  /// goes on as it was then.
  Future<void> change(TakeEdit edit, {EditLoop? loop, bool click = false}) =>
      _playback.change(edit, loop: loop, click: click);

  /// Goes on with the pieces of remade sounds that are here now, without a gap:
  /// after one came. It does nothing while nothing plays.
  ///
  /// Throws: an [EditSourceException] as [change] does.
  Future<void> piecesChanged() => _playback.piecesChanged();

  /// Stops playing.
  Future<void> stop() => _playback.stop();

  /// Where in the columns it plays, and null once nothing plays any more: at
  /// the end of the edit too.
  Stream<double?> get column => _playback.column;

  /// Writes [edit] as WAV files of 24 bits at the rate of the take, called
  /// after [name], to the folder [to], and says how far it is. Cancel the
  /// subscription to stop: then nothing is left there.
  ///
  /// Where it is too loud for a file, all of it is as much quieter as it needs
  /// to be. A track that is not heard gets no file.
  ///
  /// Throws, in the stream: a [MixdownExistsException] when a file of that name
  /// is there, unless [replace] says to write over it, a
  /// [MissingSoundException] when a track that is heard has changed pedals
  /// whose sound is not whole here (see [missingSounds]), an
  /// [EditSourceException] when a file it needs is not there, and a
  /// [MixdownException] when they cannot be written.
  Stream<Mixdown> render(
    TakeEdit edit, {
    required String to,
    required String name,
    required MixdownKind kind,
    bool replace = false,
  }) => MixdownWriter(
    MixdownJob(edit: edit, to: to, name: name, kind: kind),
    replace: replace,
  ).progress;
}
