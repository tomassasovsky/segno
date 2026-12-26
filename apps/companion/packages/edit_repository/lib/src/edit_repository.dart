// The clients are what a later part of SEG-295 works with.
// ignore_for_file: avoid_unused_constructor_parameters

import 'package:daw_export/daw_export.dart';
import 'package:document_store_client/document_store_client.dart';
import 'package:edit_repository/src/edit_run.dart';
import 'package:edit_repository/src/edit_source.dart';
import 'package:edit_repository/src/edit_take.dart';
import 'package:edit_repository/src/mixdown.dart';
import 'package:edit_repository/src/take_edit.dart';
import 'package:take_player_client/take_player_client.dart';

/// Keeps the edit of each take, plays it and writes it to files.
class EditRepository {
  /// Creates an [EditRepository].
  new({required DocumentStore documents, required TakePlayer player});

  // The model comes with a later part of SEG-295. Until then no take can be
  // laid out.

  /// What the take in [source] is made of, for [asPlayed].
  ///
  /// Throws: an [EditSourceException] when its files do not say.
  Future<EditTake> read(EditSource source) =>
      Future.error(EditSourceException(source.takeId));

  /// The edit of [source] as it was saved, or null when it has none: then it
  /// begins with [asPlayed].
  ///
  /// Throws: an [EditSourceException] when a file it needs is not there.
  Future<TakeEdit?> open(EditSource source) async => null;

  /// Whether the take [takeId] has a saved edit.
  Future<bool> hasEdit(String takeId) async => false;

  /// Keeps [edit] in place of the one before of its take.
  Future<void> save(TakeEdit edit) async {}

  /// The picture of the recording that the track at [track] of [edit] plays
  /// from, all its lanes together. With [dry] it is that of its dry stems.
  ///
  /// Throws: an [EditSourceException] when a file it needs is not there.
  Future<EditPicture> picture(
    TakeEdit edit, {
    required int track,
    bool dry = false,
  }) => Future.error(EditSourceException(edit.source.takeId));

  /// Plays [edit] from [fromColumn], where 2.5 is the middle of the third
  /// column, and only [loop], over and over, when there is one. With [click] it
  /// ticks on each beat, higher on the first of a bar. A call while it plays
  /// goes on with the new edit, without a gap.
  Future<void> play(
    TakeEdit edit, {
    required double fromColumn,
    EditLoop? loop,
    bool click = false,
  }) async {}

  /// Stops playing.
  Future<void> stop() async {}

  /// Where in the columns it plays, and null once nothing plays any more: at
  /// the end of the edit too.
  Stream<double?> get column => const Stream.empty();

  /// Writes [edit] as WAV files called after [name] to the folder [to], and
  /// says how far it is. Cancel the subscription to stop: then nothing is left
  /// there.
  ///
  /// Throws, in the stream: a [MixdownExistsException] when a file of that name
  /// is there, unless [replace] says to write over it, and an
  /// [EditSourceException] when a file it needs is not there.
  Stream<Mixdown> render(
    TakeEdit edit, {
    required String to,
    required String name,
    required MixdownKind kind,
    bool replace = false,
  }) => Stream.error(EditSourceException(edit.source.takeId));
}

/// [take] as it was played, laid out in columns by tracks: what an edit begins
/// with, and what is sent of a take that was balanced.
///
/// Only [trim] of it is in it. Each looper track is as loud as [trackGains]
/// says, by its channel, and each input as [inputGains] says, by its id.
TakeEdit asPlayed(
  EditTake take, {
  FrameRange? trim,
  Map<int, double> trackGains = const {},
  Map<int, double> inputGains = const {},
}) => TakeEdit(
  source: take.source,
  sampleRate: take.timeline.sampleRate,
  tracks: const [],
  columns: const [],
);

/// Only [trim] of what came out of the console for [take], as one track: what
/// is sent of a take that nobody balanced. It needs no stems, and has what no
/// stem has, such as a backing track.
TakeEdit mixOf(EditTake take, {FrameRange? trim}) => TakeEdit(
  source: take.source,
  sampleRate: take.timeline.sampleRate,
  tracks: const [],
  columns: const [],
);

/// What the track at [track] of [edit] sounds, in order: what is played and
/// what is written. All its lanes do the same.
List<EditRun> runsOf(TakeEdit edit, int track) => const [];
